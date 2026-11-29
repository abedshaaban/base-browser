// Chromium for Base, on top of CEF. See BaseChromium.h for what Swift gets to see.
//
// How the pieces fit:
//  - The framework is loaded at run time from Contents/Frameworks (never linked), as CEF requires.
//  - Chromium's work is driven from the app's own run loop ("external message pump"): Chromium says
//    when it next needs time, and `Pump` gives it that time on the main thread.
//  - Each ChromiumPage owns a `PageClient`, the C++ object Chromium calls back; it forwards to the
//    page's Objective-C delegate. All of those calls arrive on the main thread.

#import "BaseChromium.h"

#import <objc/message.h>
#import <objc/runtime.h>

#include <map>
#include <set>
#include <string>
#include <vector>

#include "include/cef_app.h"
#include "include/cef_application_mac.h"
#include "include/cef_browser.h"
#include "include/cef_client.h"
#include "include/cef_command_line.h"
#include "include/cef_cookie.h"
#include "include/cef_navigation_entry.h"
#include "include/cef_ssl_status.h"
#include "include/cef_request_context.h"
#include "include/cef_request_context_handler.h"
#include "include/cef_version.h"
#include "include/wrapper/cef_helpers.h"
#include "include/wrapper/cef_library_loader.h"

// MARK: - Application

@interface BaseApplication () <CefAppProtocol>
@end

@implementation BaseApplication {
    BOOL _handlingSendEvent;
}

- (BOOL)isHandlingSendEvent {
    return _handlingSendEvent;
}

- (void)setHandlingSendEvent:(BOOL)handlingSendEvent {
    _handlingSendEvent = handlingSendEvent;
}

- (void)sendEvent:(NSEvent *)event {
    // (A mouse's back and forward buttons need nothing here: Chromium goes back and forward on them itself.)
    CefScopedSendingEvent sendingEventScoper;
    [super sendEvent:event];
}

@end

// MARK: - Helpers

namespace {

// Security: both ways keep the whole text. Going through C strings would end it at the first NUL,
// so a page's "trusted.com\0.evil.com" would reach Base as "trusted.com".
NSString *ToNSString(const CefString &value) {
    std::string text = value.ToString();
    return [[NSString alloc] initWithBytes:text.data() length:text.size() encoding:NSUTF8StringEncoding] ?: @"";
}

CefString ToCefString(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    return CefString(data == nil ? std::string() : std::string((const char *)data.bytes, data.length));
}

bool gRunning = false;
NSInteger gOpenPages = 0;
void (^gWhenAllClosed)(void) = nil;

// Session: quitting. Chromium can only shut down once no page is open, and none is still on its way
// (asked of Chromium with CreateBrowser, or a pop-up it was allowed to make, without OnAfterCreated yet).
NSInteger gPagesOnTheWay = 0;
// Set once quitting has started closing pages: no new page may start after that.
bool gQuitting = false;
// How long quitting waits for Chromium to report every page closed before going ahead anyway.
const NSTimeInterval kQuitCloseTimeout = 5;
// Pages that are out of sight and told to close, which quitting leaves to CefShutdown (see
// PageClient::ViewTakenOut), and how long it waits for each of them first.
NSInteger gPagesLeftForShutdown = 0;
const NSTimeInterval kQuitCloseGrace = 0.5;

/// Runs what waits for every page to close (quitting), once none is open or on its way. Call it
/// wherever `gOpenPages` or `gPagesOnTheWay` goes down.
void FireWhenAllClosedIfDone() {
    if (gOpenPages - gPagesLeftForShutdown > 0 || gPagesOnTheWay > 0 || gWhenAllClosed == nil) return;
    void (^done)(void) = gWhenAllClosed;
    gWhenAllClosed = nil;
    // Later: this is reached from inside Chromium's own "page closed" call.
    dispatch_async(dispatch_get_main_queue(), done);
}
CefScopedLibraryLoader *gLibraryLoader = nullptr;
// Every page object that exists, so quitting can close them all. Weak: pages come and go.
NSHashTable<ChromiumPage *> *gPages = nil;
__weak id<ChromiumDownloadDelegate> gDownloadDelegate = nil;
// The handle for stopping each running download, from Chromium's last progress report.
std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>> *gDownloads = nullptr;
// One storage context per profile folder; "" is the private one.
std::map<std::string, CefRefPtr<CefRequestContext>> *gContexts = nullptr;

// Website data (see "Website data" further down). Pages report when Chromium has made and closed
// them, so clearing a profile can wait until none of its pages is left.
void ProfilePageOpened(CefRefPtr<CefBrowser> browser, void *client);
void ProfilePageClosed(CefRefPtr<CefBrowser> browser);
CefRefPtr<CefRequestContextHandler> NewProfileHandler();
void ProfileWasOpened(NSString *folder);
NSString *ProfileFolderFor(NSString *profilePath);

// Extensions: what Base asked Chromium to load at start, and what it did hand over (see
// `UsableExtensionFolders`). Chromium only takes extensions in when it starts.
NSArray<NSString *> *gRequestedExtensionFolders = @[];
NSString *gExtensionsRoot = nil;
NSArray<NSString *> *gLoadedExtensionFolders = @[];

/// The path with every link followed, or nil when nothing is there.
NSString *RealPath(NSString *path) {
    if (path.length == 0) return nil;
    char resolved[PATH_MAX];
    if (realpath(path.fileSystemRepresentation, resolved) == nullptr) return nil;
    return [NSFileManager.defaultManager stringWithFileSystemRepresentation:resolved length:strlen(resolved)];
}

/// Security: the extension folders that may go on Chromium's command line. Only folders that
/// exist inside Base's own Extensions folder, so nothing else on the Mac can be passed off as an
/// extension. Chromium splits the list at commas, so a path with one in it is left out rather than
/// read as two. Real paths: Chromium names an unpacked extension after the path it was given.
NSArray<NSString *> *UsableExtensionFolders() {
    NSString *root = RealPath(gExtensionsRoot);
    if (root == nil) return @[];
    NSString *inside = [root stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *usable = [NSMutableArray array];
    for (NSString *folder in gRequestedExtensionFolders) {
        if (![folder hasPrefix:@"/"] || [folder containsString:@","]) continue;
        NSString *real = RealPath(folder);
        BOOL isDirectory = NO;
        if (real == nil || [real containsString:@","] || ![real hasPrefix:inside]) continue;
        if (![NSFileManager.defaultManager fileExistsAtPath:real isDirectory:&isDirectory] || !isDirectory) continue;
        if (![usable containsObject:real]) [usable addObject:real];
    }
    return usable;
}

}  // namespace

// MARK: - Message pump

/// Gives Chromium time on the main run loop. Modelled on CEF's own sample
/// (`MainMessageLoopExternalPump`): never re-enter, and never wait long between turns.
///
/// Chromium says when it has work (`OnScheduleMessagePumpWork`), but not always: a turn that ran
/// out of its time with work left over, and work the main thread set itself for later, are not
/// announced. So besides the turns Chromium asks for there is a turn on a timer, every 33 ms in the
/// sample. That is 30 wake-ups a second for as long as the app is open, most of what an idle Base
/// cost. Here the timer runs at that rate only while Chromium is doing something: when a second has
/// gone by with nothing asked for, it slows down, and the first thing Chromium asks for brings it
/// back. All an idle Base risks is that something Chromium's main thread left itself for later
/// runs up to a quarter of a second late; anything a page, the network or the user sets off is
/// asked for, and runs at once.
@interface ChromiumPump : NSObject
+ (void)scheduleWorkAfter:(int64_t)milliseconds;
+ (void)stop;
@end

@implementation ChromiumPump

static NSTimer *sTimer = nil;
static BOOL sIsActive = NO;
static BOOL sReentrancyDetected = NO;
static BOOL sStopped = NO;
/// Turns taken on the timer in a row, with nothing asked for by Chromium in between.
static NSInteger sQuietTurns = 0;
static const int64_t kBusyDelay = 1000 / 30;
static const int64_t kPlaceholderDelay = INT32_MAX;

/// How long to wait for the next turn when Chromium hasn't asked for one: 33 ms for the first
/// second of quiet, 100 ms for the next five, then 250 ms.
static int64_t LongestWait(void) {
    if (sQuietTurns < 30) return kBusyDelay;
    if (sQuietTurns < 80) return 100;
    return 250;
}

+ (void)scheduleWorkAfter:(int64_t)milliseconds {
    // Always later, even when already on the main thread: Chromium asks for work from inside its
    // own calls, and running that work right there would re-enter it (and hang).
    [self performSelectorOnMainThread:@selector(handleRequest:)
                           withObject:@(milliseconds)
                        waitUntilDone:NO
                                modes:@[NSRunLoopCommonModes, NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode]];
}

+ (void)stop {
    sStopped = YES;
    [sTimer invalidate];
    sTimer = nil;
}

/// Chromium asked for a turn: it is busy again.
+ (void)handleRequest:(NSNumber *)delay {
    sQuietTurns = 0;
    [self handleSchedule:delay];
}

+ (void)handleSchedule:(NSNumber *)delay {
    if (sStopped) return;
    int64_t milliseconds = delay.longLongValue;
    if (milliseconds == kPlaceholderDelay && sTimer != nil) return;
    [sTimer invalidate];
    sTimer = nil;
    if (milliseconds <= 0) {
        [self doWork];
    } else {
        NSTimeInterval seconds = (double)MIN(milliseconds, LongestWait()) / 1000.0;
        sTimer = [NSTimer timerWithTimeInterval:seconds target:self selector:@selector(timerFired:) userInfo:nil repeats:NO];
        // A timer that is only there in case may come a little late, which lets macOS line it up
        // with other wake-ups; one Chromium asked for may not.
        if (milliseconds == kPlaceholderDelay) sTimer.tolerance = seconds / 10;
        // Common modes keep pages alive while a menu is open, a window is resized or a sheet is up.
        [NSRunLoop.mainRunLoop addTimer:sTimer forMode:NSRunLoopCommonModes];
        [NSRunLoop.mainRunLoop addTimer:sTimer forMode:NSEventTrackingRunLoopMode];
        [NSRunLoop.mainRunLoop addTimer:sTimer forMode:NSModalPanelRunLoopMode];
    }
}

+ (void)timerFired:(NSTimer *)timer {
    if (timer == sTimer) sTimer = nil;
    if (sQuietTurns < NSIntegerMax) sQuietTurns += 1;
    [self doWork];
}

+ (void)doWork {
    if (sStopped) return;
    if (sIsActive) {
        // Chromium is already running further up the stack; do the work when it returns.
        sReentrancyDetected = YES;
        return;
    }
    sReentrancyDetected = NO;
    sIsActive = YES;
    CefDoMessageLoopWork();
    sIsActive = NO;
    if (sReentrancyDetected) {
        [self performSelector:@selector(handleRequest:) withObject:@0 afterDelay:0
                      inModes:@[NSRunLoopCommonModes, NSEventTrackingRunLoopMode, NSModalPanelRunLoopMode]];
    } else if (sTimer == nil) {
        [self handleSchedule:@(kPlaceholderDelay)];
    }
}

@end

// MARK: - App handler

namespace {

class BaseCefApp : public CefApp, public CefBrowserProcessHandler {
   public:
    explicit BaseCefApp(bool mockKeychain) : mock_keychain_(mockKeychain) {}

    CefRefPtr<CefBrowserProcessHandler> GetBrowserProcessHandler() override { return this; }

    void OnBeforeCommandLineProcessing(const CefString &process_type, CefRefPtr<CefCommandLine> command_line) override {
        if (!process_type.empty()) return;
        // Security: Base passes Chromium no command line of its own, so none of these can be set
        // today. They are taken out all the same, because each one switches a protection off: the
        // sandbox, the same-origin rules, certificate checks, the permission questions, or it opens
        // a port any program on this Mac could drive the browser through. "load-extension" would
        // run code from any folder in every page: whatever came in is dropped, and Base's own list
        // of installed extensions is put in its place below.
        static const char *const kUnsafeSwitches[] = {
            "remote-debugging-port", "remote-debugging-pipe", "remote-debugging-address", "remote-allow-origins",
            "no-sandbox", "disable-gpu-sandbox", "disable-web-security", "disable-site-isolation-trials",
            "ignore-certificate-errors", "ignore-certificate-errors-spki-list", "allow-running-insecure-content",
            "unsafely-treat-insecure-origin-as-secure", "allow-file-access-from-files", "enable-media-stream",
            "use-fake-ui-for-media-stream", "auto-accept-camera-and-microphone-capture", "disable-popup-blocking",
            "host-rules", "host-resolver-rules", "load-extension", "enable-automation",
        };
        for (const char *name : kUnsafeSwitches) command_line->RemoveSwitch(name);
        // Extensions installed in Base (see `setExtensionFolders:inside:`). Chromium loads them into
        // every profile with a folder; private windows have none, and extensions stay off there.
        gLoadedExtensionFolders = UsableExtensionFolders();
        if (gLoadedExtensionFolders.count > 0) {
            command_line->AppendSwitchWithValue("load-extension", ToCefString([gLoadedExtensionFolders componentsJoinedByString:@","]));
        }
        // Chromium encrypts cookies with a key it keeps in the keychain. macOS ties that key to the
        // app's signature, and Base is signed ad hoc, so every new build would bring up a keychain
        // prompt. Until Base has a real signing identity the key is a fixed one instead, which
        // leaves cookies as protected as any other file in the user's Library.
        if (mock_keychain_) command_line->AppendSwitch("use-mock-keychain");
        // Security: sites don't get to reach devices around the Mac. Base has no screen for picking a
        // Bluetooth, USB, HID or serial device, and Chromium's passkey sign-in starts looking for a
        // phone over Bluetooth as soon as a site asks, with nothing on screen to say so. With the
        // APIs gone, sites see a browser without them and fall back to their password form.
        command_line->AppendSwitchWithValue("disable-blink-features", "WebAuth,WebBluetooth,WebUSB,WebHID,Serial");
        // Chromium comes with extensions of its own that run in the background. The one this turns
        // off is "Gemini in Chrome": Base has no place for it, and it kept a process of its own
        // running (14 MB) in every profile from the moment the app opened. The PDF viewer is not
        // of that kind and stays, and so do the extensions the user installs.
        command_line->AppendSwitch("disable-component-extensions-with-background-pages");
        // Sound waits for the user, as in Chrome (no "autoplay-policy" switch): a page can't start
        // playing aloud before it has been clicked or typed in.
    }

    void OnScheduleMessagePumpWork(int64_t delay_ms) override { [ChromiumPump scheduleWorkAfter:delay_ms]; }

    // MARK: Security: one copy per profile folder
    // Chromium allows one copy of the app per folder of browsing data. A second one started on the
    // same folder hands over to the first and quits (see `startWithRootPath:`); left alone, the
    // first would answer by opening a bare Chrome window that Base knows nothing about.
    bool OnAlreadyRunningAppRelaunch(CefRefPtr<CefCommandLine> command_line, const CefString &current_directory) override {
        // After this call returns: bringing a window forward can make Chromium do work of its own.
        dispatch_async(dispatch_get_main_queue(), ^{
            [NSApp unhide:nil];
            [NSApp activate];
            for (NSWindow *window in NSApp.orderedWindows) {
                if (!window.isVisible || !window.canBecomeMainWindow) continue;
                if (window.isMiniaturized) [window deminiaturize:nil];
                [window makeKeyAndOrderFront:nil];
                break;
            }
        });
        return true;
    }

   private:
    bool mock_keychain_;
    IMPLEMENT_REFCOUNTING(BaseCefApp);
};

}  // namespace

// MARK: - Page

@interface ChromiumPage ()
- (void)browserCreated:(CefRefPtr<CefBrowser>)browser;
- (void)browserClosed;
- (CefRefPtr<CefClient>)client;
- (void)mediaAccessChangedCamera:(BOOL)camera microphone:(BOOL)microphone;
- (void)documentStartedFromHistory:(BOOL)fromHistory;
- (void)receivedInput;
- (void)contentWantsSize:(NSSize)size;
// Pop-ups: Chromium makes the page itself and hands it over later (see OnBeforePopup).
- (void)willBeAdopted;
- (void)adoptionFailed;
// Developer tools
- (void)devToolsCreated:(CefRefPtr<CefBrowser>)browser;
- (void)devToolsLoaded;
- (void)devToolsClosed;
/// A key pressed while this page's tools have the keyboard, before anything else sees it: nil
/// when Base took it.
- (nullable NSEvent *)devToolsKeyDown:(NSEvent *)event;
@property (nonatomic, readonly, nullable) NSWindow *devToolsWindow;
// Input: focus, history swipe
- (BOOL)mayTakeFocus;
- (BOOL)canNavigateForward:(BOOL)forward;
- (void)navigateForward:(BOOL)forward;
// Page actions: find (see `findSelectedMatchAt:`)
- (void)findSelectedMatchAt:(NSRect)rect;
// Out of sight (see `ChromiumHostView`)
- (void)viewCameOnScreen;
- (void)loadingChanged:(BOOL)isLoading;
@end

/// The view a page lives in. Chromium adds its own view inside and this keeps it filling the space.
@interface ChromiumHostView : NSView
/// The page shown here. Nil for the view of a page's developer tools.
@property (nonatomic, weak) ChromiumPage *page;
/// Out of sight: whether anyone can see the view right now (see "Out of sight" below).
@property (nonatomic, readonly) BOOL isOnScreen;
@end

@implementation ChromiumHostView {
    // The window whose first responder is being watched (see `takeKeyboardIfUnclaimed`).
    __weak NSWindow *_watchedWindow;
    // Out of sight: hidden because the app is, and who AppKit left the keyboard with when the
    // page had it (see `setHiddenWithApp:`).
    BOOL _hiddenWithApp;
    BOOL _hadKeyboard;
    __weak NSResponder *_keyboardHolderWhileHidden;
}

static void *kFirstResponderContext = &kFirstResponderContext;

- (BOOL)isFlipped {
    return YES;
}

- (void)resizeSubviewsWithOldSize:(NSSize)oldSize {
    for (NSView *view in self.subviews) view.frame = self.bounds;
}

// MARK: Input — keyboard focus

- (void)dealloc {
    [_watchedWindow removeObserver:self forKeyPath:@"firstResponder" context:kFirstResponderContext];
}

// Takes the keyboard on behalf of a page Chromium hasn't created yet (see `-[ChromiumPage focus]`),
// and passes it on when something hands it to this view rather than to the page inside.
- (BOOL)acceptsFirstResponder {
    return self.page != nil;
}

// Tab reaches the page itself; a second stop on the way around would only swallow a press.
- (BOOL)canBecomeKeyView {
    return NO;
}

- (BOOL)becomeFirstResponder {
    // Later: the window is in the middle of changing its first responder.
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.window.firstResponder == self && self.page.isLive) [self.page focus];
    });
    return YES;
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    [super viewWillMoveToWindow:newWindow];
    [_watchedWindow removeObserver:self forKeyPath:@"firstResponder" context:kFirstResponderContext];
    _watchedWindow = nil;
    if (self.page == nil || newWindow == nil) return;
    _watchedWindow = newWindow;
    [newWindow addObserver:self forKeyPath:@"firstResponder" options:0 context:kFirstResponderContext];
}

