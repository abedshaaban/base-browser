// The Chromium engine as Swift sees it. Chromium (through CEF, the Chromium Embedded Framework) is
// C++; this header is plain Objective-C so the rest of Base never touches C++.

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The application object. Chromium needs to know when an event is being dispatched, which only an
/// NSApplication subclass can tell it.
@interface BaseApplication : NSApplication
@end

@class ChromiumPage;

/// Files being downloaded. Downloads outlive the page that started them, so they report here.
@protocol ChromiumDownloadDelegate <NSObject>
/// A download is about to start. Return where to save it, or nil to refuse it. `isPrivate` is true
/// when it comes from private browsing, also when `page` is already gone.
- (nullable NSString *)chromiumDownload:(NSInteger)identifier
                       pathForFileNamed:(NSString *)name
                                   from:(NSString *)address
                                   page:(nullable ChromiumPage *)page
                              isPrivate:(BOOL)isPrivate;
/// `state`: 0 in progress, 1 finished, 2 cancelled, 3 failed. `fraction` is 0…1, or -1 when unknown.
/// `received` bytes so far of `total` (0 when unknown), coming in at `bytesPerSecond` lately.
- (void)chromiumDownload:(NSInteger)identifier
             didProgress:(double)fraction
                received:(int64_t)received
                   total:(int64_t)total
          bytesPerSecond:(int64_t)bytesPerSecond
                   state:(NSInteger)state;
@end

/// One cookie to add to a profile.
@interface ChromiumCookie : NSObject
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *value;
/// ".example.com" (leading dot) is sent to the domain and everything under it; "example.com" only to
/// that one host.
@property (nonatomic, copy) NSString *domain;
@property (nonatomic, copy) NSString *path;
@property (nonatomic) BOOL isSecure;
@property (nonatomic) BOOL isHTTPOnly;
/// Nil for a cookie that ends with the session.
@property (nonatomic, copy, nullable) NSDate *expires;
/// 0 unspecified, 1 none, 2 lax, 3 strict.
@property (nonatomic) NSInteger sameSite;
@end

/// Starts and stops Chromium for the whole app.
@interface ChromiumRuntime : NSObject
/// Loads the framework and starts Chromium, keeping all browsing data under `rootPath`.
/// Returns NO when the framework isn't in the app bundle or refuses to start.
+ (BOOL)startWithRootPath:(NSString *)rootPath;
@property (class, nonatomic, readonly) BOOL isRunning;
/// Pages that are still open. Chromium may only be shut down when this reaches zero.
@property (class, nonatomic, readonly) NSInteger openPageCount;
/// Closes every page, then calls `done` on the main thread: once none is open or still being made,
/// or after a few seconds at most. No new page starts from then on (it is meant for quitting).
+ (void)closeAllPagesThen:(void (^)(void))done;
/// Stops Chromium. Call once, when quitting, after every page has closed.
+ (void)shutdown;
/// "158.0.8127.89"
@property (class, nonatomic, readonly) NSString *chromiumVersion;

// Extensions. Chromium only adds or removes extensions when it starts.

/// The unpacked extensions for Chromium to load: call before `startWithRootPath:` (later calls do
/// nothing). Only existing folders inside `root` are passed on, by their real paths; a path with a
/// comma in it is left out. They load into every profile with a folder, never into private ones.
+ (void)setExtensionFolders:(NSArray<NSString *> *)folders inside:(NSString *)root;
/// The folders Chromium was given when it started, as real paths. Empty before it starts.
@property (class, nonatomic, readonly) NSArray<NSString *> *loadedExtensionFolders;

@property (class, nonatomic, weak, nullable) id<ChromiumDownloadDelegate> downloadDelegate;
+ (void)cancelDownload:(NSInteger)identifier;

// Website data. A profile is a folder (nil: the private one, kept in memory). Completions run on the
// main thread.

/// Adds cookies to a profile. `completion` gets the positions in `cookies` of the ones Chromium
/// stored, once they are on disk; it turns down cookies that break its rules.
+ (void)addCookies:(NSArray<ChromiumCookie *> *)cookies
       profilePath:(nullable NSString *)profilePath
        completion:(void (^)(NSIndexSet *stored))completion;
