// The program behind Base's helper apps. Chromium runs each site's page, the graphics work and the
// network stack in processes of their own; every one of them is this executable, started by
// Chromium with arguments saying which job to do.

#include <chrono>
#include <map>
#include <string>

#include "include/cef_app.h"
#include "include/cef_v8.h"
#include "include/wrapper/cef_library_loader.h"

// In libBaseHelperStart.dylib (start.c).
extern "C" int BaseHelperSandboxStarted(void);

namespace {

// Unsent input
// Base puts idle tabs to sleep: the page is thrown away and loaded again when the tab is selected.
// Whatever the user typed into it and hasn't sent would be gone, so Base leaves a tab alone once
// the user has edited something in it (see "Unsent input" in Base/Chromium/Bridge/BaseChromium.mm).
// A page's process is where every such edit can be seen, whichever way it was made: typing,
// dictation, the emoji picker, a paste or a drop, a checkbox or a menu, a file chosen. So in each
// frame, before any of the page's own code has run, the helper listens for the events the browser
// sends when the user changes something, and tells Base.
//
// It only ever says "the user edited something". A page can't take the listener away (it never
// gets hold of the function), and events a script makes up are not counted: only real ones.

// BaseChromium.mm has the same name.
const char kInputMessage[] = "base.input";

// What the browser sends when the user changes the page's content: text going in or out of a
// field or an editor ("beforeinput" also covers editors that draw their own text), a form control
// changed, and data handed to the page with a paste, a cut or a drop.
const char* const kEditEvents[] = {"beforeinput", "input", "change", "paste", "cut", "drop"};

/// The listener: called with the event, passes the news on to Base.
class InputReporter : public CefV8Handler {
 public:
  bool Execute(const CefString& name,
               CefRefPtr<CefV8Value> object,
               const CefV8ValueList& arguments,
               CefRefPtr<CefV8Value>& retval,
               CefString& exception) override {
    if (arguments.empty() || !arguments[0]->IsObject()) {
      return true;
    }
    // True only for events that come from the user's own action. A page can't set it.
    CefRefPtr<CefV8Value> trusted = arguments[0]->GetValue("isTrusted");
    if (!trusted || !trusted->IsBool() || !trusted->GetBoolValue()) {
      return true;
    }
    // Typing sends an event or two per key; Base needs to hear only that it is going on. It is
    // said again every second rather than once, because a message sent while the page is busy
    // going somewhere may not arrive.
    const auto now = std::chrono::steady_clock::now();
    if (said_ && now - last_said_ < std::chrono::seconds(1)) {
      return true;
    }
    CefRefPtr<CefV8Context> context = CefV8Context::GetCurrentContext();
    CefRefPtr<CefFrame> frame = context ? context->GetFrame() : nullptr;
    if (!frame) {
      return true;
    }
    frame->SendProcessMessage(PID_BROWSER, CefProcessMessage::Create(kInputMessage));
    said_ = true;
    last_said_ = now;
    return true;
  }

 private:
  bool said_ = false;
  std::chrono::steady_clock::time_point last_said_;
  IMPLEMENT_REFCOUNTING(InputReporter);
};

class HelperApp : public CefApp, public CefRenderProcessHandler {
 public:
  CefRefPtr<CefRenderProcessHandler> GetRenderProcessHandler() override {
    return this;
  }

  void OnContextCreated(CefRefPtr<CefBrowser> browser,
                        CefRefPtr<CefFrame> frame,
                        CefRefPtr<CefV8Context> context) override {
    if (!IsPageContext(frame, context)) {
      return;
    }
    // CEF makes no function without a name. The page never sees this one, named or not.
    CefRefPtr<CefV8Value> listener = CefV8Value::CreateFunction("reportInput", new InputReporter());
    if (!listener) {
      return;
    }
    // The browser's own addEventListener, taken now: later the page may have put its own in its
    // place, and the listener is never handed to code of the page's.
    CefRefPtr<CefV8Value> window = context->GetGlobal();
    CefRefPtr<CefV8Value> add = window ? window->GetValue("addEventListener") : nullptr;
    if (!add || !add->IsFunction()) {
      return;
    }
    listeners_[frame->GetIdentifier().ToString()] = {listener, add};
    Listen(context, listener, add);
  }

  void OnContextReleased(CefRefPtr<CefBrowser> browser,
                         CefRefPtr<CefFrame> frame,
                         CefRefPtr<CefV8Context> context) override {
    if (IsPageContext(frame, context)) {
      listeners_.erase(frame->GetIdentifier().ToString());
    }
  }

  // A document that is written anew (document.open(), as older rich-text editors do to the frame
  // they edit in) drops every listener on its window, this one included. Nothing can be edited
  // before the keyboard is put somewhere in the frame, so that is when the listener goes back on.
  // Adding one that is still there changes nothing.
  void OnFocusedNodeChanged(CefRefPtr<CefBrowser> browser,
                            CefRefPtr<CefFrame> frame,
                            CefRefPtr<CefDOMNode> node) override {
    if (!frame) {
      return;
    }
    auto found = listeners_.find(frame->GetIdentifier().ToString());
    if (found == listeners_.end()) {
      return;
    }
    CefRefPtr<CefV8Context> context = frame->GetV8Context();
    if (!context || !context->Enter()) {
      return;
    }
    Listen(context, found->second.listener, found->second.add);
    context->Exit();
  }

 private:
  /// True for the context the page's own scripts run in. An extension's script in the page has
  /// one of its own for the same frame; one listener per frame is enough.
  static bool IsPageContext(CefRefPtr<CefFrame> frame, CefRefPtr<CefV8Context> context) {
    CefRefPtr<CefV8Context> own = frame ? frame->GetV8Context() : nullptr;
    return own && context && own->IsSame(context);
  }

  /// Puts the listener on the frame's window, ahead of anything the page adds: it hears each
  /// event first, on its way down to the element, where no code of the page's can stop it.
  static void Listen(CefRefPtr<CefV8Context> context, CefRefPtr<CefV8Value> listener, CefRefPtr<CefV8Value> add) {
    CefRefPtr<CefV8Value> window = context->GetGlobal();
    if (!window) {
      return;
    }
    for (const char* type : kEditEvents) {
      CefV8ValueList arguments;
      arguments.push_back(CefV8Value::CreateString(type));
      arguments.push_back(listener);
      arguments.push_back(CefV8Value::CreateBool(true));
      add->ExecuteFunction(window, arguments);
    }
  }

  // The listener of each frame in this process, by the frame's identifier, for as long as the
  // frame's script context lives. Only touched on the page's main thread.
  struct FrameListener {
    CefRefPtr<CefV8Value> listener;
    // The browser's addEventListener for the frame's window, as it was before any page code ran.
    CefRefPtr<CefV8Value> add;
  };
  std::map<std::string, FrameListener> listeners_;
  IMPLEMENT_REFCOUNTING(HelperApp);
};

}  // namespace

int main(int argc, char* argv[]) {
  // The sandbox is on already: the helper's first library started it before this program, or
  // anything of Chromium's, had run (see start.c).
  if (!BaseHelperSandboxStarted()) {
    return 1;
  }

  // The framework is in memory too, named among the libraries the helper starts with. This finds
  // it there and connects CEF's functions to it.
  CefScopedLibraryLoader library_loader;
  if (!library_loader.LoadInHelper()) {
    return 1;
  }

  CefMainArgs main_args(argc, argv);
  CefRefPtr<HelperApp> app = new HelperApp();
  return CefExecuteProcess(main_args, app, nullptr);
}