- (void)viewDidMoveToWindow {
    [super viewDidMoveToWindow];
    [self setHiddenWithApp:self.window != nil && NSApp.isHidden];
    if (self.isOnScreen) [self.page viewCameOnScreen];
    [self takeKeyboardIfUnclaimed];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context == kFirstResponderContext) {
        [self takeKeyboardIfUnclaimed];
    } else {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
    }
}

/// When whatever had the keyboard goes away (the command bar or the find bar closing, the tab that
/// was showing), AppKit leaves it with the window, where typing goes nowhere. The page on screen
/// takes it then, so nobody who closes something over a page has to remember to give it back.
- (void)takeKeyboardIfUnclaimed {
    NSWindow *window = self.window;
    if (self.page == nil || window == nil || window.firstResponder != window) return;
    // Later: this is called while the first responder is changing, and whoever is about to take
    // the keyboard instead (a field that is just appearing) gets to do so first.
    dispatch_async(dispatch_get_main_queue(), ^{
        NSWindow *current = self.window;
        if (current == nil || current.firstResponder != current || self.isHiddenOrHasHiddenAncestor) return;
        [self.page focus];
    });
}

// MARK: Out of sight
//
// Chromium slows down a page nobody can see (timers about once a second, no animation frames, a
// renderer at low priority) once its own view, inside this one, learns that it is hidden. With a
// page drawn into a view of Base's that happens in three ways: the view leaves the window (a tab
// that isn't selected: see `ChromiumContainer`), the view or one around it is hidden, or
// Chromium's own watch on macOS finds the window minimised, covered or on another desktop.
// `CefBrowserHost::WasHidden` is for pages drawn off screen and does nothing here.
// Two cases fall through, and are Base's to handle:
// - The app is hidden (⌘H). Chromium's watch leaves alone a window that is merely not on screen:
//   in Chrome the window reports that itself, and Base's window is not one of Chromium's. So this
//   view hides with the app.
// - A page that has never been on screen (a link opened in a background tab). Chromium takes no
//   "hidden" for a page until it has seen it visible once: see `restOnceDrawnUnlessStartedHidden:`.

- (instancetype)initWithFrame:(NSRect)frame {
    if ((self = [super initWithFrame:frame])) {
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        [center addObserver:self selector:@selector(applicationDidHide:) name:NSApplicationDidHideNotification object:nil];
        // Before the windows are back, so the page is there when they are; and after, for a view
        // that came into the window in between.
        [center addObserver:self selector:@selector(applicationIsBack:) name:NSApplicationWillUnhideNotification object:nil];
        [center addObserver:self selector:@selector(applicationIsBack:) name:NSApplicationDidUnhideNotification object:nil];
    }
    return self;
}

- (void)applicationDidHide:(NSNotification *)notification {
    [self setHiddenWithApp:self.window != nil];
}

- (void)applicationIsBack:(NSNotification *)notification {
    [self setHiddenWithApp:NO];
}

/// Hides the view while the app is hidden, which is what tells Chromium. AppKit takes the keyboard
/// away from a view it hides; the page gets it back when the app returns, unless something else
/// was given it meanwhile.
- (void)setHiddenWithApp:(BOOL)hides {
    if (hides == _hiddenWithApp) return;
    _hiddenWithApp = hides;
    NSWindow *window = self.window;
    if (hides) {
        NSResponder *holder = window.firstResponder;
        _hadKeyboard = holder == self || ([holder isKindOfClass:NSView.class] && [(NSView *)holder isDescendantOf:self]);
        self.hidden = YES;
        _keyboardHolderWhileHidden = _hadKeyboard ? window.firstResponder : nil;
        return;
    }
    self.hidden = NO;
    BOOL givesBack = _hadKeyboard && window != nil && window.firstResponder == _keyboardHolderWhileHidden;
    _hadKeyboard = NO;
    _keyboardHolderWhileHidden = nil;
    if (givesBack) [self.page focus];
}

/// On screen as far as macOS can tell: in a window that is showing and not covered, and not hidden.
- (BOOL)isOnScreen {
    NSWindow *window = self.window;
    return window != nil && window.isVisible && (window.occlusionState & NSWindowOcclusionStateVisible) != 0 && !self.isHiddenOrHasHiddenAncestor;
}

// MARK: Input — gestures

// A three-finger swipe, for people who set "Swipe between pages" to three fingers. (The two-finger
// one follows the fingers and is Chromium's own: see "History swipe" below.)
- (void)swipeWithEvent:(NSEvent *)event {
    ChromiumPage *page = self.page;
    if (page == nil || fabs(event.deltaX) < 0.5) {
        [super swipeWithEvent:event];
        return;
    }
    // AppKit reports a swipe to the left as positive, and that one goes back.
    BOOL forward = event.deltaX < 0;
    if ([page canNavigateForward:forward]) [page navigateForward:forward];
}

@end

/// The page whose view `view` is inside of, if any.
static ChromiumPage *PageContaining(NSView *view) {
    for (; view != nil; view = view.superview) {
        if ([view isKindOfClass:ChromiumHostView.class]) return ((ChromiumHostView *)view).page;
    }
    return nil;
}

// MARK: - History swipe
//
// Chromium comes with Chrome's two-finger swipe for Back and Forward (`HistorySwiper`): the arrow
// follows the fingers, it only starts when the page itself had nothing to scroll sideways under
// the pointer, and it honours "Swipe between pages" in System Settings. Every page view already
// has one attached. What it lacks is an answer: it asks Chrome's own browser window whether the
// page can go back and tells that window to do it, and Base's windows aren't Chrome's, so the
// answer is always no. The two functions below answer for Base's pages instead.
//
// They take the place of two methods of a class inside the framework, found by name. If a later
// Chromium renames them or changes what they take, nothing is replaced and the swipe simply
// stays off; everything else carries on.

namespace {

// Keys (see the keyboard part of PageClient).
const unsigned short kEscapeKey = 53;
// What Chromium reports instead of the key itself while an input method is composing text with it.
const int kKeyUsedByInputMethod = 0xE5;
// Unsent input: what the helper sends when the user edits something in a page (see PageClient).
// ChromiumHelper/main.cc has the same name.
const char kInputMessage[] = "base.input";
// Runs a key's menu command once Chromium is done with the key (defined with the developer tools).
void PerformKeyCommandSoon(void (^work)(void));

// 0 is back and 1 is forward (Chromium's `history_swiper::NavigationDirection`).
typedef BOOL (*CanSwipeFunction)(id, SEL, int, NSWindow *);
typedef void (*SwipeFunction)(id, SEL, int, NSWindow *);
CanSwipeFunction gChromeCanSwipe = nullptr;
SwipeFunction gChromeSwipe = nullptr;

/// The Base page a swipe is over, or nil when it is over something else of Chromium's (the tools).
ChromiumPage *PageForSwipe(id viewDelegate) {
    SEL viewSelector = NSSelectorFromString(@"viewThatWantsHistoryOverlay");
    if (![viewDelegate respondsToSelector:viewSelector]) return nil;
    id view = ((id (*)(id, SEL))objc_msgSend)(viewDelegate, viewSelector);
    return [view isKindOfClass:NSView.class] ? PageContaining((NSView *)view) : nil;
}

BOOL CanSwipe(id self, SEL _cmd, int direction, NSWindow *window) {
    ChromiumPage *page = PageForSwipe(self);
    if (page == nil) return gChromeCanSwipe != nullptr && gChromeCanSwipe(self, _cmd, direction, window);
    return [page canNavigateForward:direction == 1];
}

void Swipe(id self, SEL _cmd, int direction, NSWindow *window) {
    ChromiumPage *page = PageForSwipe(self);
    if (page != nil) {
        [page navigateForward:direction == 1];
    } else if (gChromeSwipe != nullptr) {
        gChromeSwipe(self, _cmd, direction, window);
    }
}

/// `name` as `cls` itself defines it, taking `types`; nil when it doesn't, or takes something else.
/// (An inherited method must never be replaced: that would change it for every class that shares it.)
Method OwnMethod(Class cls, NSString *name, const char *types) {
    if (cls == Nil) return nullptr;
    SEL selector = NSSelectorFromString(name);
    unsigned int count = 0;
    Method *methods = class_copyMethodList(cls, &count);
    Method found = nullptr;
    for (unsigned int i = 0; i < count && found == nullptr; i++) {
        if (method_getName(methods[i]) == selector) found = methods[i];
    }
    free(methods);
    if (found == nullptr || strcmp(method_getTypeEncoding(found), types) != 0) return nullptr;
    return found;
}

void EnableHistorySwipe() {
    Class viewDelegate = NSClassFromString(@"ChromeRenderWidgetHostViewMacDelegate");
    if (viewDelegate == Nil || gChromeCanSwipe != nullptr) return;
    // (direction, window) in, a yes/no or nothing out: anything else is not the code this was written for.
    Method canSwipe = OwnMethod(viewDelegate, @"canNavigateInDirection:onWindow:", "B28@0:8i16@20");
    Method swipe = OwnMethod(viewDelegate, @"navigateInDirection:onWindow:", "v28@0:8i16@20");
    if (canSwipe == nullptr || swipe == nullptr) return;
    if (![viewDelegate instancesRespondToSelector:NSSelectorFromString(@"viewThatWantsHistoryOverlay")]) return;
    gChromeCanSwipe = (CanSwipeFunction)method_setImplementation(canSwipe, (IMP)CanSwipe);
    gChromeSwipe = (SwipeFunction)method_setImplementation(swipe, (IMP)Swipe);
}

// MARK: - Clicks on the page view
//
// Chromium's page view (`RenderWidgetHostViewCocoa`) leaves two mouse questions to Chrome's own
// window, which Base's window doesn't answer the same way:
//  - It says a press on it may move the window. Base's window has no title bar of its own, so the
//    top of a page sits where the title bar would be, and pressing there moved the window instead
//    of clicking the page.
//  - It turns down the first click into a window at the back, so that click only brought the window
//    forward. Over a page it now also clicks, as in Safari.
// Both are answered for views inside Base's pages only; anywhere else Chromium's own answer stands.
// As with the swipe, the methods are found by name and nothing is replaced if they have changed.

typedef BOOL (*ViewFlagFunction)(id, SEL);
typedef BOOL (*FirstMouseFunction)(id, SEL, NSEvent *);
ViewFlagFunction gChromeMovesWindow = nullptr;
FirstMouseFunction gChromeAcceptsFirstMouse = nullptr;

bool InsideBaseView(id view) {
    if (![view isKindOfClass:NSView.class]) return false;
    for (NSView *ancestor = view; ancestor != nil; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:ChromiumHostView.class]) return true;
    }
    return false;
}

BOOL PageViewMovesWindow(id self, SEL _cmd) {
    if (InsideBaseView(self)) return NO;
    return gChromeMovesWindow(self, _cmd);
}

BOOL PageViewAcceptsFirstMouse(id self, SEL _cmd, NSEvent *event) {
    if (InsideBaseView(self)) return YES;
    return gChromeAcceptsFirstMouse(self, _cmd, event);
}

void AdjustPageViewClicks() {
    static bool adjusted = false;
    Class pageView = NSClassFromString(@"RenderWidgetHostViewCocoa");
    if (pageView == Nil || adjusted) return;
    adjusted = true;
    Method movesWindow = OwnMethod(pageView, @"mouseDownCanMoveWindow", "B16@0:8");
    Method firstMouse = OwnMethod(pageView, @"acceptsFirstMouse:", "B24@0:8@16");
    if (movesWindow != nullptr) gChromeMovesWindow = (ViewFlagFunction)method_setImplementation(movesWindow, (IMP)PageViewMovesWindow);
    if (firstMouse != nullptr) {
        gChromeAcceptsFirstMouse = (FirstMouseFunction)method_setImplementation(firstMouse, (IMP)PageViewAcceptsFirstMouse);
    }
}

}  // namespace

// MARK: - Security: what every profile is set up with

namespace {

/// The lists in a profile where Chromium files the answer to a permission question, per site.
const char *const kPermissionAnswerLists[] = {
    "geolocation", "geolocation_with_options", "clipboard", "notifications", "media_stream_camera", "media_stream_mic",
    "midi_sysex", "idle_detection", "local_fonts", "window_placement",
};

void SetProfilePreference(CefRefPtr<CefRequestContext> context, const std::string &name, CefRefPtr<CefValue> value) {
    if (!context->HasPreference(name)) return;
    CefString error;
    if (!context->SetPreference(name, value, error)) {
        NSLog(@"Base: couldn't set Chromium's %s: %@", name.c_str(), ToNSString(error));
    }
}

/// Empties those lists. Chromium keeps an allowed permission for the site in every tab and across
/// restarts; Base promises the user less ("until you leave or reload the page") and has no screen
/// for taking an answer back, so nothing may be left behind in them. Pages take back their own
/// answers as they go (see `PageClient::ForgetGrantedPermissions`); this is for what a crash left.
void ForgetPermissionAnswers(CefRefPtr<CefRequestContext> context) {
    if (!context) return;
    for (const char *list : kPermissionAnswerLists) {
        CefRefPtr<CefValue> empty = CefValue::Create();
        empty->SetDictionary(CefDictionaryValue::Create());
        SetProfilePreference(context, std::string("profile.content_settings.exceptions.") + list, empty);
    }
}

/// Session: plain-http sites. Chromium tries https first for an http address and goes back to http
/// when that fails. With "Always use secure connections" on (Chromium's default now) it stops there
/// with a warning page of its own instead, which Base can't show (its error page would stand in
/// for it, saying the page was "blocked"). In Base the http page loads, and the address field
/// calls it not secure. The silent upgrade to https stays.
void LoadPlainHttpSites(CefRefPtr<CefRequestContext> context) {
    CefRefPtr<CefValue> no = CefValue::Create();
    no->SetBool(false);
    for (const char *name : {"https_only_mode_enabled", "https_first_balanced_mode_enabled", "https_first_mode_incognito_enabled"}) {
        SetProfilePreference(context, name, no);
    }
}

/// Called for every profile, private ones too, once Chromium has opened it.
void ApplyProfileSafety(CefRefPtr<CefRequestContext> context) {
    if (!context) return;
    // A page whose certificate fails stays unreachable. Left alone, Chromium's own warning page
    // offers "Proceed anyway" (and accepts a typed pass phrase), then remembers the exception for
    // a week. Base shows its own error page, which has no such way through.
    CefRefPtr<CefValue> no = CefValue::Create();
    no->SetBool(false);
    SetProfilePreference(context, "ssl.error_override_allowed", no);
    // Exceptions made before this was switched off must not keep working.
    context->ClearCertificateExceptions(nullptr);
    // Answers filed by an earlier run (or left by a crash) end with that run.
    ForgetPermissionAnswers(context);
    LoadPlainHttpSites(context);
}

/// The handler for private pages, which have no settings of their own otherwise.
class PrivateProfileHandler : public CefRequestContextHandler {
   public:
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> request_context) override { ApplyProfileSafety(request_context); }

   private:
    IMPLEMENT_REFCOUNTING(PrivateProfileHandler);
};

}  // namespace

namespace {

class PageClient : public CefClient,
                   public CefContextMenuHandler,
                   public CefDisplayHandler,
                   public CefDownloadHandler,
                   public CefFindHandler,
                   public CefFocusHandler,
                   public CefJSDialogHandler,
                   public CefKeyboardHandler,
                   public CefLifeSpanHandler,
                   public CefLoadHandler,
                   public CefPermissionHandler,
                   public CefRequestHandler {
   public:
    explicit PageClient(ChromiumPage *page) : page_(page) {}

    void Detach() { page_ = nil; }

    // Session: a page on its way. Chromium makes a page in the background and is handed only the
    // address of the view to put it in, without keeping that view alive. So the view is held here
    // from the moment Chromium is asked until the page has closed (or will never come), and the page
    // counts as on its way until it arrives: quitting waits for it too.

    /// Chromium has been asked to make this client's page inside `parent`.
    void BrowserComing(NSView *parent) {
        parent_ = parent;
        if (on_the_way_) return;
        on_the_way_ = true;
        gPagesOnTheWay += 1;
    }

    /// The page arrived (it is counted as open from now on) or will never come.
    void BrowserArrived() {
        if (!on_the_way_) return;
        on_the_way_ = false;
        gPagesOnTheWay -= 1;
        FireWhenAllClosedIfDone();
    }

    void BrowserNotComing() {
        parent_ = nil;
        BrowserArrived();
    }

    bool IsOnTheWay() const { return on_the_way_; }

    // Session: closing a page that is downloading.
    // Chromium cancels the downloads of a page that closes. So a page closed while one is running
    // is only emptied and hidden, and closed for real when its last download ends (or at quitting).

    /// Closes the page's browser, now or once its downloads are done. `host` is the view it sits in.
    void Close(CefRefPtr<CefBrowser> browser, NSView *host) {
        if (closing_browser_) return;
        if (downloads_.empty()) {
            browser->GetHost()->CloseBrowser(true);
            // Quitting: even a forced close first waits for the page's own unload code, which some
            // sites (Trello) take seconds over. Nothing is lost by leaving the page to CefShutdown.
            if (gQuitting) LeaveForShutdownSoon();
            return;
        }
        closing_browser_ = browser;
        // Chromium destroys a page whose view goes away, so the view is kept as well.
        closing_host_ = host;
        CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle()).hidden = YES;
        // The page itself is done with: nothing of it may keep running or playing.
        browser->GetHost()->SetAudioMuted(true);
        browser->GetMainFrame()->LoadURL("about:blank");
        ClosingLater().insert(this);
    }

    void FinishClosing() {
        ClosingLater().erase(this);
        CefRefPtr<CefBrowser> browser = closing_browser_;
        closing_browser_ = nullptr;
        if (!browser) return;
        browser->GetHost()->CloseBrowser(true);
        if (gQuitting) LeaveForShutdownSoon();
    }

