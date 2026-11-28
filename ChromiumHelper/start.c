// The first library a Base helper loads (libBaseHelperStart.dylib). It turns the sandbox on.
//
// A helper names Chromium's framework among the libraries it starts with, so that macOS maps the
// framework in before the program runs. Loaded that way the framework's 13 MB of pointer tables
// stay shared with the file on disk and are filled in page by page as they are read; loaded later,
// with dlopen, every helper gets a filled-in copy of its own, which is 13 MB of memory per process.
// Chrome's helpers do the same, for the same reason.
//
// The sandbox still has to come before anything of the framework's runs, and before the system
// libraries the framework brings in set themselves up: what they open or connect to while the
// process is still free would stay within a page's reach afterwards. macOS runs each library's
// start-up code in the order the program lists the libraries, so this one is listed first and does
// nothing but start the sandbox. By the time AppKit and the others set up, they are inside it.

#include <crt_externs.h>
#include <dlfcn.h>
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

// Chromium's sandbox library, from the helper's own folder:
// Base.app/Contents/Frameworks/Base Helper.app/Contents/MacOS.
static const char kSandboxLibrary[] =
    "../../../Chromium Embedded Framework.framework/Libraries/libcef_sandbox.dylib";

// What the sandbox library handed back. It stays for the life of the process.
static void* sandbox_context = NULL;

// The helper can't run outside the sandbox, so a failure ends it here, before any other library
// has set itself up.
static void Fail(const char* what, const char* detail) {
  fprintf(stderr, "Base Helper: %s%s%s\n", what, detail ? ": " : "", detail ? detail : "");
  _exit(1);
}

__attribute__((constructor)) static void StartSandbox(void) {
  char executable[PATH_MAX];
  uint32_t size = sizeof(executable);
  if (_NSGetExecutablePath(executable, &size) != 0) {
    Fail("the path to the helper is too long", NULL);
  }
  // dirname keeps its answer in storage of its own, so the buffer can be written over.
  const char* folder = dirname(executable);
  char library[PATH_MAX];
  if (!folder || snprintf(library, sizeof(library), "%s/%s", folder, kSandboxLibrary) >= (int)sizeof(library)) {
    Fail("the path to the sandbox library is too long", NULL);
  }
  void* handle = dlopen(library, RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
  if (!handle) {
    Fail("couldn't load the sandbox library", dlerror());
  }
  void* (*initialize)(int, char**) = (void* (*)(int, char**))dlsym(handle, "cef_sandbox_initialize");
  if (!initialize) {
    Fail("the sandbox library has no cef_sandbox_initialize", dlerror());
  }
  // Chromium passes the sandbox's rules to the helper over a pipe named in its arguments; a
  // process that is meant to run without one gets a context all the same.
  sandbox_context = initialize(*_NSGetArgc(), *_NSGetArgv());
  if (!sandbox_context) {
    Fail("the sandbox couldn't be started", NULL);
  }
}

// For the helper's main(): true when the sandbox was started above. A helper built without this
// library doesn't link, so it can't end up running with no sandbox at all.
__attribute__((visibility("default"))) int BaseHelperSandboxStarted(void) {
  return sandbox_context != NULL;
}