/// Removes everything websites stored in a profile (cookies, local storage, databases, service
/// workers, caches, saved sign-ins): pages asked for from now on start in a new, empty context on a
/// new folder. Pages still open keep the old data until they close, so close or reload them. The
/// old folder is deleted once Chromium has stopped (or at its next start). Without Chromium running,
/// the profile's folders are deleted when it next starts. `complete` is NO when the change couldn't
/// be noted down on disk (the old folder may then stay behind, unused).
+ (void)clearDataForProfilePath:(nullable NSString *)profilePath completion:(void (^)(BOOL complete))completion;
/// Removes only a profile's HTTP cache. Sign-ins and site storage stay; open pages are left alone.
+ (void)clearCacheForProfilePath:(nullable NSString *)profilePath completion:(void (^)(BOOL complete))completion;
/// Forgets a profile for good. Its folders go right away when this copy's Chromium hasn't opened
/// them in this run, otherwise once Chromium has stopped (or at its next start). Without Chromium
/// running here, nothing is deleted before Chromium next starts here.
+ (void)deleteProfileAtPath:(NSString *)profilePath completion:(void (^)(void))completion;
/// Ends the private session: private pages opened from now on start with nothing. What the session
/// stored lives in memory only; its context is let go of once its last page has closed.
+ (void)forgetPrivateData;

// Getting ready for a page the user is about to ask for.

/// Looks a site's name up ahead of time, in the profile the page will load in. Only the name
/// server hears of it: nothing is sent to the site. `host` is a bare name ("example.com"). There is
/// no private variant: a private window gives nothing away before a page is asked for.
/// The page still does its own lookup when it loads (Chromium doesn't answer that from this one,
/// and has no call that opens a connection to a site without a request); what the page is spared
/// is waiting for an idle connection to the name server to open again.
+ (void)lookUpHost:(NSString *)host profilePath:(NSString *)profilePath;
@end

/// What was under the pointer when the page's context menu was asked for.
@interface ChromiumContextInfo : NSObject
@property (nonatomic, copy, nullable) NSString *linkAddress;
@property (nonatomic, copy, nullable) NSString *imageAddress;
/// The video or audio under the pointer.
@property (nonatomic, copy, nullable) NSString *mediaAddress;
@property (nonatomic) BOOL mediaIsAudio;
/// Set when the click was inside a frame within the page.
@property (nonatomic, copy, nullable) NSString *frameAddress;
@property (nonatomic, copy) NSString *selection;
@property (nonatomic) BOOL isEditable;
@property (nonatomic) BOOL canUndo;
@property (nonatomic) BOOL canRedo;
@property (nonatomic) BOOL canCut;
@property (nonatomic) BOOL canCopy;
@property (nonatomic) BOOL canPaste;
@property (nonatomic) BOOL canSelectAll;
@property (nonatomic, copy, nullable) NSString *misspelledWord;
@property (nonatomic, copy) NSArray<NSString *> *spellingSuggestions;
/// Where the click was, in the page view's coordinates.
@property (nonatomic) NSPoint location;

// MARK: Page actions (context menu)
/// The frame the click was in, for `runJavaScript:inFrame:`.
@property (nonatomic, copy, nullable) NSString *frameIdentifier;
/// How the video or audio under the pointer is playing.
@property (nonatomic) BOOL mediaIsPaused;
@property (nonatomic) BOOL mediaIsMuted;
@property (nonatomic) BOOL mediaHasAudio;
@property (nonatomic) BOOL mediaLoops;
@property (nonatomic) BOOL mediaShowsControls;
/// False for media whose page draws its own controls and doesn't let them be swapped.
@property (nonatomic) BOOL mediaCanToggleControls;
@end

// MARK: Session (back/forward list)
/// One step of a page's back/forward list.
@interface ChromiumHistoryEntry : NSObject
@property (nonatomic, copy) NSString *address;
@property (nonatomic, copy) NSString *title;
@end

/// A page's back/forward list as it is right now.
@interface ChromiumHistory : NSObject
@property (nonatomic, copy) NSArray<ChromiumHistoryEntry *> *entries;
/// The entry that is showing, or -1 when the list is empty.
@property (nonatomic) NSInteger currentIndex;
@end