    /// Quitting: nothing waits for downloads any more.
    static void FinishAllClosing() {
        std::set<PageClient *> waiting = ClosingLater();
        for (PageClient *client : waiting) client->FinishClosing();
    }

    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefDisplayHandler> GetDisplayHandler() override { return this; }
    CefRefPtr<CefDownloadHandler> GetDownloadHandler() override { return this; }
    CefRefPtr<CefFindHandler> GetFindHandler() override { return this; }
    CefRefPtr<CefFocusHandler> GetFocusHandler() override { return this; }
    CefRefPtr<CefJSDialogHandler> GetJSDialogHandler() override { return this; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
    CefRefPtr<CefPermissionHandler> GetPermissionHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

    // Unsent input
    // A suspended tab loads its page again when selected, so what the user typed into it and hasn't
    // sent would be gone; a tab holding any is left alone. Whether it does is worked out where a
    // page can't interfere:
    //   - here, from the keys Chromium passes on while the keyboard is in an editable part of the
    //     page (OnPreKeyEvent) and from the edit commands of Base's menus (`performEdit:`);
    //   - in the page's process, by the helper (ChromiumHelper/main.cc), which hears of every edit
    //     the user makes, also those made without a key: a checkbox, a file chosen, dictation, a
    //     drop. It says so with the message below.
    // Either is enough. Both can only say "the user did something", never "nothing to lose", so
    // the worst a page, or a process taken over by one, can do is keep its own tab in memory.

    bool OnProcessMessageReceived(CefRefPtr<CefBrowser> browser,
                                  CefRefPtr<CefFrame> frame,
                                  CefProcessId source_process,
                                  CefRefPtr<CefProcessMessage> message) override {
        if (source_process != PID_RENDERER || message->GetName().ToString() != kInputMessage) return false;
        [page_ receivedInput];
        return true;
    }

    // Display

    void OnAddressChange(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, const CefString &url) override {
        if (frame->IsMain()) [page_.delegate chromiumPage:page_ didChangeAddress:ToNSString(url)];
    }

    void OnTitleChange(CefRefPtr<CefBrowser> browser, const CefString &title) override {
        [page_.delegate chromiumPage:page_ didChangeTitle:ToNSString(title)];
    }

    /// The page sets the pointer only while it is what the pointer is over. Chromium follows the
    /// mouse over the whole page, even where something of Base's is on top of it (the command bar,
    /// the sidebar peeking out): there the text cursor of a field or the hand of a button stays.
    bool OnCursorChange(CefRefPtr<CefBrowser> browser,
                        CefCursorHandle cursor,
                        cef_cursor_type_t type,
                        const CefCursorInfo &custom_cursor_info) override {
        NSView *view = page_.view;
        NSView *content = view.window.contentView;
        if (view == nil || content == nil || content.superview == nil) return true;
        // In the coordinates `hitTest:` takes: those of the content view's superview.
        NSPoint point = [content.superview convertPoint:view.window.mouseLocationOutsideOfEventStream fromView:nil];
        NSView *under = [content hitTest:point];
        return under == nil || ![under isDescendantOf:view];
    }

    void OnFaviconURLChange(CefRefPtr<CefBrowser> browser, const std::vector<CefString> &icon_urls) override {
        NSMutableArray<NSString *> *addresses = [NSMutableArray array];
        for (const auto &url : icon_urls) [addresses addObject:ToNSString(url)];
        [page_.delegate chromiumPage:page_ didChangeIconAddresses:addresses];
    }

    void OnStatusMessage(CefRefPtr<CefBrowser> browser, const CefString &value) override {
        [page_.delegate chromiumPage:page_ didHoverLink:ToNSString(value)];
    }

    void OnLoadingProgressChange(CefRefPtr<CefBrowser> browser, double progress) override {
        [page_.delegate chromiumPage:page_ didChangeProgress:progress];
    }

    void OnFullscreenModeChange(CefRefPtr<CefBrowser> browser, bool fullscreen) override {
        [page_.delegate chromiumPage:page_ didChangeFullscreen:fullscreen];
    }

    void OnMediaAccessChange(CefRefPtr<CefBrowser> browser, bool has_video_access, bool has_audio_access) override {
        [page_ mediaAccessChangedCamera:has_video_access microphone:has_audio_access];
    }

    bool OnAutoResize(CefRefPtr<CefBrowser> browser, const CefSize &new_size) override {
        // Only the page's owner decides how big its view is: Chromium would otherwise resize the
        // window the page sits in.
        [page_ contentWantsSize:NSMakeSize(new_size.width, new_size.height)];
        return true;
    }

    // Context menu: Base draws its own, so Chromium's is always dismissed.

    bool RunContextMenu(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefContextMenuParams> params,
                        CefRefPtr<CefMenuModel> model,
                        CefRefPtr<CefRunContextMenuCallback> callback) override {
        callback->Cancel();
        if (page_ == nil) return true;
        ChromiumContextInfo *info = [[ChromiumContextInfo alloc] init];
        auto text = [](const CefString &value) -> NSString * { return value.empty() ? nil : ToNSString(value); };
        info.linkAddress = text(params->GetLinkUrl());
        CefContextMenuParams::MediaType media = params->GetMediaType();
        if (media == CM_MEDIATYPE_IMAGE) info.imageAddress = text(params->GetSourceUrl());
        if (media == CM_MEDIATYPE_VIDEO || media == CM_MEDIATYPE_AUDIO) info.mediaAddress = text(params->GetSourceUrl());
        info.mediaIsAudio = media == CM_MEDIATYPE_AUDIO;
        int playing = params->GetMediaStateFlags();
        info.mediaIsPaused = playing & CM_MEDIAFLAG_PAUSED;
        info.mediaIsMuted = playing & CM_MEDIAFLAG_MUTED;
        info.mediaHasAudio = playing & CM_MEDIAFLAG_HAS_AUDIO;
        info.mediaLoops = playing & CM_MEDIAFLAG_LOOP;
        info.mediaShowsControls = playing & CM_MEDIAFLAG_CONTROLS;
        info.mediaCanToggleControls = playing & CM_MEDIAFLAG_CAN_TOGGLE_CONTROLS;
        if (frame) info.frameIdentifier = text(frame->GetIdentifier());
        if (frame && !frame->IsMain()) info.frameAddress = text(params->GetFrameUrl());
        info.selection = ToNSString(params->GetSelectionText());
        info.isEditable = params->IsEditable();
        int edit = params->GetEditStateFlags();
        info.canUndo = edit & CM_EDITFLAG_CAN_UNDO;
        info.canRedo = edit & CM_EDITFLAG_CAN_REDO;
        info.canCut = edit & CM_EDITFLAG_CAN_CUT;
        info.canCopy = edit & CM_EDITFLAG_CAN_COPY;
        info.canPaste = edit & CM_EDITFLAG_CAN_PASTE;
        info.canSelectAll = edit & CM_EDITFLAG_CAN_SELECT_ALL;
        info.misspelledWord = text(params->GetMisspelledWord());
        std::vector<CefString> suggestions;
        params->GetDictionarySuggestions(suggestions);
        NSMutableArray<NSString *> *words = [NSMutableArray array];
        for (const auto &word : suggestions) [words addObject:ToNSString(word)];
        info.spellingSuggestions = words;
        info.location = NSMakePoint(params->GetXCoord(), params->GetYCoord());
        ChromiumPage *page = page_;
        // Shown after this call returns: a menu runs its own event loop, and Chromium must not be
        // kept waiting inside its callback while that happens.
        dispatch_async(dispatch_get_main_queue(), ^{
            [page.delegate chromiumPage:page showContextMenuFor:info];
        });
        return true;
    }

    // Downloads

    bool OnBeforeDownload(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefDownloadItem> download_item,
                          const CefString &suggested_name,
                          CefRefPtr<CefBeforeDownloadCallback> callback) override {
        // Security: whether this is private browsing is asked of Chromium, not of the tab. The tab
        // may be gone already (a link that only starts a download), and its file must still not be
        // listed once the private window closes. Private pages are the ones with no folder on disk.
        CefRefPtr<CefRequestContext> context = browser->GetHost()->GetRequestContext();
        BOOL isPrivate = context && context->GetCachePath().empty();
        NSString *path = [gDownloadDelegate chromiumDownload:download_item->GetId()
                                            pathForFileNamed:ToNSString(suggested_name)
                                                        from:ToNSString(download_item->GetURL())
                                                        page:page_
                                                   isPrivate:isPrivate];
        if (path == nil) return false;
        callback->Continue(ToCefString(path), false);
        DownloadChanged(download_item->GetId(), true);
        // Session: lets a tab that was opened only for this file close itself. After this call
        // returns, since closing the page from inside it would pull the download from under Chromium.
        ChromiumPage *page = page_;
        dispatch_async(dispatch_get_main_queue(), ^{
            [page.delegate chromiumPageDidStartDownload:page];
        });
        return true;
    }

    void OnDownloadUpdated(CefRefPtr<CefBrowser> browser,
                           CefRefPtr<CefDownloadItem> download_item,
                           CefRefPtr<CefDownloadItemCallback> callback) override {
        if (gDownloads == nullptr) gDownloads = new std::map<uint32_t, CefRefPtr<CefDownloadItemCallback>>();
        uint32_t identifier = download_item->GetId();
        NSInteger state = 0;
        if (download_item->IsComplete()) state = 1;
        else if (download_item->IsCanceled()) state = 2;
        else if (download_item->IsInterrupted()) state = 3;
        if (state == 0) {
            (*gDownloads)[identifier] = callback;
        } else {
            gDownloads->erase(identifier);
        }
        // Session: a page closed meanwhile is waiting for its downloads to end (see Close).
        DownloadChanged(identifier, state == 0);
        int percent = download_item->GetPercentComplete();
        [gDownloadDelegate chromiumDownload:identifier
                                didProgress:(percent < 0 ? -1.0 : percent / 100.0)
                                   received:download_item->GetReceivedBytes()
                                      total:download_item->GetTotalBytes()
                             bytesPerSecond:download_item->GetCurrentSpeed()
                                      state:state];
    }

    // Find

    void OnFindResult(CefRefPtr<CefBrowser> browser,
                      int identifier,
                      int count,
                      const CefRect &selectionRect,
                      int activeMatchOrdinal,
                      bool finalUpdate) override {
        // While Chromium is still counting, "none" only means none so far.
        if (count < 0 || (count == 0 && !finalUpdate)) return;
        if (finalUpdate && count > 0 && activeMatchOrdinal > 0) {
            [page_ findSelectedMatchAt:NSMakeRect(selectionRect.x, selectionRect.y, selectionRect.width, selectionRect.height)];
        }
        [page_.delegate chromiumPage:page_ didFind:count current:MAX(activeMatchOrdinal, 0)];
    }

    // JavaScript dialogs

    bool OnJSDialog(CefRefPtr<CefBrowser> browser,
                    const CefString &origin_url,
                    JSDialogType dialog_type,
                    const CefString &message_text,
                    const CefString &default_prompt_text,
                    CefRefPtr<CefJSDialogCallback> callback,
                    bool &suppress_message) override {
        if (page_ == nil || page_.delegate == nil) {
            suppress_message = true;
            return false;
        }
        NSInteger kind = dialog_type == JSDIALOGTYPE_ALERT ? 0 : (dialog_type == JSDIALOGTYPE_CONFIRM ? 1 : 2);
        [page_.delegate chromiumPage:page_
                    showDialogOfKind:kind
                             message:ToNSString(message_text)
                         defaultText:ToNSString(default_prompt_text)
                              origin:ToNSString(origin_url)
                          completion:^(BOOL accepted, NSString *text) {
                              callback->Continue(accepted, ToCefString(text ?: @""));
                          }];
        return true;
    }

    bool OnBeforeUnloadDialog(CefRefPtr<CefBrowser> browser,
                              const CefString &message_text,
                              bool is_reload,
                              CefRefPtr<CefJSDialogCallback> callback) override {
        if (page_ == nil || page_.delegate == nil) {
            callback->Continue(true, CefString());
            return true;
        }
        [page_.delegate chromiumPage:page_
                      confirmLeaving:^(BOOL leave) {
                          callback->Continue(leave, CefString());
                      }];
        return true;
    }

    // Security: a dialog never outlives its page. Chromium calls this when the page goes away
    // (navigation, closing); a question left on screen would be answered on behalf of the next one.
    void OnResetDialogState(CefRefPtr<CefBrowser> browser) override {
        // Asked right here, so that only the dialogs of the page that went away are taken down
        // (the delegate does that after this call returns: see the header).
        [page_.delegate chromiumPageDidResetDialogs:page_];
    }

    // Keyboard. A key goes to the page first and, when the page has no use for it, to Base's menus
    // (⌘F, ⌘R, ⌘S…). The exceptions are taken before the page sees them: Base's tab and window
    // commands (⌘T, ⌘W, ⌘Q… — the delegate says which), and Esc while a page fills the screen.
    //
    // Nothing is acted on inside these two calls. Chromium is in the middle of its own work here,
    // and a command that then waits (Quit waiting for pages to close, a save panel) would leave it
    // stuck in that call, unable to do the work being waited for. So: after it returns.

    bool OnPreKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent &event, CefEventHandle os_event, bool *is_keyboard_shortcut) override {
        // Unsent input: every key on its way to the page is reported, whoever ends up using it.
        if (event.type == KEYEVENT_RAWKEYDOWN && page_ != nil) {
            id<ChromiumPageDelegate> delegate = page_.delegate;
            if ([delegate respondsToSelector:@selector(chromiumPage:didPressKey:command:inEditableField:)]) {
                [delegate chromiumPage:page_
                           didPressKey:event.windows_key_code
                               command:(event.modifiers & EVENTFLAG_COMMAND_DOWN) != 0
                       inEditableField:event.focus_on_editable_field != 0];
            }
        }
        NSEvent *key = CAST_CEF_EVENT_HANDLE_TO_NSEVENT(os_event);
        if (key == nil || key.type != NSEventTypeKeyDown || event.type != KEYEVENT_RAWKEYDOWN || page_ == nil) return false;
        // A key an input method is using to compose text is not a command.
        if (event.windows_key_code == kKeyUsedByInputMethod) return false;
        void (^work)(void) = nil;
        if (key.keyCode == kEscapeKey && browser->GetHost()->IsFullscreen()) {
            // A page can't hold on to the whole screen: Esc always gets it back, as in any browser.
            work = ^{
                browser->GetHost()->ExitFullscreen(true);
            };
        } else {
            work = [page_.delegate chromiumPage:page_ handleKey:key beforePage:YES];
        }
        if (work == nil) return false;
        PerformKeyCommandSoon(work);
        return true;
    }

    bool OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent &event, CefEventHandle os_event) override {
        NSEvent *key = CAST_CEF_EVENT_HANDLE_TO_NSEVENT(os_event);
        if (key == nil || key.type != NSEventTypeKeyDown) return false;
        // One press can come by twice, as the key and as the character it types: act on the key only.
        // Answering "handled" for both keeps Chromium from offering it to the menus itself.
        if (event.type != KEYEVENT_RAWKEYDOWN) return true;
        void (^work)(void) = [page_.delegate chromiumPage:page_ handleKey:key beforePage:NO];
        if (work == nil) {
            work = ^{
                [NSApp.mainMenu performKeyEquivalent:key];
            };
        }
        PerformKeyCommandSoon(work);
        return true;
    }

    // Focus: a page has the keyboard when Base gives it or the user clicks in it. Asking for it (a
    // page that focuses itself as it loads, a navigation) doesn't take it from wherever the user
    // is typing: the address field, the find field.

    bool OnSetFocus(CefRefPtr<CefBrowser> browser, FocusSource source) override {
        // A page being closed (still in its tab's view while it unloads) never takes it.
        if (page_ == nil) return true;
        return ![page_ mayTakeFocus];
    }

    // Permissions

    bool OnRequestMediaAccessPermission(CefRefPtr<CefBrowser> browser,
                                        CefRefPtr<CefFrame> frame,
                                        const CefString &requesting_origin,
                                        uint32_t requested_permissions,
                                        CefRefPtr<CefMediaAccessCallback> callback) override {
        // Security: camera and microphone only. Sharing the screen is refused: Chromium would start
        // on the whole screen at once, with no chance for the user to pick a window or to see what
        // is being shared. Anything else in the request, now or in a later Chromium, refuses it all.
        const uint32_t known = CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE | CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE;
        if (page_ == nil || page_.delegate == nil || requested_permissions == 0 || (requested_permissions & ~known) != 0) {
            callback->Cancel();
            return true;
        }
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        if (requested_permissions & CEF_MEDIA_PERMISSION_DEVICE_VIDEO_CAPTURE) [names addObject:@"camera"];
        if (requested_permissions & CEF_MEDIA_PERMISSION_DEVICE_AUDIO_CAPTURE) [names addObject:@"microphone"];
        // The frame that asks is named by its own address: a frame from another site inside the
        // page must not be passed off as the page.
        [page_.delegate chromiumPage:page_
                              origin:ToNSString(requesting_origin)
                    wantsPermissions:names
                          completion:^(BOOL allowed) {
                              if (allowed) {
                                  callback->Continue(requested_permissions);
                              } else {
                                  callback->Cancel();
                              }
                          }];
        return true;
    }

    bool OnShowPermissionPrompt(CefRefPtr<CefBrowser> browser,
                                uint64_t prompt_id,
                                const CefString &requesting_origin,
                                uint32_t requested_permissions,
                                CefRefPtr<CefPermissionPromptCallback> callback) override {
        // Security: only what Base can put to the user in plain words, and can then deliver, is
        // asked about. Everything else is turned down without a question: notifications (Base has
        // nowhere to show them), keyboard and pointer lock, MIDI, fonts, protocol handlers, further
        // automatic downloads and whatever a later Chromium adds. A request that mixes a known kind
        // with an unknown one is turned down whole, so nothing is granted unseen.
        //
        // "Turned down" is always DISMISS, never DENY: Chromium files a DENY in the profile for
        // good, and Base has no screen where the user could take it back. Chromium stops a site
        // that keeps asking by itself, after three dismissals.
        const uint32_t known = CEF_PERMISSION_TYPE_CAMERA_STREAM | CEF_PERMISSION_TYPE_MIC_STREAM |
                               CEF_PERMISSION_TYPE_GEOLOCATION | CEF_PERMISSION_TYPE_CLIPBOARD;
        if (page_ == nil || page_.delegate == nil || requested_permissions == 0 || (requested_permissions & ~known) != 0) {
            callback->Continue(CEF_PERMISSION_RESULT_DISMISS);
            return true;
        }
        NSMutableArray<NSString *> *names = [NSMutableArray array];
        if (requested_permissions & CEF_PERMISSION_TYPE_CAMERA_STREAM) [names addObject:@"camera"];
        if (requested_permissions & CEF_PERMISSION_TYPE_MIC_STREAM) [names addObject:@"microphone"];
        if (requested_permissions & CEF_PERMISSION_TYPE_GEOLOCATION) [names addObject:@"location"];
        if (requested_permissions & CEF_PERMISSION_TYPE_CLIPBOARD) [names addObject:@"clipboard"];
        CefRefPtr<PageClient> client(this);
        std::string origin = requesting_origin.ToString();
        std::string page = browser->GetMainFrame()->GetURL().ToString();
        open_prompts_.insert(prompt_id);
        [page_.delegate chromiumPage:page_
                              origin:ToNSString(requesting_origin)
                    wantsPermissions:names
                          completion:^(BOOL allowed) {
                              // Chromium took the question back meanwhile (see OnDismissPermissionPrompt).
                              if (client->open_prompts_.erase(prompt_id) == 0) return;
                              // Chromium files an ACCEPT in the profile for good; remember to take it back.
                              if (allowed) client->granted_.push_back({origin, page, requested_permissions});
                              callback->Continue(allowed ? CEF_PERMISSION_RESULT_ACCEPT : CEF_PERMISSION_RESULT_DISMISS);
                          }];
        return true;
    }

    /// Chromium took a question back before it was answered: the frame that asked went away, the
    /// page navigated or closed. The sheet asking it goes too, granting nothing.
    void OnDismissPermissionPrompt(CefRefPtr<CefBrowser> browser,
                                   uint64_t prompt_id,
                                   cef_permission_request_result_t result) override {
        if (open_prompts_.erase(prompt_id) == 0) return;
        id<ChromiumPageDelegate> delegate = page_.delegate;
        if (page_ != nil && [delegate respondsToSelector:@selector(chromiumPageWithdrewPermissionRequest:)]) {
            [delegate chromiumPageWithdrewPermissionRequest:page_];
        }
    }

    /// Security: takes back what this page was allowed, when it is left, reloaded or closed. Only
    /// these answers: what other tabs are using right now (a call's camera) stays theirs.
    void ForgetGrantedPermissions(CefRefPtr<CefBrowser> browser) {
        if (granted_.empty() || !browser) return;
        CefRefPtr<CefRequestContext> context = browser->GetHost()->GetRequestContext();
        // Location is filed under two names while Chromium moves from one to the other.
        static const std::pair<uint32_t, cef_content_setting_types_t> kSettings[] = {
            {CEF_PERMISSION_TYPE_CAMERA_STREAM, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_CAMERA},
            {CEF_PERMISSION_TYPE_MIC_STREAM, CEF_CONTENT_SETTING_TYPE_MEDIASTREAM_MIC},
            {CEF_PERMISSION_TYPE_GEOLOCATION, CEF_CONTENT_SETTING_TYPE_GEOLOCATION},
            {CEF_PERMISSION_TYPE_GEOLOCATION, CEF_CONTENT_SETTING_TYPE_GEOLOCATION_WITH_OPTIONS},
            {CEF_PERMISSION_TYPE_CLIPBOARD, CEF_CONTENT_SETTING_TYPE_CLIPBOARD_READ_WRITE},
            {CEF_PERMISSION_TYPE_NOTIFICATIONS, CEF_CONTENT_SETTING_TYPE_NOTIFICATIONS},
        };
        for (const GrantedPermission &grant : granted_) {
            for (const auto &[permission, setting] : kSettings) {
                // No value: the answer is taken off file, and the site is asked again next time.
                if ((grant.permissions & permission) && context) context->SetWebsiteSetting(grant.origin, grant.page, setting, nullptr);
            }
        }
        granted_.clear();
    }

    // Life span

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       int popup_id,
                       const CefString &target_url,
                       const CefString &target_frame_name,
                       WindowOpenDisposition target_disposition,
                       bool user_gesture,
                       const CefPopupFeatures &popupFeatures,
                       CefWindowInfo &windowInfo,
                       CefRefPtr<CefClient> &client,
                       CefBrowserSettings &settings,
                       CefRefPtr<CefDictionaryValue> &extra_info,
                       bool *no_javascript_access) override {
        // Pop-ups need a click; a page can't open windows by itself.
        if (!user_gesture || page_ == nil || gQuitting) return true;
        BOOL background = target_disposition == CEF_WOD_NEW_BACKGROUND_TAB;
        ChromiumPage *target = [page_.delegate chromiumPage:page_ pageForNewTabWithAddress:ToNSString(target_url) inBackground:background];
        if (target == nil) return true;
        NSRect bounds = target.view.bounds;
        windowInfo.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(target.view),
                              CefRect(0, 0, (int)MAX(bounds.size.width, 1), (int)MAX(bounds.size.height, 1)));
        CefRefPtr<PageClient> target_client = static_cast<PageClient *>([target client].get());
        client = target_client;
        // Chromium makes this page itself; until it arrives the target must not start one of its own,
        // and its view must stay alive even if its tab closes meanwhile (see BrowserComing).
        [target willBeAdopted];
        target_client->BrowserComing(target.view);
        // Pop-ups that arrived or were given up on need no remembering.
        std::erase_if(pending_popups_, [](const auto &item) { return !item.second.client->IsOnTheWay(); });
        pending_popups_[popup_id] = {target, target_client};
        return false;
    }

    void OnBeforePopupAborted(CefRefPtr<CefBrowser> browser, int popup_id) override {
        // Chromium gave up on a pop-up it was allowed to make: its tab would stay empty for ever.
        auto found = pending_popups_.find(popup_id);
        if (found == pending_popups_.end()) return;
        ChromiumPage *target = found->second.page;
        CefRefPtr<PageClient> target_client = found->second.client;
        pending_popups_.erase(found);
        target_client->BrowserNotComing();
        [target adoptionFailed];
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        gOpenPages += 1;
        BrowserArrived();
        ProfilePageOpened(browser, this);
        if (page_ == nil) {
            // Its page object went away while Chromium was still making it. Nobody is left to
            // close it, and Chromium can't shut down while it is open.
            browser->GetHost()->CloseBrowser(true);
            return;
        }
        [page_ browserCreated:browser];
    }

    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        // CEF's default is to close the whole window the page sits in. Taking the page's own view
        // out of the window instead is what completes the close.
        // Done after this call returns: letting go of the view destroys the page, which Chromium
        // doesn't expect in the middle of asking whether it may close.
        NSView *view = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
        CefRefPtr<PageClient> client(this);
        dispatch_async(dispatch_get_main_queue(), ^{
            [view removeFromSuperview];
            client->ViewTakenOut();
        });
        return true;
    }

    // Session: quitting. Chromium only finishes closing a page once the view it made for it is freed.
    // A view that was in a window moments before can be kept alive (by AppKit or Chromium) until
    // another page view takes its place in the window, which never happens while quitting. Such a
    // page is out of sight and told to close; CefShutdown finishes it (calling OnBeforeClose). So
    // quitting waits for it only briefly instead of until its time runs out.

    /// The page's view is out of the window and Chromium has been told to close the page.
    void ViewTakenOut() {
        if (closed_) return;
        TakenOut().insert(this);
        if (gQuitting) LeaveForShutdownSoon();
    }

    /// Quitting started: pages already taken out of sight get the same short wait.
    static void LeaveAllTakenOutForShutdownSoon() {
        for (PageClient *client : TakenOut()) client->LeaveForShutdownSoon();
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        gOpenPages -= 1;
        closed_ = true;
        TakenOut().erase(this);
        if (left_for_shutdown_) {
            left_for_shutdown_ = false;
            gPagesLeftForShutdown -= 1;
        }
        // Security: so does closing the tab.
        ForgetGrantedPermissions(browser);
        ProfilePageClosed(browser);
        closing_host_ = nil;
        // Session: Chromium is done with the view the page was made in.
        parent_ = nil;
        [page_ browserClosed];
        FireWhenAllClosedIfDone();
    }

    // Load

    void OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool isLoading, bool canGoBack, bool canGoForward) override {
        [page_ loadingChanged:isLoading];
        [page_.delegate chromiumPage:page_ didChangeLoading:isLoading canGoBack:canGoBack canGoForward:canGoForward];
    }

    void OnLoadStart(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, TransitionType transition_type) override {
        // Security: a new document in the tab ends what the last one was allowed.
        if (frame->IsMain()) ForgetGrantedPermissions(browser);
        // Unsent input: a document reached with Back or Forward has its form filled in again.
        if (frame->IsMain()) [page_ documentStartedFromHistory:(transition_type & TT_FORWARD_BACK_FLAG) != 0];
        if (frame->IsMain()) [page_.delegate chromiumPageDidStartLoad:page_];
    }

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int httpStatusCode) override {
        if (frame->IsMain()) [page_.delegate chromiumPage:page_ didFinishLoadWithStatus:httpStatusCode];
    }

    void OnLoadError(CefRefPtr<CefBrowser> browser,
                     CefRefPtr<CefFrame> frame,
                     ErrorCode errorCode,
                     const CefString &errorText,
                     const CefString &failedUrl) override {
        if (!frame->IsMain()) return;
        [page_.delegate chromiumPage:page_ didFailLoadOf:ToNSString(failedUrl) code:errorCode text:ToNSString(errorText)];
    }

    // Request

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request,
                        bool user_gesture,
                        bool is_redirect) override {
        // Security: frames inside the page are left to Chromium. A frame sent to mailto: or another
        // app's link simply fails to load: nothing here hands such a link to macOS for it, so a
        // frame (an advert, say) can't start another app.
        if (!frame->IsMain() || page_ == nil) return false;
        return ![page_.delegate chromiumPage:page_ shouldNavigateTo:ToNSString(request->GetURL()) userGesture:user_gesture];
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefFrame> frame,
                          const CefString &target_url,
                          WindowOpenDisposition target_disposition,
                          bool user_gesture) override {
        if (page_ == nil) return true;
        // Chromium also asks here when a page moves between a file and the web. That stays in the
        // tab it happens in, and goes on to OnBeforeBrowse like any other navigation.
        if (target_disposition == CEF_WOD_CURRENT_TAB) return false;
        // Security: everything below opens or saves something somewhere else, which only a click
        // may ask for; a script can't.
        if (!user_gesture) return true;
        NSString *address = ToNSString(target_url);
        NSString *lowercased = address.lowercaseString;
        BOOL isWeb = [lowercased hasPrefix:@"https:"] || [lowercased hasPrefix:@"http:"] || [lowercased hasPrefix:@"blob:"];
        // ⌥-click: save what the link points to.
        if (target_disposition == CEF_WOD_SAVE_TO_DISK) {
            if (isWeb || [lowercased hasPrefix:@"data:"]) browser->GetHost()->StartDownload(target_url);
            return true;
        }
        // ⌘-click, middle-click, ⇧-click: open the link in a tab of its own. Nothing else Chromium
        // can ask for here (a window of another kind, private browsing, picture in picture) is done.
        if (target_disposition != CEF_WOD_NEW_FOREGROUND_TAB && target_disposition != CEF_WOD_NEW_BACKGROUND_TAB &&
            target_disposition != CEF_WOD_NEW_WINDOW) {
            return true;
        }
        // Security: the new tab loads this address as if the user had typed it, which skips the
        // checks Chromium makes on what a page may open (a data: page with a made-up address, a
        // file). So only web addresses go to a new tab. The others get the rules of a navigation,
        // which hand other apps' links over to them, and are not opened here whatever they say.
        if (!isWeb) {
            [page_.delegate chromiumPage:page_ shouldNavigateTo:address userGesture:YES];
            return true;
        }
        BOOL background = target_disposition == CEF_WOD_NEW_BACKGROUND_TAB;
        ChromiumPage *target = [page_.delegate chromiumPage:page_ pageForNewTabWithAddress:address inBackground:background];
        [target loadAddress:address];
        return true;
    }

    bool OnCertificateError(CefRefPtr<CefBrowser> browser,
                            cef_errorcode_t cert_error,
                            const CefString &request_url,
                            CefRefPtr<CefSSLInfo> ssl_info,
                            CefRefPtr<CefCallback> callback) override {
        // Security: a certificate that doesn't check out is never accepted, and nobody is asked.
        // The load fails and Base shows its "connection isn't private" page (see ApplyProfileSafety
        // for the other half: Chromium's own warning page must not offer a way through either).
        return false;
    }

    bool OnSelectClientCertificate(CefRefPtr<CefBrowser> browser,
                                   bool isProxy,
                                   const CefString &host,
                                   int port,
                                   const X509CertificateList &certificates,
                                   CefRefPtr<CefSelectClientCertificateCallback> callback) override {
        // Security: a certificate from the keychain names its owner to the site. None is offered;
        // Chromium would otherwise bring up a chooser of its own.
        callback->Select(nullptr);
        return true;
    }

    bool GetAuthCredentials(CefRefPtr<CefBrowser> browser,
                            const CefString &origin_url,
                            bool isProxy,
                            const CefString &host,
                            int port,
                            const CefString &realm,
                            const CefString &scheme,
                            CefRefPtr<CefAuthCallback> callback) override {
        // Security: this arrives on Chromium's network thread, while the page and its delegate
        // belong to the main thread (the page may be going away there right now). Nothing of the
        // page is touched here: it is looked up, and the question asked, on the main thread.
        // A thread with no autorelease pool of its own: the strings made here are let go of at once.
        @autoreleasepool {
            CefRefPtr<PageClient> client(this);
            ChromiumSignInRequest *request = [[ChromiumSignInRequest alloc] init];
            request.host = ToNSString(host);
            request.port = port;
            request.realm = ToNSString(realm);
            request.address = ToNSString(origin_url);
            request.comesFromProxy = isProxy;
            dispatch_async(dispatch_get_main_queue(), ^{
                ChromiumPage *page = client->page_;
                id<ChromiumPageDelegate> delegate = page.delegate;
                if (page == nil || delegate == nil) {
                    callback->Cancel();
                    return;
                }
                [delegate chromiumPage:page
                   needsCredentialsFor:request
                            completion:^(NSString *user, NSString *password) {
                                if (user == nil) {
                                    callback->Cancel();
                                } else {
                                    callback->Continue(ToCefString(user), ToCefString(password ?: @""));
                                }
                            }];
            });
        }
        return true;
    }

    void OnRenderProcessTerminated(CefRefPtr<CefBrowser> browser,
                                   TerminationStatus status,
                                   int error_code,
                                   const CefString &error_string) override {
        [page_.delegate chromiumPageDidCrash:page_];
    }

   private:
    __weak ChromiumPage *page_;
    // Security: answers of "Allow" on file in the profile, to be taken back (ForgetGrantedPermissions).
    struct GrantedPermission {
        std::string origin;
        // The page it was asked in: some answers are filed per site and page together.
        std::string page;
        uint32_t permissions;
    };
    std::vector<GrantedPermission> granted_;
    /// Permission questions put to the user and not yet answered.
    std::set<uint64_t> open_prompts_;
    // Pages waiting for a pop-up Chromium is making for them, by Chromium's number for the pop-up.
    // The page's client too: it is told when the pop-up won't come even if the page is gone by then.
    struct PendingPopup {
        __weak ChromiumPage *page;
        CefRefPtr<PageClient> client;
    };
    std::map<int, PendingPopup> pending_popups_;
    // Session: the view this client's page is made in, and whether Chromium is still making it (see BrowserComing).
    NSView *parent_ = nil;
    bool on_the_way_ = false;
    // Session: Chromium reported the page closed; quitting no longer waits for it (see ViewTakenOut).
    bool closed_ = false;
    bool left_for_shutdown_ = false;

    /// Pages whose view is out of the window and whose close hasn't been reported yet.
    static std::set<PageClient *> &TakenOut() {
        static std::set<PageClient *> clients;
        return clients;
    }

    void LeaveForShutdownSoon() {
        CefRefPtr<PageClient> client(this);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kQuitCloseGrace * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (client->closed_ || client->left_for_shutdown_) return;
            client->left_for_shutdown_ = true;
            gPagesLeftForShutdown += 1;
            FireWhenAllClosedIfDone();
        });
    }
    // Downloads this page started that are still running, and what waits for them (see Close).
    std::set<uint32_t> downloads_;
    CefRefPtr<CefBrowser> closing_browser_;
    NSView *closing_host_ = nil;

    static std::set<PageClient *> &ClosingLater() {
        static std::set<PageClient *> clients;
        return clients;
    }

    void DownloadChanged(uint32_t identifier, bool running) {
        if (running) {
            downloads_.insert(identifier);
            return;
        }
        downloads_.erase(identifier);
        if (!downloads_.empty() || !closing_browser_) return;
        // After this call returns: Chromium is in the middle of reporting on the download.
        CefRefPtr<PageClient> client(this);
        dispatch_async(dispatch_get_main_queue(), ^{
            client->FinishClosing();
        });
    }

    IMPLEMENT_REFCOUNTING(PageClient);
};

// MARK: Session (back/forward list)

/// Collects a page's back/forward list. Chromium calls `Visit` for every entry before
/// `GetNavigationEntries` returns (it runs on the main thread, where it is asked).
class HistoryVisitor : public CefNavigationEntryVisitor {
   public:
    bool Visit(CefRefPtr<CefNavigationEntry> entry, bool current, int index, int total) override {
        ChromiumHistoryEntry *item = [[ChromiumHistoryEntry alloc] init];
        // The address as the user saw it: "view-source:…" rather than the page behind it.
        item.address = ToNSString(entry->GetDisplayURL());
        item.title = ToNSString(entry->GetTitle());
        if (current) current_ = (NSInteger)entries_.count;
        [entries_ addObject:item];
        return true;
    }

    NSMutableArray<ChromiumHistoryEntry *> *entries_ = [NSMutableArray array];
    NSInteger current_ = -1;

   private:
    IMPLEMENT_REFCOUNTING(HistoryVisitor);
};

CefRefPtr<CefRequestContext> ContextFor(NSString *profilePath) {
    if (gContexts == nullptr) gContexts = new std::map<std::string, CefRefPtr<CefRequestContext>>();
    std::string key = profilePath == nil ? "" : std::string(profilePath.UTF8String ?: "");
    auto found = gContexts->find(key);
    if (found != gContexts->end()) return found->second;
    CefRequestContextSettings settings;
    CefRefPtr<CefRequestContextHandler> handler;
    // An empty path keeps everything in memory, which is what a private window wants.
    if (profilePath != nil) {
        // The folder it was given when its data was last cleared, if it was.
        NSString *folder = ProfileFolderFor(profilePath);
        CefString(&settings.cache_path) = ToCefString(folder);
        settings.persist_session_cookies = true;
        handler = NewProfileHandler();
        ProfileWasOpened(folder);
    } else {
        // Security: private pages get the same safety settings as every profile.
        handler = new PrivateProfileHandler();
    }
    CefRefPtr<CefRequestContext> context = CefRequestContext::CreateContext(settings, handler);
    (*gContexts)[key] = context;
    return context;
}

}  // namespace

// MARK: - Website data (profiles, clearing, cookies)
//
// Each profile is a folder inside Chromium's root folder, with one storage context per profile;
// "" is the private one, kept in memory. A profile's pages are counted from the moment Chromium is
// asked for one until it has closed.
//
// Chromium has no call that empties a whole profile: the developer-tools protocol clears one origin
// at a time and can't list the origins that stored something. So clearing a profile gives it a new,
// empty folder and a new context on it, and its pages start over there. The old context is let go
// of once its last page has closed; the old folder is deleted once Chromium has stopped (when
// quitting, or at the next start before any profile is opened). Which folder a profile uses is
// noted in a small file next to the folders.