/// Who is asking for a name and password (security: so the prompt can say so truthfully).
@interface ChromiumSignInRequest : NSObject
/// The server that asks, or the proxy when `comesFromProxy` is set.
@property (nonatomic, copy) NSString *host;
@property (nonatomic) NSInteger port;
/// What the server says the password is for. Its words, not Base's.
@property (nonatomic, copy) NSString *realm;
/// What was being fetched when it asked.
@property (nonatomic, copy) NSString *address;
@property (nonatomic) BOOL comesFromProxy;
@end

/// What a page reports back. Everything arrives on the main thread.
@protocol ChromiumPageDelegate <NSObject>
- (void)chromiumPage:(ChromiumPage *)page didChangeAddress:(NSString *)address;
- (void)chromiumPage:(ChromiumPage *)page didChangeTitle:(NSString *)title;
- (void)chromiumPage:(ChromiumPage *)page didChangeLoading:(BOOL)isLoading canGoBack:(BOOL)canGoBack canGoForward:(BOOL)canGoForward;
- (void)chromiumPage:(ChromiumPage *)page didChangeProgress:(double)progress;
/// The main frame started loading a document.
- (void)chromiumPageDidStartLoad:(ChromiumPage *)page;
/// The main frame finished loading, with the HTTP status of the document.
- (void)chromiumPage:(ChromiumPage *)page didFinishLoadWithStatus:(NSInteger)status;
/// The main frame failed to load. `code` is a Chromium net error (negative), `text` its name.
- (void)chromiumPage:(ChromiumPage *)page didFailLoadOf:(NSString *)address code:(NSInteger)code text:(NSString *)text;
- (void)chromiumPage:(ChromiumPage *)page didChangeIconAddresses:(NSArray<NSString *> *)addresses;
/// The link under the pointer, or an empty string.
- (void)chromiumPage:(ChromiumPage *)page didHoverLink:(NSString *)address;
/// The page wants a new tab (a link with a target, window.open, ⌘-click). Return the page that should
/// show it, or nil to refuse. `inBackground` is true for ⌘-click and middle-click.
- (nullable ChromiumPage *)chromiumPage:(ChromiumPage *)page
                    pageForNewTabWithAddress:(NSString *)address
                                inBackground:(BOOL)inBackground;
/// A main-frame navigation is about to start. Return NO to stop it (for example to hand a mailto:
/// link to Mail instead).
- (BOOL)chromiumPage:(ChromiumPage *)page shouldNavigateTo:(NSString *)address userGesture:(BOOL)userGesture;
/// The page closed itself (window.close()).
- (void)chromiumPageDidRequestClose:(ChromiumPage *)page;
/// The process drawing the page died.
- (void)chromiumPageDidCrash:(ChromiumPage *)page;
/// What the page was asked to load turned out to be a file, which is being downloaded instead.
- (void)chromiumPageDidStartDownload:(ChromiumPage *)page;
/// The user asked for the context menu. Nothing is shown unless the delegate shows it.
- (void)chromiumPage:(ChromiumPage *)page showContextMenuFor:(ChromiumContextInfo *)info;
/// Progress of a find: how many matches, and which one is selected (1-based, 0 for none).
- (void)chromiumPage:(ChromiumPage *)page didFind:(NSInteger)count current:(NSInteger)current;
/// alert(), confirm() or prompt(): `kind` is 0, 1 or 2. Call `completion` exactly once.
- (void)chromiumPage:(ChromiumPage *)page
    showDialogOfKind:(NSInteger)kind
             message:(NSString *)message
         defaultText:(NSString *)defaultText
              origin:(NSString *)origin
          completion:(void (^)(BOOL accepted, NSString *_Nullable text))completion;
/// The page wants to be asked before it is left ("changes may not be saved").
- (void)chromiumPage:(ChromiumPage *)page confirmLeaving:(void (^)(BOOL leave))completion;
/// A server, or a proxy on the way to one, asked for a name and password. Pass nil to cancel.
- (void)chromiumPage:(ChromiumPage *)page
    needsCredentialsFor:(ChromiumSignInRequest *)request
             completion:(void (^)(NSString *_Nullable user, NSString *_Nullable password))completion;