namespace {

// The list of profile folders to delete once Chromium no longer has them open.
NSString *const kRemovalsFile = @"ProfilesToRemove";
// Profiles that moved to a new folder when they were cleared: one "<profile> <folder>" per line.
NSString *const kFoldersFile = @"ProfileFolders";
// How long a cookie import or cache clearing waits for Chromium before reporting what it has.
const NSTimeInterval kAnswerTimeout = 60;
// What a context is filed under once it has been let go of (see RetireContext).
const std::string kRetiredPrefix = "retired:";

struct ProfileState {
    // Pages Chromium has made and not yet closed.
    int open = 0;
    // Pages asked for that Chromium hasn't made yet.
    int creating = 0;
};

// By profile folder; "" is the private one.
std::map<std::string, ProfileState> *gProfiles = nullptr;
// Which profile each open page belongs to, by Chromium's number for the page.
std::map<int, std::string> *gPageProfiles = nullptr;
// Pages Chromium is making, by the client object waiting for them.
std::map<void *, std::string> *gCreatingPages = nullptr;
// Where all profile folders live (set while Chromium runs).
NSString *gRootPath = nil;
// Folders Chromium has opened in this run: they can't be deleted before it stops.
NSMutableSet<NSString *> *gOpenedFolders = nil;
// The profile -> folder notes while Chromium runs (kept here even when saving them failed).
NSMutableDictionary<NSString *, NSString *> *gFolders = nil;
int gRetiredCount = 0;

std::string ProfileKey(NSString *profilePath) {
    return profilePath == nil ? "" : std::string(profilePath.UTF8String ?: "");
}

ProfileState &StateFor(const std::string &key) {
    if (gProfiles == nullptr) gProfiles = new std::map<std::string, ProfileState>();
    return (*gProfiles)[key];
}

void ProfileWasOpened(NSString *folder) {
    if (gOpenedFolders == nil) gOpenedFolders = [NSMutableSet set];
    [gOpenedFolders addObject:folder.lastPathComponent];
}

/// A context that was let go of goes once none of its pages is left.
void DropIfRetiredAndIdle(const std::string &key) {
    if (key.rfind(kRetiredPrefix, 0) != 0) return;
    ProfileState &state = StateFor(key);
    if (state.open > 0 || state.creating > 0) return;
    if (gContexts != nullptr) gContexts->erase(key);
    gProfiles->erase(key);
}

/// Pages asked for in the profile from now on get a new context. The pages still open keep the old
/// one, filed under a name of its own, until the last of them has closed.
void RetireContext(const std::string &key) {
    if (gContexts == nullptr) return;
    auto found = gContexts->find(key);
    if (found == gContexts->end()) return;
    std::string retired = kRetiredPrefix + std::to_string(++gRetiredCount);
    (*gContexts)[retired] = found->second;
    gContexts->erase(found);
    StateFor(retired) = StateFor(key);
    gProfiles->erase(key);
    if (gPageProfiles != nullptr) {
        for (auto &entry : *gPageProfiles) {
            if (entry.second == key) entry.second = retired;
        }
    }
    if (gCreatingPages != nullptr) {
        for (auto &entry : *gCreatingPages) {
            if (entry.second == key) entry.second = retired;
        }
    }
    DropIfRetiredAndIdle(retired);
}

/// A page is on its way: Chromium has been asked to make it for `client`.
void ProfilePageCreating(void *client, NSString *profilePath) {
    if (gCreatingPages == nullptr) gCreatingPages = new std::map<void *, std::string>();
    std::string key = ProfileKey(profilePath);
    (*gCreatingPages)[client] = key;
    StateFor(key).creating += 1;
}

/// Takes `client` off the list of pages being made. Returns false when it wasn't on it.
bool ProfilePageArrived(void *client, std::string &key) {
    if (gCreatingPages == nullptr) return false;
    auto making = gCreatingPages->find(client);
    if (making == gCreatingPages->end()) return false;
    key = making->second;
    gCreatingPages->erase(making);
    ProfileState &state = StateFor(key);
    if (state.creating > 0) state.creating -= 1;
    return true;
}

/// Chromium refused to make the page.
void ProfilePageNotCreated(void *client) {
    std::string key;
    if (ProfilePageArrived(client, key)) DropIfRetiredAndIdle(key);
}

void ProfilePageOpened(CefRefPtr<CefBrowser> browser, void *client) {
    std::string key;
    if (!ProfilePageArrived(client, key)) {
        // A pop-up: Chromium made it by itself, in the profile of the page that opened it.
        key = "?";
        CefRefPtr<CefRequestContext> context = browser->GetHost()->GetRequestContext();
        if (gContexts != nullptr && context) {
            for (const auto &entry : *gContexts) {
                if (!entry.second->IsSame(context)) continue;
                key = entry.first;
                break;
            }
        }
    }
    if (gPageProfiles == nullptr) gPageProfiles = new std::map<int, std::string>();
    (*gPageProfiles)[browser->GetIdentifier()] = key;
    StateFor(key).open += 1;
}

void ProfilePageClosed(CefRefPtr<CefBrowser> browser) {
    if (gPageProfiles == nullptr) return;
    auto found = gPageProfiles->find(browser->GetIdentifier());
    if (found == gPageProfiles->end()) return;
    std::string key = found->second;
    gPageProfiles->erase(found);
    ProfileState &state = StateFor(key);
    if (state.open > 0) state.open -= 1;
    DropIfRetiredAndIdle(key);
}

// Chromium's "done" callbacks as blocks. They arrive on the main thread.

class BlockCompletion : public CefCompletionCallback {
   public:
    explicit BlockCompletion(void (^block)(void)) : block_([block copy]) {}
    void OnComplete() override { block_(); }

   private:
    void (^block_)(void);
    IMPLEMENT_REFCOUNTING(BlockCompletion);
};

class BlockSetCookie : public CefSetCookieCallback {
   public:
    explicit BlockSetCookie(void (^block)(bool)) : block_([block copy]) {}
    void OnComplete(bool success) override { block_(success); }

   private:
    void (^block_)(bool);
    IMPLEMENT_REFCOUNTING(BlockSetCookie);
};

/// For a name lookup nobody waits for: Chromium wants someone to tell, Base only wants it done.
class IgnoredResolve : public CefResolveCallback {
   public:
    void OnResolveCompleted(cef_errorcode_t result, const std::vector<CefString> &resolved_ips) override {}

   private:
    IMPLEMENT_REFCOUNTING(IgnoredResolve);
};

/// Settings every profile kept on disk gets as soon as Chromium has opened it.
class ProfileHandler : public CefRequestContextHandler {
   public:
    void OnRequestContextInitialized(CefRefPtr<CefRequestContext> request_context) override {
        // Base keeps the history. Left alone, Chromium would keep a second one of its own in the
        // profile folder, where "Clear History" doesn't reach.
        CefRefPtr<CefValue> yes = CefValue::Create();
        yes->SetBool(true);
        CefString error;
        if (!request_context->SetPreference("history.saving_disabled", yes, error)) {
            NSLog(@"Base: couldn't turn off Chromium's own history: %@", ToNSString(error));
        }
        // Security: certificate errors without a way through, no permission answers left over.
        ApplyProfileSafety(request_context);
    }

   private:
    IMPLEMENT_REFCOUNTING(ProfileHandler);
};

CefRefPtr<CefRequestContextHandler> NewProfileHandler() {
    return new ProfileHandler();
}

// Profile folders. Chromium keeps a profile's files open for as long as it likes after its last
// page has closed, so a folder it has used goes on a list and is removed once nothing can have it
// open: when quitting, after Chromium has stopped, or at the next start of Chromium. Only the copy
// of Base whose Chromium owns the root folder deletes anything (Chromium refuses to start on a root
// folder another copy is using), and never a folder a profile still uses.

/// "Profile-" and a UUID: the only folders this code ever deletes.
BOOL IsProfileFolderName(NSString *name) {
    if (![name hasPrefix:@"Profile-"]) return NO;
    return [[NSUUID alloc] initWithUUIDString:[name substringFromIndex:8]] != nil;
}

bool IsRunningRoot(NSString *root) {
    return gRootPath != nil && [root.stringByStandardizingPath isEqualToString:gRootPath];
}

/// The folder holding all profiles, for a profile path Base made; nil for anything else. Spelled
/// as given: Chromium compares paths as written ("/tmp" isn't "/private/tmp" to it).
NSString *RootOfProfile(NSString *profilePath) {
    if (profilePath == nil || !IsProfileFolderName(profilePath.lastPathComponent)) return nil;
    NSString *root = profilePath.stringByDeletingLastPathComponent;
    if (gRootPath != nil && !IsRunningRoot(root)) return nil;
    return root;
}

NSArray<NSString *> *LinesOfFile(NSString *root, NSString *name) {
    NSString *file = [root stringByAppendingPathComponent:name];
    NSString *text = [NSString stringWithContentsOfFile:file encoding:NSUTF8StringEncoding error:nil] ?: @"";
    return [text componentsSeparatedByString:@"\n"];
}

/// False when the file couldn't be written. An empty list removes it.
BOOL SaveLines(NSString *root, NSString *name, NSArray<NSString *> *lines) {
    NSString *file = [root stringByAppendingPathComponent:name];
    if (lines.count == 0) {
        [NSFileManager.defaultManager removeItemAtPath:file error:nil];
        return ![NSFileManager.defaultManager fileExistsAtPath:file];
    }
    return [[lines componentsJoinedByString:@"\n"] writeToFile:file atomically:YES encoding:NSUTF8StringEncoding error:nil];
}

NSMutableDictionary<NSString *, NSString *> *LoadFolders(NSString *root) {
    NSMutableDictionary<NSString *, NSString *> *folders = [NSMutableDictionary dictionary];
    for (NSString *line in LinesOfFile(root, kFoldersFile)) {
        NSArray<NSString *> *parts = [line componentsSeparatedByString:@" "];
        if (parts.count == 2 && IsProfileFolderName(parts[0]) && IsProfileFolderName(parts[1])) folders[parts[0]] = parts[1];
    }
    return folders;
}

NSDictionary<NSString *, NSString *> *FoldersIn(NSString *root) {
    if (gFolders != nil && IsRunningRoot(root)) return gFolders;
    return LoadFolders(root);
}

BOOL SaveFolders(NSString *root, NSDictionary<NSString *, NSString *> *folders) {
    if (IsRunningRoot(root)) gFolders = [folders mutableCopy];
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *name in [folders.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        [lines addObject:[NSString stringWithFormat:@"%@ %@", name, folders[name]]];
    }
    return SaveLines(root, kFoldersFile, lines);
}

/// The folder a profile's data is in: its own, or the one it was given when it was last cleared.
NSString *ProfileFolderFor(NSString *profilePath) {
    NSString *root = RootOfProfile(profilePath);
    NSString *folder = root == nil ? nil : FoldersIn(root)[profilePath.lastPathComponent];
    return folder == nil ? profilePath : [root stringByAppendingPathComponent:folder];
}

NSMutableArray<NSString *> *PendingRemovals(NSString *root) {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *line in LinesOfFile(root, kRemovalsFile)) {
        if (IsProfileFolderName(line) && ![names containsObject:line]) [names addObject:line];
    }
    return names;
}

BOOL ScheduleRemoval(NSString *root, NSArray<NSString *> *names) {
    NSMutableArray<NSString *> *pending = PendingRemovals(root);
    for (NSString *name in names) {
        if (![pending containsObject:name]) [pending addObject:name];
    }
    return SaveLines(root, kRemovalsFile, pending);
}

/// True when the folder is gone (or was never there).
BOOL RemoveProfileFolder(NSString *root, NSString *name) {
    if (!IsProfileFolderName(name)) return NO;
    NSString *folder = [root stringByAppendingPathComponent:name];
    if (![NSFileManager.defaultManager fileExistsAtPath:folder]) return YES;
    NSError *error = nil;
    if ([NSFileManager.defaultManager removeItemAtPath:folder error:&error]) return YES;
    NSLog(@"Base: couldn't remove an old profile folder: %@", error.localizedDescription);
    return NO;
}

/// Works through the removal list. Only where no Chromium can have the folders open: this copy's
/// Chromium has started (so no other copy has the root folder) and opened no profile yet, or it
/// has stopped.
void RemovePendingProfiles(NSString *root) {
    if (root == nil) return;
    NSArray<NSString *> *inUse = FoldersIn(root).allValues;
    NSMutableArray<NSString *> *left = [NSMutableArray array];
    for (NSString *name in PendingRemovals(root)) {
        // A folder a profile uses is never deleted; it can't have got onto the list honestly.
        if ([inUse containsObject:name]) continue;
        if (!RemoveProfileFolder(root, name)) [left addObject:name];
    }
    SaveLines(root, kRemovalsFile, left);
}

/// Gives a profile a new, empty folder; the old one goes on the removal list. False when that
/// couldn't all be noted down (the old folder may then stay on disk, unused).
BOOL MoveToNewFolder(NSString *root, NSString *name) {
    NSMutableDictionary<NSString *, NSString *> *folders = [FoldersIn(root) mutableCopy];
    NSString *old = folders[name] ?: name;
    // On the list first: whatever fails after this, the old data still goes at the next start.
    BOOL noted = ScheduleRemoval(root, @[old]);
    folders[name] = [@"Profile-" stringByAppendingString:NSUUID.UUID.UUIDString];
    return SaveFolders(root, folders) && noted;
}

/// The profile is gone: its folders go on the removal list and out of the notes. Returns them.
NSArray<NSString *> *ForgetProfileFolders(NSString *root, NSString *name) {
    NSMutableDictionary<NSString *, NSString *> *folders = [FoldersIn(root) mutableCopy];
    NSMutableArray<NSString *> *names = [NSMutableArray arrayWithObject:name];
    if (folders[name] != nil) [names addObject:folders[name]];
    ScheduleRemoval(root, names);
    [folders removeObjectForKey:name];
    SaveFolders(root, folders);
    return names;
}

}  // namespace

// MARK: - Developer tools

namespace {

// Every developer tools page that is open, by Chromium's number for it, so quitting can close
// them even when the page they belong to is already gone.
std::map<int, CefRefPtr<CefBrowser>> *gToolBrowsers = nullptr;

void CloseAllDevTools() {
    if (gToolBrowsers == nullptr) return;
    // A copy: closing takes entries out of the map.
    std::map<int, CefRefPtr<CefBrowser>> open = *gToolBrowsers;
    for (const auto &entry : open) entry.second->GetHost()->CloseBrowser(true);
}

// The tools' window is Chromium's, and it keeps some keys (⌘Q) for itself before the tools or Base
// see them. Base's tab and window commands come first there too: keys are looked at as the app
// hands them out, before that window gets them.
id gDevToolsKeyMonitor = nil;

/// Runs a menu command for a key soon, from the run loop rather than the main queue: ⌘Q waits
/// in a loop of its own for pages to close, and that wait needs the main queue free.
void PerformKeyCommandSoon(void (^work)(void)) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, work);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

void WatchDevToolsKeys() {
    if (gDevToolsKeyMonitor != nil) return;
    NSEvent * (^handler)(NSEvent *) = ^NSEvent *(NSEvent *event) {
        NSWindow *window = event.window;
        if (window == nil) return event;
        for (ChromiumPage *page in gPages.allObjects) {
            if (page.devToolsWindow == window) return [page devToolsKeyDown:event];
        }
        return event;
    };
    gDevToolsKeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown handler:handler];
}

/// What Chromium calls back for a page's developer tools. The tools are a page too (Chromium's own
/// interface, in a view Base provides), so they count as an open page until they have closed.
class DevToolsClient : public CefClient,
                       public CefCommandHandler,
                       public CefContextMenuHandler,
                       public CefKeyboardHandler,
                       public CefLifeSpanHandler,
                       public CefLoadHandler,
                       public CefRequestHandler {
   public:
    explicit DevToolsClient(ChromiumPage *page) : page_(page) {}

    void Detach() { page_ = nil; }

    CefRefPtr<CefCommandHandler> GetCommandHandler() override { return this; }
    CefRefPtr<CefContextMenuHandler> GetContextMenuHandler() override { return this; }
    CefRefPtr<CefKeyboardHandler> GetKeyboardHandler() override { return this; }
    CefRefPtr<CefLifeSpanHandler> GetLifeSpanHandler() override { return this; }
    CefRefPtr<CefLoadHandler> GetLoadHandler() override { return this; }
    CefRefPtr<CefRequestHandler> GetRequestHandler() override { return this; }

    // Commands: the tools' window is a Chrome window to Chromium, and its commands (a new window,
    // closing the window…) would act on it as one. None are run; a key that asked for one goes to
    // Base's menus instead, as one the tools had no use for does.

    bool OnChromeCommand(CefRefPtr<CefBrowser> browser, int command_id, cef_window_open_disposition_t disposition) override {
        NSEvent *key = NSApp.currentEvent;
        if (key.type == NSEventTypeKeyDown) {
            PerformKeyCommandSoon(^{
                [NSApp.mainMenu performKeyEquivalent:key];
            });
        }
        return true;
    }

    // Context menu: the tools draw their own. Chromium's is kept only where it edits text; its
    // Back / Forward / View Source would act on the tools themselves.

    void OnBeforeContextMenu(CefRefPtr<CefBrowser> browser,
                             CefRefPtr<CefFrame> frame,
                             CefRefPtr<CefContextMenuParams> params,
                             CefRefPtr<CefMenuModel> model) override {
        if (!params->IsEditable() && params->GetSelectionText().empty()) model->Clear();
    }

    // Keyboard: as for a page, a key the tools didn't use goes to Base's menus (⌘W, ⌘T, ⌘Q, ⌥⌘I…),
    // and only after Chromium is out of its own work loop (see PageClient::OnKeyEvent).

    bool OnKeyEvent(CefRefPtr<CefBrowser> browser, const CefKeyEvent &event, CefEventHandle os_event) override {
        NSEvent *key = CAST_CEF_EVENT_HANDLE_TO_NSEVENT(os_event);
        if (key == nil || key.type != NSEventTypeKeyDown) return false;
        // One press can come by twice, as the key and as the character it types: act on the key only.
        if (event.type != KEYEVENT_RAWKEYDOWN) return true;
        PerformKeyCommandSoon(^{
            [NSApp.mainMenu performKeyEquivalent:key];
        });
        return true;
    }

    // Life span

    bool OnBeforePopup(CefRefPtr<CefBrowser> browser,
                       CefRefPtr<CefFrame> frame,
                       int popup_id,
                       const CefString &target_url,
                       const CefString &target_frame_name,
                       WindowOpenDisposition target_disposition,
                       bool user_gesture,
                       const CefPopupFeatures &popupFeatures,
                       CefWindowInfo &windowInfo,
                       CefRefPtr<CefClient> &client,
                       CefBrowserSettings &settings,
                       CefRefPtr<CefDictionaryValue> &extra_info,
                       bool *no_javascript_access) override {
        // The tools never get windows of their own; a link in them ("Learn more") opens as a tab.
        OpenInTab(target_url, user_gesture);
        return true;
    }

    /// Chromium has been asked for the tools: until they arrive (or won't), quitting waits for them.
    void Coming() {
        if (on_the_way_) return;
        on_the_way_ = true;
        gPagesOnTheWay += 1;
    }

    /// The tools arrived (counted as open from now on) or will never come.
    void Arrived() {
        if (!on_the_way_) return;
        on_the_way_ = false;
        gPagesOnTheWay -= 1;
        FireWhenAllClosedIfDone();
    }

    void OnAfterCreated(CefRefPtr<CefBrowser> browser) override {
        gOpenPages += 1;
        Arrived();
        if (gToolBrowsers == nullptr) gToolBrowsers = new std::map<int, CefRefPtr<CefBrowser>>();
        (*gToolBrowsers)[browser->GetIdentifier()] = browser;
        if (page_ == nil || gQuitting) {
            // The page went away (or Base is quitting) while its tools were being made.
            browser->GetHost()->CloseBrowser(true);
            return;
        }
        [page_ devToolsCreated:browser];
    }

    bool DoClose(CefRefPtr<CefBrowser> browser) override {
        // The tools' window is Chromium's own: it closes it, and that completes the close.
        return false;
    }

    void OnBeforeClose(CefRefPtr<CefBrowser> browser) override {
        gOpenPages -= 1;
        if (gToolBrowsers != nullptr) gToolBrowsers->erase(browser->GetIdentifier());
        [page_ devToolsClosed];
        FireWhenAllClosedIfDone();
    }

    // Load

    void OnLoadEnd(CefRefPtr<CefBrowser> browser, CefRefPtr<CefFrame> frame, int httpStatusCode) override {
        if (frame->IsMain()) [page_ devToolsLoaded];
    }

    // Request: the tools stay the tools. Anywhere else they are sent opens as a tab instead.

    bool OnBeforeBrowse(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefRequest> request,
                        bool user_gesture,
                        bool is_redirect) override {
        if (!frame->IsMain()) return false;
        std::string url = request->GetURL().ToString();
        if (url.rfind("devtools://", 0) == 0 || url.rfind("chrome-devtools://", 0) == 0) return false;
        OpenInTab(request->GetURL(), user_gesture);
        return true;
    }

    bool OnOpenURLFromTab(CefRefPtr<CefBrowser> browser,
                          CefRefPtr<CefFrame> frame,
                          const CefString &target_url,
                          WindowOpenDisposition target_disposition,
                          bool user_gesture) override {
        OpenInTab(target_url, user_gesture);
        return true;
    }

   private:
    /// Opens a web address the user clicked in the tools as a tab next to the inspected page.
    void OpenInTab(const CefString &url, bool user_gesture) {
        if (!user_gesture || page_ == nil) return;
        NSString *address = ToNSString(url);
        NSString *lowercased = address.lowercaseString;
        if (![lowercased hasPrefix:@"https://"] && ![lowercased hasPrefix:@"http://"]) return;
        ChromiumPage *target = [page_.delegate chromiumPage:page_ pageForNewTabWithAddress:address inBackground:NO];
        [target loadAddress:address];
    }

    __weak ChromiumPage *page_;
    // Counted in `gPagesOnTheWay` (see `Coming`).
    bool on_the_way_ = false;
    IMPLEMENT_REFCOUNTING(DevToolsClient);
};

/// Chromium has no call for "open the tools on this panel", but the tools take the commands Chrome
/// itself sends them (`DevToolsAPI`). Those only work once the tools' interface is up, so the
/// script waits for that, and gives up quietly after ten seconds.
NSString *DevToolsScript(NSString *command) {
    return [NSString stringWithFormat:
                         @"(function () { var tries = 0; (function go() {"
                          "if (window.DevToolsAPI && document.querySelector('.root-view')) { try { %@; } catch (e) {} return; }"
                          "if (++tries < 200) setTimeout(go, 50); })(); })();",
                         command];
}

}  // namespace

// MARK: - Page actions (save, find, context menu)

/// One answer for a `fetch…` call: delivered once, on the main thread, after Chromium's own call has
/// returned. Nil is delivered if nothing came in time, so the caller is never left waiting.
@interface ChromiumAnswer : NSObject
- (instancetype)initWithHandler:(void (^)(id _Nullable value))handler;
- (void)deliver:(nullable id)value;
@end

@implementation ChromiumAnswer {
    void (^_handler)(id);
}

- (instancetype)initWithHandler:(void (^)(id))handler {
    if ((self = [super init])) {
        _handler = [handler copy];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            [self deliver:nil];
        });
    }
    return self;
}

- (void)deliver:(id)value {
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^handler)(id) = self->_handler;
        self->_handler = nil;
        if (handler) handler(value);
    });
}

@end

namespace {

/// Receives a frame's HTML.
class SourceVisitor : public CefStringVisitor {
   public:
    explicit SourceVisitor(ChromiumAnswer *answer) : answer_(answer) {}

    void Visit(const CefString &string) override { [answer_ deliver:ToNSString(string)]; }

   private:
    ChromiumAnswer *answer_;
    IMPLEMENT_REFCOUNTING(SourceVisitor);
};

/// Receives an image the page was asked to fetch, and passes it on as PNG data.
class ImageReceiver : public CefDownloadImageCallback {
   public:
    explicit ImageReceiver(ChromiumAnswer *answer) : answer_(answer) {}

    void OnDownloadImageFinished(const CefString &image_url, int http_status_code, CefRefPtr<CefImage> image) override {
        NSData *png = nil;
        if (image && !image->IsEmpty()) {
            int width = 0;
            int height = 0;
            CefRefPtr<CefBinaryValue> data = image->GetAsPNG(1.0f, true, width, height);
            if (data && data->GetSize() > 0) png = [NSData dataWithBytes:data->GetRawData() length:data->GetSize()];
        }
        [answer_ deliver:png];
    }

   private:
    ChromiumAnswer *answer_;
    IMPLEMENT_REFCOUNTING(ImageReceiver);
};

/// One question asked of a page over the DevTools protocol. No tools window is involved, and one
/// that is open carries on by itself. The answer is the method's "result" dictionary.
class DevToolsCall : public CefDevToolsMessageObserver {
   public:
    static void Run(CefRefPtr<CefBrowser> browser, const char *method, CefRefPtr<CefDictionaryValue> params, ChromiumAnswer *answer) {
        CefRefPtr<DevToolsCall> call = new DevToolsCall(answer);
        call->registration_ = browser->GetHost()->AddDevToolsMessageObserver(call);
        call->id_ = browser->GetHost()->ExecuteDevToolsMethod(0, method, params);
        if (call->id_ == 0) call->Finish(nil);
    }

    void OnDevToolsMethodResult(CefRefPtr<CefBrowser> browser,
                                int message_id,
                                bool success,
                                const void *result,
                                size_t result_size) override {
        if (message_id != id_) return;
        id value = nil;
        if (success && result != nullptr && result_size > 0) {
            NSData *json = [NSData dataWithBytes:result length:result_size];
            value = [NSJSONSerialization JSONObjectWithData:json options:0 error:nil];
        }
        Finish([value isKindOfClass:NSDictionary.class] ? value : nil);
    }

    void OnDevToolsAgentDetached(CefRefPtr<CefBrowser> browser) override { Finish(nil); }

   private:
    explicit DevToolsCall(ChromiumAnswer *answer) : answer_(answer) {}

    void Finish(NSDictionary *result) {
        [answer_ deliver:result];
        // The registration is what keeps this object alive and listening. It is let go of after
        // this call returns: Chromium is still in the middle of calling this object.
        CefRefPtr<CefRegistration> registration = registration_;
        registration_ = nullptr;
        dispatch_async(dispatch_get_main_queue(), ^{
            (void)registration;
        });
    }

    ChromiumAnswer *answer_;
    CefRefPtr<CefRegistration> registration_;
    int id_ = 0;
    IMPLEMENT_REFCOUNTING(DevToolsCall);
};

}  // namespace

@implementation ChromiumCookie
@end

@implementation ChromiumContextInfo
@end

@implementation ChromiumSignInRequest
@end

@implementation ChromiumHistoryEntry
@end

@implementation ChromiumHistory
@end

@implementation ChromiumRestTimer {
    void (^_rest)(void);
    NSTimeInterval _afterLoading;
    BOOL _hasLoaded;
}

// A second draws what a page loaded, and five are for a page that goes on loading. No longer than
// that: until it rests the page counts as on screen, and a site uses the time to fetch what it
// only fetches for a reader (pictures further down, advertisements in frames of their own, video
// previews). With two seconds after loading and thirty at most, five background tabs on news and
// video sites held 350 MB more than they do now.
+ (NSTimeInterval)timeToDraw {
    return 1;
}

+ (NSTimeInterval)longestWait {
    return 5;
}

- (instancetype)initAfterLoading:(NSTimeInterval)afterLoading atLatest:(NSTimeInterval)atLatest rest:(void (^)(void))rest {
    if ((self = [super init])) {
        _rest = [rest copy];
        _afterLoading = afterLoading;
        [self restAfter:atLatest];
    }
    return self;
}

- (void)restAfter:(NSTimeInterval)delay {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        void (^rest)(void) = self->_rest;
        self->_rest = nil;
        if (rest != nil) rest();
    });
}

- (void)loadingFinished {
    if (_hasLoaded || _rest == nil) return;
    _hasLoaded = YES;
    [self restAfter:_afterLoading];
}

- (void)cancel {
    _rest = nil;
}

@end

@implementation ChromiumPage {
    ChromiumHostView *_view;
    NSString *_profilePath;
    CefRefPtr<PageClient> _client;
    CefRefPtr<CefBrowser> _browser;
    BOOL _closed;
    // Chromium creates the page in the background (the profile may still be opening).
    BOOL _creating;
    // Chromium is making the page for a pop-up and hands it over through `browserCreated:`.
    BOOL _adopting;
    // An address asked for while the page was being created.
    NSString *_addressWhenCreated;
    // The page had the keyboard when it was started over; its replacement takes it back.
    BOOL _focusWhenCreated;
    // Base itself is handing the page the keyboard right now (see `mayTakeFocus`).
    BOOL _givingFocus;
    // Recording from the camera / the microphone right now, as Chromium last reported it.
    BOOL _usesCamera;
    BOOL _usesMicrophone;
    // Unsent input: the document showing was reached with Back or Forward.
    BOOL _showsDocumentFromHistory;
    // Page actions: a search that should bring its match into view has been asked for.
    BOOL _findScrollPending;

    // Developer tools (see "Developer tools" further down).
    CefRefPtr<DevToolsClient> _devToolsClient;
    // The tools' own window, once it is set up for docking, and the view it is kept over.
    __weak NSWindow *_devToolsWindow;
    __weak NSView *_devToolsAnchor;
    NSUInteger _devToolsCorners;
    CGFloat _devToolsRadius;
    CefRefPtr<CefBrowser> _devToolsBrowser;
    // What the app was told: true from being asked for until closed.
    BOOL _hasDevTools;
    // Asked of Chromium, not there yet.
    BOOL _devToolsOpening;
    // Told to close, not gone yet.
    BOOL _devToolsClosing;
    // The tools' own interface has loaded and takes commands.
    BOOL _devToolsLoaded;
    // A command for the tools, kept until they can take it.
    NSString *_devToolsCommand;
    // The element to inspect when the tools are opened again right after closing.
    CefPoint _devToolsPoint;

    // Out of sight: waiting to tell Chromium that a page it has never shown is hidden.
    ChromiumRestTimer *_restTimer;

    // Fitting the content: the sizes allowed, and who hears about the size wanted.
    BOOL _fitsContent;
    CefSize _fitMinimum;
    CefSize _fitMaximum;
    void (^_contentSizeHandler)(NSSize size);
}

- (instancetype)initWithProfilePath:(NSString *)profilePath {
    if ((self = [super init])) {
        _profilePath = [profilePath copy];
        _view = [[ChromiumHostView alloc] initWithFrame:NSMakeRect(0, 0, 800, 600)];
        _view.autoresizesSubviews = YES;
        _view.page = self;
        _client = new PageClient(self);
        if (gPages == nil) gPages = [NSHashTable weakObjectsHashTable];
        [gPages addObject:self];
    }
    return self;
}

- (void)dealloc {
    if (_client) _client->Detach();
    if (_devToolsClient) _devToolsClient->Detach();
    [self hideDevToolsWindow];
    if (_devToolsBrowser) _devToolsBrowser->GetHost()->CloseBrowser(true);
    // A page nobody closed must not outlive its owner: Chromium can't shut down while it is open.
    if (_browser && _client) _client->Close(_browser, _view);
}

- (NSView *)view {
    return _view;
}

- (CefRefPtr<CefClient>)client {
    return _client;
}

- (BOOL)isLive {
    return _browser != nullptr;
}

- (NSString *)address {
    if (!_browser) return nil;
    return ToNSString(_browser->GetMainFrame()->GetURL());
}

- (void)browserCreated:(CefRefPtr<CefBrowser>)browser {
    _browser = browser;
    NSView *content = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(browser->GetHost()->GetWindowHandle());
    content.frame = _view.bounds;
    content.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _creating = NO;
    _adopting = NO;
    [self restOnceDrawnUnlessStartedHidden:[ChromiumPage unhideViewsInside:content]];
    if (_fitsContent && !_closed) browser->GetHost()->SetAutoResizeEnabled(true, _fitMinimum, _fitMaximum);
    if (_closed) {
        browser->GetHost()->CloseBrowser(true);
    } else if (_addressWhenCreated != nil) {
        browser->GetMainFrame()->LoadURL(ToCefString(_addressWhenCreated));
        _addressWhenCreated = nil;
    }
    if (_focusWhenCreated && !_closed) [self focus];
    _focusWhenCreated = NO;
    // The view kept the keyboard for a page that was asked to take it before it existed.
    if (!_closed && _view.window != nil && _view.window.firstResponder == _view) [self focus];
}

// MARK: Out of sight

/// A page that starts out of sight (a link opened in a background tab, a page made while the
/// window is minimised) counts as visible to Chromium, and runs at full speed, until it has been
/// on screen once. Left to load and draw first, it is then shown to Chromium that once, off screen,
/// after which Chromium takes it for the hidden page it is. Not told sooner: a page hidden before
/// it has drawn anything has nothing to show when its tab is selected, and stays blank until it
/// has (most of a second for a heavy page). Drawn first, it comes up at once like any other tab.
- (void)restOnceDrawnUnlessStartedHidden:(BOOL)startedHidden {
    [_restTimer cancel];
    _restTimer = nil;
    // A page Chromium makes itself for a background tab (see `unhideViewsInside:`) it also starts
    // hidden, and will take "visible" and "hidden" for from the first time its tab is selected.
    if (startedHidden || _closed || _view.isOnScreen) return;
    __weak ChromiumPage *weakSelf = self;
    _restTimer = [[ChromiumRestTimer alloc] initAfterLoading:ChromiumRestTimer.timeToDraw atLatest:ChromiumRestTimer.longestWait rest:^{
        [weakSelf restIfNeverShown];
    }];
}

- (void)restIfNeverShown {
    _restTimer = nil;
    // On screen now: Chromium has seen it.
    if (!_browser || _closed || _view.isOnScreen) return;
    [ChromiumPage showOffScreenOnce:CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle())];
}

- (void)viewCameOnScreen {
    [_restTimer cancel];
    _restTimer = nil;
}

- (void)loadingChanged:(BOOL)isLoading {
    if (!isLoading) [_restTimer loadingFinished];
}

// MARK: Showing the picture
//
// A page whose view comes into a window (its tab is selected) has no picture at first. Chromium
// takes it for visible and gives it a new compositor, whose drawing it hangs into the view as a
// layer showing what the GPU process made (a CALayerHost). Until that new layer is in, the view
// shows the one left from when the tab was last on screen, whose compositor is gone: black, for
// somewhere between a frame and a tenth of a second. Base keeps the tab that was showing in front
// meanwhile (see `ChromiumContainer`), and asks here when the new picture is in.

/// The GPU process's contexts shown in the layers under `layer`.
static void ChromiumCollectPictureContexts(CALayer *layer, NSMutableSet<NSNumber *> *contexts) {
    if (layer == nil || layer.hidden) return;
    static Class hostClass;
    if (hostClass == nil) hostClass = NSClassFromString(@"CALayerHost");
    if (hostClass != nil && [layer isKindOfClass:hostClass]) {
        id context = nil;
        @try {
            context = [layer valueForKey:@"contextId"];
        } @catch (NSException *exception) {
        }
        if ([context isKindOfClass:NSNumber.class]) [contexts addObject:context];
    }
    for (CALayer *sublayer in layer.sublayers) ChromiumCollectPictureContexts(sublayer, contexts);
}

- (NSSet<NSNumber *> *)pictureContexts {
    NSMutableSet<NSNumber *> *contexts = [NSMutableSet set];
    if (_browser) ChromiumCollectPictureContexts(CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_browser->GetHost()->GetWindowHandle()).layer, contexts);
    return contexts;
}

- (void)whenShowingPicture:(void (^)(void))done within:(NSTimeInterval)limit {
    // What is there now is left from before; the picture is in once something else is.
    [self waitForPicture:[done copy] besides:self.pictureContexts until:CACurrentMediaTime() + limit];
}

- (void)waitForPicture:(void (^)(void))done besides:(NSSet<NSNumber *> *)old until:(CFTimeInterval)deadline {
    NSMutableSet<NSNumber *> *fresh = [self.pictureContexts mutableCopy];
    [fresh minusSet:old];
    if (fresh.count > 0 || CACurrentMediaTime() >= deadline || _closed || !_browser) {
        done();
        return;
    }
    // About twice a frame: the picture is shown by the next time the screen is drawn.
    __weak ChromiumPage *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        ChromiumPage *page = weakSelf;
        if (page == nil) {
            done();
        } else {
            [page waitForPicture:done besides:old until:deadline];
        }
    });
}

+ (BOOL)unhideViewsInside:(NSView *)view {
    BOOL wasHidden = NO;
    for (NSView *inner in view.subviews) {
        if (!inner.hidden) continue;
        inner.hidden = NO;
        wasHidden = YES;
    }
    return wasHidden;
}

+ (void)showOffScreenOnce:(NSView *)view {
    NSView *home = view.superview;
    if (home == nil) return;
    // Chromium counts a view as visible in any window it hasn't found covered or minimised, and
    // it only looks at windows that are on screen. This one never is.
    static NSWindow *window;
    if (window == nil) {
        window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 800, 600)
                                             styleMask:NSWindowStyleMaskBorderless
                                               backing:NSBackingStoreBuffered
                                                 defer:YES];
        window.releasedWhenClosed = NO;
        window.excludedFromWindowsMenu = YES;
        window.restorable = NO;
    }
    NSRect frame = view.frame;
    NSArray<NSView *> *siblings = home.subviews;
    NSUInteger index = [siblings indexOfObjectIdenticalTo:view];
    NSView *above = index + 1 < siblings.count ? siblings[index + 1] : nil;
    // Taking a view out of its window takes the keyboard from it.
    NSWindow *homeWindow = home.window;
    NSResponder *holder = homeWindow.firstResponder;
    BOOL hadKeyboard = [holder isKindOfClass:NSView.class] && [(NSView *)holder isDescendantOf:view];
    [window.contentView addSubview:view];
    if (above != nil) {
        [home addSubview:view positioned:NSWindowBelow relativeTo:above];
    } else {
        [home addSubview:view];
    }
    view.frame = frame;
    if (hadKeyboard) [homeWindow makeFirstResponder:holder];
}

- (void)willBeAdopted {
    if (!_browser && !_creating) _adopting = YES;
}

- (void)adoptionFailed {
    if (!_adopting) return;
    _adopting = NO;
    if (_closed) return;
    NSString *address = _addressWhenCreated;
    _addressWhenCreated = nil;
    if (address != nil) {
        // Asked to load something while waiting: that can still be done, in a page of its own.
        [self loadAddress:address];
    } else {
        // Nothing will ever arrive in this page; its owner closes the tab made for it.
        [self.delegate chromiumPageDidRequestClose:self];
    }
}

- (void)browserClosed {
    _browser = nullptr;
    [_restTimer cancel];
    _restTimer = nil;
    // The tools have nothing left to inspect.
    [self closeDevTools];
    // Closed without being asked to: the page closed itself (window.close()).
    BOOL closedItself = !_closed;
    _closed = YES;
    if (closedItself) [self.delegate chromiumPageDidRequestClose:self];
}

- (void)loadAddress:(NSString *)address {
    if (_closed || !gRunning) return;
    if (_browser) {
        _browser->GetMainFrame()->LoadURL(ToCefString(address));
        return;
    }
    if (_creating || _adopting) {
        _addressWhenCreated = [address copy];
        return;
    }
    // Session: quitting is closing every page; a new one would hold that up.
    if (gQuitting) return;
    _creating = YES;
    CefWindowInfo windowInfo;
    NSRect bounds = _view.bounds;
    windowInfo.SetAsChild(CAST_NSVIEW_TO_CEF_WINDOW_HANDLE(_view),
                          CefRect(0, 0, (int)MAX(bounds.size.width, 1), (int)MAX(bounds.size.height, 1)));
    CefBrowserSettings settings;
    // The browser reports itself through OnAfterCreated once it exists.
    ProfilePageCreating(_client.get(), _profilePath);
    _client->BrowserComing(_view);
    if (!CefBrowserHost::CreateBrowser(windowInfo, _client, ToCefString(address), settings, nullptr, ContextFor(_profilePath))) {
        ProfilePageNotCreated(_client.get());
        _client->BrowserNotComing();
        // Session: a later load may try again.
        _creating = NO;
    }
}