/// A site asks to use "camera", "microphone", "location" or "clipboard"; everything else has been
/// refused before this is called. `origin` is the address of whoever asks, which for the camera and
/// microphone can be a frame from another site inside the page.
- (void)chromiumPage:(ChromiumPage *)page
              origin:(NSString *)origin
    wantsPermissions:(NSArray<NSString *> *)permissions
          completion:(void (^)(BOOL allowed))completion;
/// Chromium took back the question still being asked (the frame went away, the page navigated):
/// whatever asks the user goes away, and its completion's answer is no longer wanted.
@optional
- (void)chromiumPageWithdrewPermissionRequest:(ChromiumPage *)page;
@required
/// A video or the page itself went full screen, or came back.
- (void)chromiumPage:(ChromiumPage *)page didChangeFullscreen:(BOOL)isFullscreen;

// MARK: Keyboard and gestures
/// A key was pressed in the page. Asked up to twice per press: with `beforePage` YES before the page
/// sees the key, and with NO for a key the page had no use for. Return the work to do instead of
/// passing the key on (it runs right after, once Chromium is done with the key), or nil to carry
/// on: to the page, and from there to the menus. Must not do the work itself.
- (nullable void (^)(void))chromiumPage:(ChromiumPage *)page handleKey:(NSEvent *)event beforePage:(BOOL)beforePage;
/// Whether a swipe back or forward has anywhere to go.
- (BOOL)chromiumPage:(ChromiumPage *)page canNavigateForward:(BOOL)forward;
/// The user swiped back or forward.
- (void)chromiumPage:(ChromiumPage *)page navigateForward:(BOOL)forward;

// MARK: Security (dialogs)
/// Chromium has dropped the page's dialogs (it went to another page, or is closing): any of its
/// alert, confirm, prompt or "leave this page?" questions still on screen must go. Called from
/// inside Chromium: note which ones now, take them down (which answers them) once it has returned.
- (void)chromiumPageDidResetDialogs:(ChromiumPage *)page;

// MARK: Unsent input
// What a page holds that would be lost if it were thrown away and loaded again (a suspended tab).
// Both are called from inside Chromium's own work: note it, do nothing else.
@optional
/// A key went down in the page, before the page saw it. `keyCode` is Chromium's number for the key
/// (the Windows virtual-key code: 0x41 for A, 0x08 for ⌫, 0xE5 for a key an input method took).
/// `inEditableField` is Chromium's own word that the keyboard is in a text field or an editable
/// part of the page; a page can't make it say no while the user types into one.
- (void)chromiumPage:(ChromiumPage *)page didPressKey:(NSInteger)keyCode command:(BOOL)command inEditableField:(BOOL)inEditableField;
/// The user changed what the page holds some other way: an edit from a menu (Paste, Cut, Undo…),
/// or one the page's own process saw happen (text entered or deleted by any means, a checkbox or
/// menu changed, a file chosen, something pasted or dropped). Only the user's own actions count;
/// what a script does to the page is not reported.
- (void)chromiumPageDidReceiveInput:(ChromiumPage *)page;
@end

/// Out of sight: gives a page that was made where nobody can see it time to load and draw, then
/// runs `rest` once, on the main thread (see `+[ChromiumPage showOffScreenOnce:]`).
@interface ChromiumRestTimer : NSObject
/// `rest` runs `afterLoading` seconds after `loadingFinished` is first called, and `atLatest`
/// seconds from now if the page still hasn't loaded by then.
- (instancetype)initAfterLoading:(NSTimeInterval)afterLoading
                        atLatest:(NSTimeInterval)atLatest
                            rest:(void (^)(void))rest NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
- (void)loadingFinished;
/// `rest` won't run any more: the page was seen, or is gone.
- (void)cancel;
/// The times pages get: to draw what they loaded, and to load at all.
@property (class, nonatomic, readonly) NSTimeInterval timeToDraw;
@property (class, nonatomic, readonly) NSTimeInterval longestWait;
@end

/// One web page: a view to put in a window, and the controls for what it shows.
@interface ChromiumPage : NSObject
/// `profilePath` is the folder for this page's cookies and site data; pages sharing a path share a
/// login. Nil means private: nothing is written to disk.
- (instancetype)initWithProfilePath:(nullable NSString *)profilePath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// The view showing the page. Resizes its content to fit.
@property (nonatomic, readonly) NSView *view;
@property (nonatomic, weak, nullable) id<ChromiumPageDelegate> delegate;
/// True once Chromium has created the page (after the first load, or when adopted as a pop-up).
@property (nonatomic, readonly) BOOL isLive;
@property (nonatomic, readonly, nullable) NSString *address;
/// Call right after the page's view has come into a window: calls `done` once Chromium has put the
/// page's picture in (a frame to a tenth of a second later), or after `limit` seconds, whichever is
/// first. Until then the view shows nothing, which is black.
- (void)whenShowingPicture:(void (^)(void))done within:(NSTimeInterval)limit;

- (void)loadAddress:(NSString *)address;
- (void)goBack;
- (void)goForward;
- (void)reload;
- (void)reloadIgnoringCache;
- (void)stopLoading;
/// Gives the page keyboard focus. A page Chromium is still creating gets it as soon as it exists.
- (void)focus;
/// Closes the page for good. The object is useless afterwards.
- (void)close;

// MARK: Session (back/forward list, starting over)
/// Whether Chromium itself has a page to go back or forward to, as of now.
@property (nonatomic, readonly) BOOL canGoBack;
@property (nonatomic, readonly) BOOL canGoForward;
/// The back/forward list. It can only be read: Chromium has no way to put one into a page.
@property (nonatomic, readonly) ChromiumHistory *history;
/// The title Chromium has for the page that is showing, without waiting for it to be reported.
@property (nonatomic, readonly, nullable) NSString *title;
/// Starts over at an address with an empty back/forward list, in the same view. Used to step into
/// history from before the page existed, which Chromium can't be told about.
- (void)restartWithAddress:(NSString *)address;
/// True when the document showing was reached with Back or Forward, where Chromium brings back
/// what was typed into its form fields. As of the last `chromiumPageDidStartLoad:`.
@property (nonatomic, readonly) BOOL showsDocumentFromHistory;
/// True when the page showing is the answer to a form that was sent (an HTTP POST): a receipt, a
/// search result, a report. Loading its address again would not bring it back.
@property (nonatomic, readonly) BOOL showsFormResult;

/// Searches the page. `isNext` continues the same search; otherwise it starts over.
- (void)findText:(NSString *)text forward:(BOOL)forward matchCase:(BOOL)matchCase isNext:(BOOL)isNext;
- (void)stopFinding;
/// 1.0 is 100 %.
@property (nonatomic) double zoomFactor;
- (void)printPage NS_SWIFT_NAME(printPage());
- (void)viewSource;

// MARK: Developer tools
// This version of Chromium only makes its tools as a window of their own: it can't draw them into
// a view of Base's the way it draws pages (it stops the app when asked to). To dock them, Base
// takes the title bar off that window and keeps it, as a child window, exactly over a view in
// the browser window: see `placeDevToolsOver:`.

/// Keeps the tools exactly over `view`, inside its window. Call again whenever the view moves or
/// changes size. `corners` (a CACornerMask) are rounded by `radius` to follow the shape around them.
- (void)placeDevToolsOver:(NSView *)view rounding:(NSUInteger)corners radius:(CGFloat)radius
    NS_SWIFT_NAME(placeDevTools(over:rounding:radius:));
/// Takes the tools off screen if they are still placed over `view` (it left the window: another
/// tab is showing). They stay open and come back when placed again.
- (void)unplaceDevToolsFrom:(NSView *)view NS_SWIFT_NAME(unplaceDevTools(from:));
/// True from the moment the tools are asked for until they close.
@property (nonatomic, readonly) BOOL hasDevTools;
/// Called when the tools open or close, including when they close by themselves.
@property (nonatomic, copy, nullable) void (^devToolsHandler)(BOOL isOpen);
/// Opens the tools, or gives them the keyboard when they are already open. Does nothing until
/// the page is live.
- (void)showDevTools;
/// Opens the tools on one of their panels: "elements", "console", "sources" or "network".
- (void)showDevToolsPanel:(NSString *)panel;
/// Opens the tools and lets the user pick an element in the page with the pointer.
- (void)pickElementInDevTools;
/// Opens the developer tools on the element at a point in the page view.
- (void)inspectElementAt:(NSPoint)point;
- (void)closeDevTools;
/// Gives the tools keyboard focus.
- (void)focusDevTools;