- (void)goBack {
    if (_browser) _browser->GoBack();
}

- (void)goForward {
    if (_browser) _browser->GoForward();
}

- (void)reload {
    if (_browser) _browser->Reload();
}

- (void)reloadIgnoringCache {
    if (_browser) _browser->ReloadIgnoreCache();
}

- (void)stopLoading {
    if (_browser) _browser->StopLoad();
}

- (void)focus {
    if (_closed) return;
    if (!_browser) {
        // Not there yet: the view holds the keyboard and hands it over in `browserCreated:`.
        [_view.window makeFirstResponder:_view];
        return;
    }
    _givingFocus = YES;
    _browser->GetHost()->SetFocus(true);
    _givingFocus = NO;
}

// MARK: Input

/// Whether the page may have the keyboard now that it (or a navigation) asks for it.
- (BOOL)mayTakeFocus {
    if (_givingFocus) return YES;
    NSWindow *window = _view.window;
    NSResponder *holder = window.firstResponder;
    // Nobody has it, or the page isn't on screen and there is nothing to take.
    if (window == nil || holder == nil || holder == window) return YES;
    // Already this page's. Anything else belongs to whoever the user gave it to.
    return [holder isKindOfClass:NSView.class] && [(NSView *)holder isDescendantOf:_view];
}

- (BOOL)canNavigateForward:(BOOL)forward {
    id<ChromiumPageDelegate> delegate = self.delegate;
    if (_closed || delegate == nil) return NO;
    return [delegate chromiumPage:self canNavigateForward:forward];
}

- (void)navigateForward:(BOOL)forward {
    // Later: this is asked for from the middle of an event (a swipe ending).
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!self->_closed) [self.delegate chromiumPage:self navigateForward:forward];
    });
}

- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase isNext:(BOOL)isNext {
    _findScrollPending = isNext;
    if (_browser) _browser->GetHost()->Find(ToCefString(text), forward, matchCase, isNext);
}

- (void)stopFinding {
    _findScrollPending = NO;
    if (_browser) _browser->GetHost()->StopFinding(true);
}

// Chromium counts zoom in steps of 20 %: level = log(factor) / log(1.2).
- (double)zoomFactor {
    if (!_browser) return 1;
    return pow(1.2, _browser->GetHost()->GetZoomLevel());
}

- (void)setZoomFactor:(double)zoomFactor {
    if (_browser && zoomFactor > 0) _browser->GetHost()->SetZoomLevel(log(zoomFactor) / log(1.2));
}

- (void)printPage {
    if (_browser) _browser->GetHost()->Print();
}

- (void)viewSource {
    if (_browser) _browser->GetMainFrame()->ViewSource();
}

// MARK: Session (back/forward list, starting over)

- (BOOL)canGoBack {
    return _browser ? _browser->CanGoBack() : NO;
}

- (BOOL)canGoForward {
    return _browser ? _browser->CanGoForward() : NO;
}

- (ChromiumHistory *)history {
    ChromiumHistory *history = [[ChromiumHistory alloc] init];
    history.entries = @[];
    history.currentIndex = -1;
    if (!_browser) return history;
    CefRefPtr<HistoryVisitor> visitor = new HistoryVisitor();
    _browser->GetHost()->GetNavigationEntries(visitor, false);
    history.entries = visitor->entries_;
    history.currentIndex = visitor->current_;
    return history;
}

- (NSString *)title {
    if (!_browser) return nil;
    CefRefPtr<CefNavigationEntry> entry = _browser->GetHost()->GetVisibleNavigationEntry();
    return entry && entry->IsValid() ? ToNSString(entry->GetTitle()) : nil;
}

- (void)restartWithAddress:(NSString *)address {
    if (_closed || !gRunning) return;
    // The tools belong to the page being replaced.
    [self closeDevTools];
    CefRefPtr<CefBrowser> old = _browser;
    if (old) {
        NSView *content = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(old->GetHost()->GetWindowHandle());
        NSResponder *responder = content.window.firstResponder;
        _focusWhenCreated = [responder isKindOfClass:NSView.class] && [(NSView *)responder isDescendantOf:content];
    }
    // The old page keeps reporting until it is gone. A client of its own for the new one keeps
    // those reports (the old page closing, above all) from being taken for the new page's.
    CefRefPtr<PageClient> oldClient = _client;
    if (oldClient) oldClient->Detach();
    _client = new PageClient(self);
    _browser = nullptr;
    _creating = NO;
    _adopting = NO;
    _showsDocumentFromHistory = NO;
    _addressWhenCreated = nil;
    if (old && oldClient) oldClient->Close(old, _view);
    [self loadAddress:address];
}

// MARK: Developer tools

- (BOOL)hasDevTools {
    return _hasDevTools;
}

- (void)showDevTools {
    [self showDevToolsAt:CefPoint() running:nil];
}

- (void)showDevToolsPanel:(NSString *)panel {
    // Only names the tools know: the name becomes part of a script.
    if (![@[@"elements", @"console", @"sources", @"network"] containsObject:panel]) {
        [self showDevTools];
        return;
    }
    [self showDevToolsAt:CefPoint() running:[NSString stringWithFormat:@"DevToolsAPI.showPanel('%@')", panel]];
}

- (void)pickElementInDevTools {
    [self showDevToolsAt:CefPoint() running:@"DevToolsAPI.enterInspectElementMode()"];
}

- (void)inspectElementAt:(NSPoint)point {
    [self showDevToolsAt:CefPoint((int)point.x, (int)point.y) running:nil];
}

- (void)showDevToolsAt:(CefPoint)point running:(NSString *)command {
    if (!_browser || _closed) return;
    if (command != nil) _devToolsCommand = [command copy];
    BOOL wasOpen = _hasDevTools;
    _hasDevTools = YES;
    if (_devToolsClosing) {
        // The last tools are still on their way out, and Chromium would hand those back.
        // `devToolsClosed` opens new ones as soon as they are gone.
        _devToolsPoint = point;
    } else if (_devToolsBrowser) {
        // Already open: Chromium ignores the window and client, gives the tools the keyboard
        // and inspects the element at the point, if there is one.
        _browser->GetHost()->ShowDevTools(CefWindowInfo(), nullptr, CefBrowserSettings(), point);
        [self runDevToolsCommand];
    } else if (!_devToolsOpening) {
        [self openDevToolsAt:point];
    }
    if (!wasOpen && _hasDevTools && self.devToolsHandler != nil) self.devToolsHandler(YES);
}

- (void)openDevToolsAt:(CefPoint)point {
    _devToolsOpening = YES;
    _devToolsLoaded = NO;
    if (!_devToolsClient) _devToolsClient = new DevToolsClient(self);
    // A window of their own (see the header), made hidden: it is shown once it sits in place, and
    // without taking the app forward.
    CefWindowInfo windowInfo;
    windowInfo.hidden = true;
    CefBrowserSettings settings;
    CefRefPtr<DevToolsClient> client = _devToolsClient;
    client->Coming();
    _browser->GetHost()->ShowDevTools(windowInfo, client, settings, point);
    // Made by now (OnAfterCreated comes from inside that call). If not, Chromium declined, and
    // nothing else would report it.
    if (_devToolsBrowser || _browser->GetHost()->HasDevTools()) return;
    client->Arrived();
    _devToolsOpening = NO;
    _hasDevTools = NO;
    _devToolsCommand = nil;
    if (self.devToolsHandler != nil) self.devToolsHandler(NO);
}

/// Makes the tools' window borderless. A titled window, even with its title bar hidden, gets
/// macOS's own rounded corners on all four sides (larger than the page area's on macOS 26), which
/// can't be turned off; a borderless one has none, and `layOutDevTools` rounds just the corners the
/// tools share with the page area. Chromium's window decides for itself whether it can take the
/// keyboard, not from its style, so the tools still can. Returns NO, leaving it titled, if it then
/// couldn't.
static BOOL MakeDevToolsWindowBorderless(NSWindow *window) {
    NSWindowStyleMask titled = window.styleMask;
    window.styleMask = NSWindowStyleMaskBorderless;
    if (!window.canBecomeKeyWindow) {
        window.styleMask = titled;
        return NO;
    }
    // Clear behind the content, so its rounded corners show the page area's edge, not a square.
    window.opaque = NO;
    window.backgroundColor = NSColor.clearColor;
    return YES;
}

/// Takes the title bar, corners and shadow off the tools' window so it can sit inside Base's window.
/// Chromium only gives the window out once it has finished making it, so this waits for that.
- (void)setUpDevToolsWindow:(NSInteger)attempt {
    if (!_devToolsBrowser || _devToolsClosing || _devToolsWindow != nil) return;
    NSView *content = CAST_CEF_WINDOW_HANDLE_TO_NSVIEW(_devToolsBrowser->GetHost()->GetWindowHandle());
    NSWindow *window = content.window;
    if (window == nil) {
        // Quickly for the first second, then less often for ten more: a first opening on a busy
        // Mac can take a while, and a window never set up would stay hidden.
        if (attempt < 150) {
            int64_t wait = (attempt < 50 ? 20 : 100) * (int64_t)NSEC_PER_MSEC;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, wait), dispatch_get_main_queue(), ^{
                [self setUpDevToolsWindow:attempt + 1];
            });
        }
        return;
    }
    if (!MakeDevToolsWindowBorderless(window)) {
        window.styleMask |= NSWindowStyleMaskFullSizeContentView;
        window.titlebarAppearsTransparent = YES;
        window.titleVisibility = NSWindowTitleHidden;
        for (NSWindowButton button : {NSWindowCloseButton, NSWindowMiniaturizeButton, NSWindowZoomButton}) {
            [window standardWindowButton:button].hidden = YES;
        }
    }
    window.hasShadow = NO;
    window.movable = NO;
    window.excludedFromWindowsMenu = YES;
    window.collectionBehavior |= NSWindowCollectionBehaviorFullScreenAuxiliary | NSWindowCollectionBehaviorIgnoresCycle;
    _devToolsWindow = window;
    WatchDevToolsKeys();
    [self layOutDevTools];
    // Asked for by the user: the tools take the keyboard as they appear.
    if (window.isVisible) [self focusDevTools];
}

- (void)placeDevToolsOver:(NSView *)view rounding:(NSUInteger)corners radius:(CGFloat)radius {
    _devToolsAnchor = view;
    _devToolsCorners = corners;
    _devToolsRadius = radius;
    [self layOutDevTools];
}

- (void)unplaceDevToolsFrom:(NSView *)view {
    if (_devToolsAnchor != view) return;
    _devToolsAnchor = nil;
    [self layOutDevTools];
}

/// Puts the tools' window over its view, or out of sight when the view isn't showing.
- (void)layOutDevTools {
    NSWindow *window = _devToolsWindow;
    if (window == nil) return;
    NSView *anchor = _devToolsAnchor;
    NSWindow *parent = anchor.window;
    if (parent == nil || anchor.isHiddenOrHasHiddenAncestor || NSIsEmptyRect(anchor.bounds) || !_hasDevTools || _devToolsClosing) {
        [self hideDevToolsWindow];
        return;
    }
    NSRect frame = [parent convertRectToScreen:[anchor convertRect:anchor.bounds toView:nil]];
    // Chromium draws the tools on its own once their size changes; asking for a redraw here as
    // well, many times a second while the divider is dragged, only made the drag lag.
    if (!NSEqualRects(window.frame, frame)) [window setFrame:frame display:NO];
    NSView *content = window.contentView;
    content.wantsLayer = YES;
    CACornerMask corners = (CACornerMask)_devToolsCorners;
    CALayer *layer = content.layer;
    if (layer.contentsAreFlipped) {
        // Corners are given with y growing upwards; this layer counts downwards.
        CACornerMask top = corners & (kCALayerMinXMaxYCorner | kCALayerMaxXMaxYCorner);
        CACornerMask bottom = corners & (kCALayerMinXMinYCorner | kCALayerMaxXMinYCorner);
        corners = (CACornerMask)((top >> 2) | (bottom << 2));
    }
    if (layer.cornerRadius != _devToolsRadius) layer.cornerRadius = _devToolsRadius;
    if (layer.maskedCorners != corners) layer.maskedCorners = corners;
    if (layer.masksToBounds != (_devToolsRadius > 0)) layer.masksToBounds = _devToolsRadius > 0;
    if (window.parentWindow != parent) {
        [window.parentWindow removeChildWindow:window];
        // A child window moves, hides and stays in front with the browser window.
        [parent addChildWindow:window ordered:NSWindowAbove];
    }
    if (!window.isVisible) [window orderWindow:NSWindowAbove relativeTo:parent.windowNumber];
}

- (void)hideDevToolsWindow {
    NSWindow *window = _devToolsWindow;
    if (window == nil) return;
    // The keyboard goes back to the browser window rather than to whatever window is next.
    BOOL wasKey = window.isKeyWindow;
    NSWindow *parent = window.parentWindow;
    [parent removeChildWindow:window];
    [window orderOut:nil];
    if (wasKey && parent.isVisible) [parent makeKeyWindow];
}

- (void)runDevToolsCommand {
    if (!_devToolsLoaded || !_devToolsBrowser || _devToolsCommand == nil) return;
    CefRefPtr<CefFrame> frame = _devToolsBrowser->GetMainFrame();
    frame->ExecuteJavaScript(ToCefString(DevToolsScript(_devToolsCommand)), frame->GetURL(), 0);
    _devToolsCommand = nil;
}

- (void)devToolsCreated:(CefRefPtr<CefBrowser>)browser {
    _devToolsBrowser = browser;
    _devToolsOpening = NO;
    if (!_hasDevTools || _closed) {
        // Closed again before they arrived.
        _devToolsClosing = YES;
        browser->GetHost()->CloseBrowser(true);
        return;
    }
    // Called while Chromium is still making the window: it is set up once that is done.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self setUpDevToolsWindow:0];
    });
}

- (void)devToolsLoaded {
    _devToolsLoaded = YES;
    [self runDevToolsCommand];
}

- (void)devToolsClosed {
    BOOL closedByBase = _devToolsClosing;
    [self hideDevToolsWindow];
    _devToolsWindow = nil;
    _devToolsBrowser = nullptr;
    _devToolsClosing = NO;
    _devToolsLoaded = NO;
    if (!_hasDevTools) return;
    if (closedByBase && _browser && !_closed) {
        // Asked for again while the last ones were closing. Opened after this call returns:
        // Chromium is still in the middle of taking the old ones apart.
        CefPoint point = _devToolsPoint;
        dispatch_async(dispatch_get_main_queue(), ^{
            [self reopenDevToolsAt:point];
        });
        return;
    }
    // They closed by themselves (or their page is gone).
    _hasDevTools = NO;
    _devToolsCommand = nil;
    if (self.devToolsHandler != nil) self.devToolsHandler(NO);
}

- (void)reopenDevToolsAt:(CefPoint)point {
    if (!_hasDevTools || _devToolsBrowser || _devToolsOpening || _devToolsClosing) return;
    if (_browser && !_closed) {
        [self openDevToolsAt:point];
        return;
    }
    _hasDevTools = NO;
    _devToolsCommand = nil;
    if (self.devToolsHandler != nil) self.devToolsHandler(NO);
}

- (void)closeDevTools {
    if (!_hasDevTools) return;
    _hasDevTools = NO;
    _devToolsOpening = NO;
    _devToolsCommand = nil;
    // Gone from sight at once; Chromium takes a moment to close them.
    [self hideDevToolsWindow];
    if (_devToolsBrowser) {
        if (!_devToolsClosing) {
            _devToolsClosing = YES;
            _devToolsBrowser->GetHost()->CloseBrowser(true);
        }
    } else if (_browser) {
        // Still being made: Chromium drops them, and `devToolsCreated:` closes any that arrive.
        _browser->GetHost()->CloseDevTools();
    }
    if (self.devToolsHandler != nil) self.devToolsHandler(NO);
}

- (void)focusDevTools {
    NSWindow *window = _devToolsWindow;
    if (!_devToolsBrowser || _devToolsClosing || !window.isVisible) return;
    // Within Base only: an app in the background stays there.
    if (NSApp.isActive) [window makeKeyWindow];
    _devToolsBrowser->GetHost()->SetFocus(true);
}

- (NSWindow *)devToolsWindow {
    return _devToolsWindow;
}

- (NSEvent *)devToolsKeyDown:(NSEvent *)event {
    // Tab and window commands (⌘W, ⌘T, ⌘Q…) act as they do from the page; the tools get the rest.
    void (^work)(void) = [self.delegate chromiumPage:self handleKey:event beforePage:YES];
    if (work == nil) return event;
    PerformKeyCommandSoon(work);
    return nil;
}

// MARK: Unsent input

- (BOOL)showsDocumentFromHistory {
    return _browser && _showsDocumentFromHistory;
}

- (void)documentStartedFromHistory:(BOOL)fromHistory {
    _showsDocumentFromHistory = fromHistory;
}

- (BOOL)showsFormResult {
    if (!_browser) return NO;
    CefRefPtr<CefNavigationEntry> entry = _browser->GetHost()->GetVisibleNavigationEntry();
    return entry && entry->HasPostData();
}

- (void)receivedInput {
    id<ChromiumPageDelegate> delegate = self.delegate;
    if ([delegate respondsToSelector:@selector(chromiumPageDidReceiveInput:)]) [delegate chromiumPageDidReceiveInput:self];
}

- (void)performEdit:(NSString *)command {
    if (!_browser) return;
    // Copying and selecting leave the page as it was; every other command can change its text.
    if (![command isEqualToString:@"copy"] && ![command isEqualToString:@"selectAll"]) [self receivedInput];
    CefRefPtr<CefFrame> frame = _browser->GetFocusedFrame();
    if (!frame) frame = _browser->GetMainFrame();
    if ([command isEqualToString:@"undo"]) frame->Undo();
    else if ([command isEqualToString:@"redo"]) frame->Redo();
    else if ([command isEqualToString:@"cut"]) frame->Cut();
    else if ([command isEqualToString:@"copy"]) frame->Copy();
    else if ([command isEqualToString:@"paste"]) frame->Paste();
    else if ([command isEqualToString:@"pasteAndMatchStyle"]) frame->PasteAndMatchStyle();
    else if ([command isEqualToString:@"delete"]) frame->Delete();
    else if ([command isEqualToString:@"selectAll"]) frame->SelectAll();
}

- (void)replaceMisspellingWith:(NSString *)word {
    if (_browser) [self receivedInput];
    if (_browser) _browser->GetHost()->ReplaceMisspelling(ToCefString(word));
}

- (void)learnSpelling:(NSString *)word {
    if (_browser) _browser->GetHost()->AddWordToDictionary(ToCefString(word));
}

- (void)downloadAddress:(NSString *)address {
    if (_browser) _browser->GetHost()->StartDownload(ToCefString(address));
}

- (void)exitFullscreen {
    if (_browser) _browser->GetHost()->ExitFullscreen(true);
}