/// "undo", "redo", "cut", "copy", "paste", "pasteAndMatchStyle", "delete" or "selectAll", in the focused frame.
- (void)performEdit:(NSString *)command;
- (void)replaceMisspellingWith:(NSString *)word;
- (void)learnSpelling:(NSString *)word;
/// Saves the file at an address through the download delegate.
- (void)downloadAddress:(NSString *)address;
- (void)exitFullscreen;
/// Runs a script in the page; nothing comes back.
- (void)runJavaScript:(NSString *)script;
/// The page showing can't be called secure: an https page that showed or ran something fetched
/// over plain http, one whose certificate has a problem, or Chromium's own error page standing in
/// for an https page that never arrived. Always false for pages that aren't https.
@property (nonatomic, readonly) BOOL hasInsecureContent;
@property (nonatomic, readonly) BOOL isAudioMuted;
- (void)setAudioMuted:(BOOL)muted;
/// True while the page is recording from the camera or the microphone.
@property (nonatomic, readonly) BOOL isUsingCamera;
@property (nonatomic, readonly) BOOL isUsingMicrophone;

// MARK: Page actions (save, find, context menu)
// The `fetch…` answers arrive once, on the main thread, with nil when the page can't answer.

/// The document's type: "text/html", "application/pdf", "image/png"…
- (void)fetchContentType:(void (^)(NSString *_Nullable contentType))completion;
/// The page's HTML as it is now.
- (void)fetchSource:(void (^)(NSString *_Nullable html))completion;
/// The page with its images and styles as one file (MHTML, Chromium's "Web Page, Single File").
- (void)fetchSnapshot:(void (^)(NSData *_Nullable mhtml))completion;
/// An image the page shows, as PNG data, fetched the way the page fetched it.
- (void)fetchImageAt:(NSString *)address completion:(void (^)(NSData *_Nullable png))completion;
/// Ends a search. `keepSelection` leaves the current match selected, as when the find bar closes.
- (void)stopFindingKeepingSelection:(BOOL)keepSelection;
/// Runs a script in one frame of the page (see `ChromiumContextInfo.frameIdentifier`).
- (void)runJavaScript:(NSString *)script inFrame:(NSString *)frameIdentifier;

// MARK: Out of sight
// Chromium slows down the pages it knows nobody can see. `view` tells it: when it is taken out of
// its window (a tab that isn't selected), and by hiding while the app is hidden. A page that has
// never been on screen is told once it has loaded and drawn (see "Out of sight" in BaseChromium.mm).

/// Lets Chromium see `view` (its own, inside a page's) as visible for a moment by passing it through
/// a window that is never on screen, and puts it back where and as it was. Chromium takes no
/// "hidden" for a page it has never seen visible; after this it does.
+ (void)showOffScreenOnce:(NSView *)view;
/// Unhides what is directly inside `view` (Chromium's, inside a page's) and says whether anything
/// was hidden. Chromium hands over a page it opened for a background tab (a script's window.open
/// during a ⌘-click) with its own view hidden, for the browser to show when the tab is selected.
/// Base selects a tab by putting the page's view in the window, which shows it only if nothing
/// inside is hidden: left as it came, such a tab stays blank.
+ (BOOL)unhideViewsInside:(NSView *)view;

// MARK: Fitting the content (extension pop-ups)
/// Has Chromium lay the page out at the size its content wants, between `minimum` and `maximum`
/// (points), and report that size to `handler` on the main thread whenever it changes. The view's
/// size is left to the caller. Call before the first load.
- (void)fitContentBetween:(NSSize)minimum
                      and:(NSSize)maximum
                  handler:(void (^)(NSSize size))handler NS_SWIFT_NAME(fitContent(minimum:maximum:handler:));
@end

NS_ASSUME_NONNULL_END