- (void)runJavaScript:(NSString *)script {
    if (_browser) _browser->GetMainFrame()->ExecuteJavaScript(ToCefString(script), _browser->GetMainFrame()->GetURL(), 0);
}

- (BOOL)hasInsecureContent {
    if (!_browser) return NO;
    CefRefPtr<CefNavigationEntry> entry = _browser->GetHost()->GetVisibleNavigationEntry();
    if (!entry) return NO;
    // Security: only https pages have a lock to lose. For those, "secure" has to be earned: the
    // page really came over an encrypted connection, with a certificate that has nothing wrong
    // with it, and brought nothing in over plain http. Chromium's error page for an https address
    // fails the first test, so it can never sit under a lock.
    if (![ToNSString(entry->GetURL()).lowercaseString hasPrefix:@"https:"]) return NO;
    CefRefPtr<CefSSLStatus> status = entry->GetSSLStatus();
    if (!status || !status->IsSecureConnection()) return YES;
    if (CefIsCertStatusError(status->GetCertStatus())) return YES;
    return status->GetContentStatus() != SSL_CONTENT_NORMAL_CONTENT;
}

- (BOOL)isAudioMuted {
    return _browser ? _browser->GetHost()->IsAudioMuted() : NO;
}

- (void)setAudioMuted:(BOOL)muted {
    if (_browser) _browser->GetHost()->SetAudioMuted(muted);
}

- (void)mediaAccessChangedCamera:(BOOL)camera microphone:(BOOL)microphone {
    _usesCamera = camera;
    _usesMicrophone = microphone;
}

- (BOOL)isUsingCamera {
    return _browser && _usesCamera;
}

- (BOOL)isUsingMicrophone {
    return _browser && _usesMicrophone;
}

// MARK: Page actions (save, find, context menu)

- (void)fetchContentType:(void (^)(NSString *))completion {
    ChromiumAnswer *answer = [[ChromiumAnswer alloc] initWithHandler:^(NSDictionary *reply) {
        // {"result": {"type": "string", "value": "text/html"}}
        NSDictionary *result = reply[@"result"];
        NSString *value = [result isKindOfClass:NSDictionary.class] ? result[@"value"] : nil;
        completion([value isKindOfClass:NSString.class] ? value : nil);
    }];
    if (!_browser) {
        [answer deliver:nil];
        return;
    }
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetString("expression", "document.contentType");
    params->SetBool("returnByValue", true);
    DevToolsCall::Run(_browser, "Runtime.evaluate", params, answer);
}

- (void)fetchSource:(void (^)(NSString *))completion {
    ChromiumAnswer *answer = [[ChromiumAnswer alloc] initWithHandler:completion];
    if (!_browser) {
        [answer deliver:nil];
        return;
    }
    _browser->GetMainFrame()->GetSource(new SourceVisitor(answer));
}

- (void)fetchSnapshot:(void (^)(NSData *))completion {
    ChromiumAnswer *answer = [[ChromiumAnswer alloc] initWithHandler:^(NSDictionary *reply) {
        NSString *text = reply[@"data"];
        completion([text isKindOfClass:NSString.class] && text.length > 0 ? [text dataUsingEncoding:NSUTF8StringEncoding] : nil);
    }];
    if (!_browser) {
        [answer deliver:nil];
        return;
    }
    CefRefPtr<CefDictionaryValue> params = CefDictionaryValue::Create();
    params->SetString("format", "mhtml");
    DevToolsCall::Run(_browser, "Page.captureSnapshot", params, answer);
}

- (void)fetchImageAt:(NSString *)address completion:(void (^)(NSData *))completion {
    ChromiumAnswer *answer = [[ChromiumAnswer alloc] initWithHandler:completion];
    if (!_browser) {
        [answer deliver:nil];
        return;
    }
    // Not a favicon (so the page's cookies go along), any size, and from the cache when it is there.
    _browser->GetHost()->DownloadImage(ToCefString(address), false, 0, false, new ImageReceiver(answer));
}

- (void)stopFindingKeepingSelection:(BOOL)keepSelection {
    _findScrollPending = NO;
    if (_browser) _browser->GetHost()->StopFinding(!keepSelection);
}

// CEF 158 selects the match but never scrolls to it: its `Find` passes `false` where Chromium's
// `FindTabHelper::StartFinding` now takes `scroll_to_match`. So Base scrolls, as Chrome does: the
// match is centred, only when it is out of view. `rect` is in the page view's points, from its top
// left, taken before any scrolling; the page scrolls in CSS pixels, which zoom enlarges.
// (Only the page itself is scrolled: a match inside a scrolling box or a frame may stay hidden.)
- (void)findSelectedMatchAt:(NSRect)rect {
    if (!_findScrollPending || !_browser) return;
    _findScrollPending = NO;
    NSSize size = _view.bounds.size;
    if (NSIsEmptyRect(rect) || size.width <= 0 || size.height <= 0) return;
    CGFloat dx = 0;
    CGFloat dy = 0;
    if (NSMinY(rect) < 0 || NSMaxY(rect) > size.height) dy = NSMidY(rect) - size.height / 2;
    if (NSMinX(rect) < 0 || NSMaxX(rect) > size.width) dx = NSMidX(rect) - size.width / 2;
    double zoom = self.zoomFactor;
    if ((dx == 0 && dy == 0) || zoom <= 0) return;
    [self runJavaScript:[NSString stringWithFormat:@"window.scrollBy({left: %.0f, top: %.0f, behavior: 'instant'})",
                                                   dx / zoom, dy / zoom]];
}

- (void)runJavaScript:(NSString *)script inFrame:(NSString *)frameIdentifier {
    if (!_browser) return;
    CefRefPtr<CefFrame> frame = _browser->GetFrameByIdentifier(ToCefString(frameIdentifier));
    if (frame) frame->ExecuteJavaScript(ToCefString(script), frame->GetURL(), 0);
}

- (void)fitContentBetween:(NSSize)minimum and:(NSSize)maximum handler:(void (^)(NSSize))handler {
    _fitsContent = YES;
    _fitMinimum = CefSize((int)minimum.width, (int)minimum.height);
    _fitMaximum = CefSize((int)maximum.width, (int)maximum.height);
    _contentSizeHandler = [handler copy];
    if (_browser) _browser->GetHost()->SetAutoResizeEnabled(true, _fitMinimum, _fitMaximum);
}

- (void)contentWantsSize:(NSSize)size {
    if (_closed || _contentSizeHandler == nil) return;
    // After Chromium's call returns: resizing the view makes Chromium lay the page out again.
    void (^handler)(NSSize) = _contentSizeHandler;
    dispatch_async(dispatch_get_main_queue(), ^{
        handler(size);
    });
}

- (void)close {
    [self closeDevTools];
    if (_closed) return;
    _closed = YES;
    [_restTimer cancel];
    _restTimer = nil;
    // A page still being created is closed as soon as it arrives (see browserCreated:).
    // One with downloads running stays, out of sight, until they are done (see PageClient::Close).
    if (_browser) _client->Close(_browser, _view);
}

@end

// MARK: - Runtime

@implementation ChromiumRuntime

+ (BOOL)startWithRootPath:(NSString *)rootPath {
    if (gRunning) return YES;
    NSString *framework = [NSBundle.mainBundle.privateFrameworksPath stringByAppendingPathComponent:@"Chromium Embedded Framework.framework"];
    if (![NSFileManager.defaultManager fileExistsAtPath:framework]) return NO;
    if (![NSApp isKindOfClass:BaseApplication.class]) return NO;

    gLibraryLoader = new CefScopedLibraryLoader();
    if (!gLibraryLoader->LoadInMain()) return NO;

    [NSFileManager.defaultManager createDirectoryAtPath:rootPath withIntermediateDirectories:YES attributes:nil error:nil];
    // Website data: which folder each profile uses.
    gRootPath = rootPath.stringByStandardizingPath;
    gFolders = LoadFolders(gRootPath);

    CefMainArgs mainArgs(0, nullptr);
    CefSettings settings;
    settings.external_message_pump = true;
    settings.persist_session_cookies = true;
    settings.log_severity = LOGSEVERITY_WARNING;
    CefString(&settings.root_cache_path) = ToCefString(rootPath);
    CefString(&settings.log_file) = ToCefString([rootPath stringByAppendingPathComponent:@"chromium.log"]);
    CefRefPtr<BaseCefApp> app = new BaseCefApp(true);
    gRunning = CefInitialize(mainArgs, settings, app, nullptr);
    // Security: another copy of Base already has this profile folder open and has been told to come
    // forward. This copy must not go on with the same data: it quits.
    if (!gRunning && CefGetExitCode() == CEF_RESULT_CODE_NORMAL_EXIT_PROCESS_NOTIFIED) {
        NSLog(@"Base: already running with this profile folder; switched to that copy");
        exit(0);
    }
    if (gRunning) {
        EnableHistorySwipe();
        AdjustPageViewClicks();
    }
    // Website data: old profile folders an earlier run didn't get to remove. Only now: Chromium has
    // started on the root folder, so no other copy of Base has it, and no profile is open yet.
    if (gRunning) RemovePendingProfiles(gRootPath);
    return gRunning;
}

+ (BOOL)isRunning {
    return gRunning;
}

+ (NSInteger)openPageCount {
    return gOpenPages;
}

+ (void)closeAllPagesThen:(void (^)(void))done {
    // Session: from here on no page starts (see loadAddress:).
    gQuitting = true;
    if (!gRunning || (gOpenPages <= 0 && gPagesOnTheWay <= 0)) {
        done();
        return;
    }
    void (^once)(void) = [done copy];
    gWhenAllClosed = once;
    for (ChromiumPage *page in gPages.allObjects) [page close];
    // Session: pages that were kept for their downloads have nothing to wait for any more.
    PageClient::FinishAllClosing();
    // Pages closed earlier whose close Chromium hasn't finished (see PageClient::ViewTakenOut).
    PageClient::LeaveAllTakenOutForShutdownSoon();
    // Developer tools whose page is already gone would otherwise keep quitting waiting forever.
    CloseAllDevTools();
    // Quitting must end even when Chromium never reports a page closed (or one never arrives).
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kQuitCloseTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (gWhenAllClosed != once) return;
        NSLog(@"Base: Chromium pages were still open after %.0f s; quitting anyway (open=%ld, on the way=%ld)", kQuitCloseTimeout,
              (long)gOpenPages, (long)gPagesOnTheWay);
        gWhenAllClosed = nil;
        once();
    });
    // Everything may have closed already.
    FireWhenAllClosedIfDone();
}

+ (void)shutdown {
    if (!gRunning) return;
    gRunning = false;
    if (gContexts != nullptr) gContexts->clear();
    // Downloads still running are stopped by the shutdown; their handles must not outlive it.
    if (gDownloads != nullptr) gDownloads->clear();
    [ChromiumPump stop];
    CefShutdown();
    // Chromium has let go of every file: the folders of profiles deleted or cleared in this run can go.
    RemovePendingProfiles(gRootPath);
}

+ (id<ChromiumDownloadDelegate>)downloadDelegate {
    return gDownloadDelegate;
}

+ (void)setDownloadDelegate:(id<ChromiumDownloadDelegate>)delegate {
    gDownloadDelegate = delegate;
}

+ (void)cancelDownload:(NSInteger)identifier {
    if (gDownloads == nullptr) return;
    auto found = gDownloads->find((uint32_t)identifier);
    if (found != gDownloads->end()) found->second->Cancel();
}

// MARK: Website data

+ (void)addCookies:(NSArray<ChromiumCookie *> *)cookies profilePath:(NSString *)profilePath completion:(void (^)(NSIndexSet *))completion {
    NSMutableIndexSet *stored = [NSMutableIndexSet indexSet];
    if (!gRunning || cookies.count == 0) {
        completion(stored);
        return;
    }
    NSArray<ChromiumCookie *> *items = [cookies copy];
    CefRefPtr<CefRequestContext> context = ContextFor(profilePath);
    __block BOOL reported = NO;
    void (^report)(void) = ^{
        if (reported) return;
        reported = YES;
        completion(stored);
    };
    __block NSInteger waiting = (NSInteger)items.count;
    void (^answered)(void) = ^{
        waiting -= 1;
        if (waiting > 0) return;
        // Every cookie has been taken or turned down. Report once the ones taken are on disk too.
        CefRefPtr<CefCookieManager> manager = context->GetCookieManager(nullptr);
        if (!manager || !manager->FlushStore(new BlockCompletion(report))) report();
    };
    // A profile not used yet in this run is still opening; its cookie store says when it is ready.
    context->GetCookieManager(new BlockCompletion(^{
        CefRefPtr<CefCookieManager> manager = context->GetCookieManager(nullptr);
        if (!manager) {
            report();
            return;
        }
        [items enumerateObjectsUsingBlock:^(ChromiumCookie *item, NSUInteger index, BOOL *stop) {
            CefCookie cookie;
            CefString(&cookie.name) = ToCefString(item.name);
            CefString(&cookie.value) = ToCefString(item.value);
            // No domain makes it a cookie for the one host in the address below. Passing the host
            // as the domain instead would hand the cookie to every subdomain as well, and Chromium
            // refuses "__Host-" cookies that come with a domain.
            BOOL forSubdomains = [item.domain hasPrefix:@"."];
            NSString *host = forSubdomains ? [item.domain substringFromIndex:1] : item.domain;
            if (forSubdomains) CefString(&cookie.domain) = ToCefString(item.domain);
            CefString(&cookie.path) = ToCefString(item.path.length > 0 ? item.path : @"/");
            cookie.secure = item.isSecure;
            cookie.httponly = item.isHTTPOnly;
            if (item.expires != nil) {
                // Chromium counts in microseconds from the year 1601.
                cookie.has_expires = true;
                cookie.expires.val = (int64_t)((item.expires.timeIntervalSince1970 + 11644473600.0) * 1000000.0);
            }
            switch (item.sameSite) {
                case 1: cookie.same_site = CEF_COOKIE_SAME_SITE_NO_RESTRICTION; break;
                case 2: cookie.same_site = CEF_COOKIE_SAME_SITE_LAX_MODE; break;
                case 3: cookie.same_site = CEF_COOKIE_SAME_SITE_STRICT_MODE; break;
                default: cookie.same_site = CEF_COOKIE_SAME_SITE_UNSPECIFIED; break;
            }
            // Chromium wants an address the cookie could have been set from; the path is given above.
            if ([host containsString:@":"] && ![host hasPrefix:@"["]) host = [NSString stringWithFormat:@"[%@]", host];
            NSString *url = [NSString stringWithFormat:@"%@://%@/", item.isSecure ? @"https" : @"http", host];
            __block BOOL counted = NO;
            void (^done)(bool) = ^(bool success) {
                if (counted) return;
                counted = YES;
                if (success) [stored addIndex:index];
                answered();
            };
            // False means the address was no good; then the callback never comes.
            if (!manager->SetCookie(ToCefString(url), cookie, new BlockSetCookie(done))) done(false);
        }];
    }));
    // Whatever happens inside Chromium, the import doesn't wait for ever.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kAnswerTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), report);
}

+ (void)clearDataForProfilePath:(NSString *)profilePath completion:(void (^)(BOOL))completion {
    BOOL complete = YES;
    NSString *root = RootOfProfile(profilePath);
    if (profilePath == nil) {
        // Private: pages from now on start in a new, empty context.
        RetireContext("");
    } else if (root == nil) {
        complete = NO;
    } else if (gRunning) {
        // Pages from now on start in a new context, on a new and empty folder.
        RetireContext(ProfileKey(profilePath));
        complete = MoveToNewFolder(root, profilePath.lastPathComponent);
    } else {
        // Chromium isn't running in this copy of Base, so it may be running in another: the
        // profile's folders go when Chromium next starts here, before the profile is opened.
        ForgetProfileFolders(root, profilePath.lastPathComponent);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        completion(complete);
    });
}

+ (void)clearCacheForProfilePath:(NSString *)profilePath completion:(void (^)(BOOL))completion {
    std::string key = ProfileKey(profilePath);
    bool loaded = gContexts != nullptr && gContexts->find(key) != gContexts->end();
    NSString *folder = profilePath == nil ? nil : ProfileFolderFor(profilePath);
    if (!gRunning || (!loaded && ![NSFileManager.defaultManager fileExistsAtPath:folder ?: @""])) {
        // Not open and nothing on disk: there is no cache to clear.
        BOOL complete = gRunning;
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(complete);
        });
        return;
    }
    // Pages can stay open for this: what they have already loaded stays on screen.
    CefRefPtr<CefRequestContext> context = ContextFor(profilePath);
    __block BOOL reported = NO;
    void (^report)(BOOL) = [^(BOOL complete) {
        if (reported) return;
        reported = YES;
        // Opened only for this and no page asked for since: Chromium can let go of the profile again.
        if (!loaded && gContexts != nullptr) {
            ProfileState &state = StateFor(key);
            if (state.open == 0 && state.creating == 0) gContexts->erase(key);
        }
        completion(complete);
    } copy];
    context->ClearHttpCache(new BlockCompletion(^{
        report(YES);
    }));
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(kAnswerTimeout * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        report(NO);
    });
}

+ (void)deleteProfileAtPath:(NSString *)profilePath completion:(void (^)(void))completion {
    NSString *root = RootOfProfile(profilePath);
    if (root != nil) {
        RetireContext(ProfileKey(profilePath));
        // On the list first: whatever happens next, the folders go at the latest when Chromium next
        // starts here.
        NSArray<NSString *> *names = ForgetProfileFolders(root, profilePath.lastPathComponent);
        // Right away only what this copy's Chromium (which owns the root folder) hasn't opened in
        // this run; without Chromium running here, another copy may have them open.
        if (gRunning) {
            NSMutableArray<NSString *> *left = PendingRemovals(root);
            for (NSString *name in names) {
                if ([gOpenedFolders containsObject:name] || !RemoveProfileFolder(root, name)) continue;
                [left removeObject:name];
            }
            SaveLines(root, kRemovalsFile, left);
        }
    }
    dispatch_async(dispatch_get_main_queue(), completion);
}

+ (void)forgetPrivateData {
    // Private pages from now on start in a new, empty context. The old one was never on disk; the
    // pages still closing keep it until the last of them has closed, then it is let go of.
    RetireContext("");
}

// MARK: Getting ready for a page

+ (void)lookUpHost:(NSString *)host profilePath:(NSString *)profilePath {
    if (!gRunning || gQuitting || host.length == 0 || profilePath == nil) return;
    // The profile's own context, the one its pages load in. Chromium takes an address and looks up
    // the name in it; no request of any kind goes to the site.
    ContextFor(profilePath)->ResolveHost(ToCefString([@"https://" stringByAppendingString:host]), new IgnoredResolve());
}

+ (void)setExtensionFolders:(NSArray<NSString *> *)folders inside:(NSString *)root {
    // Too late once Chromium has started: it has read its command line.
    if (gRunning) return;
    gRequestedExtensionFolders = [folders copy];
    gExtensionsRoot = [root copy];
}

+ (NSArray<NSString *> *)loadedExtensionFolders {
    return gLoadedExtensionFolders;
}

+ (NSString *)chromiumVersion {
    return [NSString stringWithFormat:@"%d.%d.%d.%d", CHROME_VERSION_MAJOR, CHROME_VERSION_MINOR, CHROME_VERSION_BUILD, CHROME_VERSION_PATCH];
}

@end
