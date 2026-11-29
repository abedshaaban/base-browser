# Base

A fast, simple, native macOS browser inspired by Arc — spaces, sidebar or top-bar layout, no AI bloat.

- Swift + SwiftUI/AppKit, macOS 15.4+ on Apple silicon
- Pages are drawn by Chromium (through CEF, the Chromium Embedded Framework), built into the app — see
  [Page engine](#page-engine)
- Spaces with isolated profiles: each profile has its own cookies, logins and site data
- Private window (⇧⌘P): no history, nothing saved, cookies dropped when it closes
- Idle tabs are suspended to save memory (page discarded, history kept, loaded again when selected): after an
  hour by default, sooner on battery (a quarter of the time) and in Low Power Mode (an eighth), never in under
  5 minutes. A tab you have typed in, one playing sound or in a call, and one with the developer tools open are
  left alone. Settings → General changes the time or turns it off.
- Bookmarks: ⇧⌘D to keep a page, ⌥⌘B for the list, the Bookmarks menu, and matches in the command bar
- Setup assistant on first launch (Base → Set Up Base… to run it again)
- Import bookmarks, history and cookies from Chrome, Arc, Dia, Brave, Edge, Firefox, Safari and others
  (File → Import from Browser…, or Settings → Import). Arc's pinned tabs become one bookmark folder per space.
- Can be the default browser: opens links from other apps, `mailto:`/app links are handed to their apps
- Find on page (⌘F), downloads list (⌥⌘L), print / save as PDF (⌘P), per-site zoom, open file (⌘O)
- Error pages for failed loads and crashed pages, HTTP sign-in and JavaScript prompts, link preview on hover
- Right-click menus: open links in a new tab, background tab, another space or a private window; download links, images and video; save page (⌥⌘S), print, view source; close other tabs
- Keyboard shortcuts you can change: Settings → Shortcuts (or Base → Keyboard Shortcuts…)
- Chromium's developer tools, docked to the right or bottom: ⌥⌘I, Inspect Element ⌥⌘C, Console ⌥⌘J (Develop menu)
- Chrome extensions, partly: see [Extensions](#extensions)

## Safety

- The address field only follows navigations you started; a page that redirects somewhere that never loads can't
  borrow that site's name. The lock appears once a page has actually arrived over https.
- Pop-ups need a click. Page dialogs are sheets on their own window, name the site they come from, and can be
  switched off from the second one on. Pages can't launch other apps in a loop.
- Downloads are quarantined (Gatekeeper checks them before they run), quitting asks before cancelling active ones.
- A private window leaves no history, session, site icons, log lines or download list behind.
- While you type an address in the command bar, Base looks up the name of the site it expects you to open, so the
  page starts sooner. Only for a site you have bookmarked or been to, never from a private window, and nothing is
  sent to the site itself before you press Return.
- Your data lives in a folder only you can read. A session, bookmark or extension file that can't be read is kept
  aside (`*.unreadable-…`) instead of being overwritten, and `state.backup.json` holds the session from the last run.
- Tabs closed by hand or by auto-archive stay under History → Recently Closed (the last 300).

## Page engine

Pages are drawn by Chromium, built into the app, so it is only as new as your build of Base: see
[Keeping Chromium up to date](#keeping-chromium-up-to-date). Cookies, logins and other site data live in
`~/Library/Application Support/Base/Chromium`, one folder per profile. If Chromium can't start (for example a build
without the framework), Base says so and quits. The unit tests never start it.

## Extensions

Chrome extensions run in Chromium, with partial support. Add them in Settings → Extensions (or the Extensions menu)
from the Chrome Web Store (a link or the 32-letter ID), a .zip or .crx file, or an unpacked folder. Base asks first,
listing the permissions and sites the extension wants. A .zip or .crx package is refused when it contains links to
other places on the Mac or unpacks to an absurd size.

- Files live in `~/Library/Application Support/Base/Extensions`, one folder per extension, listed in `registry.json`.
  A package's own key is written into its manifest, so an extension from the Web Store keeps its Web Store ID.
- Chromium only takes extensions in as it starts, so adding, removing, turning on or turning off an extension
  applies after a restart; Settings says when one is needed and has a Restart button.
- Extensions run in every space's profile, each with its own extension storage, and never in private windows.
- Content scripts, background service workers, storage, messaging and request blocking (declarativeNetRequest)
  work. Each extension with a toolbar button gets one next to the address field: a click opens its pop-up, sized to
  its content as in Chrome; right-click for Options, Manage Extensions… and Remove…. Links from a pop-up open as tabs.
- Extensions can't see Base's tabs or windows (`chrome.tabs.query` and `chrome.windows.getAll` find none), so ones
  that need to know which tab is open, like most password managers, don't fully work. A button without a pop-up
  can't be clicked through to the extension, and badges and changing icons aren't shown.

<!-- KNOWN-LIMITATIONS: this list is finalised once the Chromium work is complete. -->
### Known limitations

- Extensions are only partly supported: see [Extensions](#extensions).
- After a restart, Back and Forward reload the saved pages; their scroll position and form contents don't come back.
- Chromium would normally encrypt its cookie file with a key in the keychain. Because Base is not signed with a
  Developer ID, it uses a fixed key instead, so those cookies are protected by file permissions only.
- Apple silicon only: the Chromium that is fetched is the arm64 build.
<!-- /KNOWN-LIMITATIONS -->

## Build

You need Xcode with Swift 6.2 or newer (Xcode 26+), [Homebrew](https://brew.sh), and an Apple silicon Mac.

```sh
make setup   # installs xcodegen, swiftlint and cmake, fetches Chromium, generates Base.xcodeproj, enables the git hooks
make run     # build and launch
make release # optimised build with the hardened runtime: build/Build/Products/Release/Base.app
make install # the same, put in /Applications (INSTALL_DIR=~/Applications for just you)
make dmg     # the same, as a disk image to install from: build/Base-<version>.dmg
```

The `.xcodeproj` is generated from `project.yml` and not checked in. Run `make generate` after adding or removing files.

The first build (or `make setup`) fetches Chromium: a 140 MB download from the CEF builds site, checked against a
hash pinned in `scripts/fetch-cef.sh`, unpacked into `Vendor/cef` (about 400 MB, not in git) and followed by
about a minute of compiling its wrapper library. Later builds skip all of that. `make clean` leaves `Vendor/`
alone; `make clean-all` removes it too.

Chromium makes the app big: `Base.app` is about 305 MB, of which 289 MB is the Chromium framework. The rest is
Base itself (11 MB) and four small helper apps (1 MB each) that Chromium starts for pages, graphics and networking.
The framework would be 50 MB bigger with all of Chromium's languages. Base is in English, and Chromium words its
own text (a text field's menu, a form's "fill out this field") in the app's language, so only English is copied
in (`LANGUAGES` in `scripts/embed-cef.sh`). The language sites answer in is not affected.

Base and its helpers name the framework among the libraries they start with, as Chrome's do, instead of loading
it once they are running: macOS then shares 13 MB of the framework's tables between all of them, where each
process would otherwise hold a copy. A helper's sandbox still comes first. The one library listed before the
framework, `libBaseHelperStart.dylib` (`ChromiumHelper/start.c`), does nothing but turn it on, and
`scripts/embed-cef.sh` refuses to build a helper that lists them in another order.

Builds are signed ad hoc (no Apple developer account), and releases with a self-made certificate (see
[Releases and updates](#releases-and-updates)). The Release build uses the hardened runtime, so other programs can't
inject code into Base or attach a debugger to it. Because neither signature has a team for macOS to match, Base and
its helpers carry one exception, `disable-library-validation`, without which they could not load the Chromium
framework; the page and graphics helpers may also create machine code as they run (`allow-jit`), which
JavaScript needs. Each file in `ChromiumHelper/` and `Base/Resources/Base.entitlements` says why its entries are there.

### Installing

`make install` replaces an earlier Base in /Applications (it goes to the Trash), but not while that one is running
and never another app called Base. Tabs, spaces, bookmarks and settings live in
`~/Library/Application Support/Base`, so they carry over from build to build. The build number in Base → About Base
is the number of commits, so two builds can be told apart.

`make dmg` makes a disk image with Base and a link to Applications, to drag one onto the other. Its window (the
picture with the arrow, where the icons sit) is laid out by [dmgbuild](https://github.com/dmgbuild/dmgbuild), which
needs Python 3.11 or newer (`brew install python`) and installs itself into `build/dmgbuild` the first time. The
picture is drawn in `scripts/dmg/background.html`; after changing it, run `scripts/dmg/render-background.sh` and
commit the two pictures it makes.

Base isn't notarized, so a copy downloaded on another Mac is stopped by Gatekeeper the first time ("Base Not
Opened"). Since macOS 15, right-click → Open no longer gets past it. Instead, after that first try, open System
Settings → Privacy & Security, scroll down to the message about Base and click Open Anyway. Or, in Terminal:
`xattr -dr com.apple.quarantine /Applications/Base.app`. Updates installed by Base itself aren't stopped.

### Releases and updates

Releases are built on GitHub: Actions → Release → Run workflow, with a version such as `0.2.0`
(`.github/workflows/release.yml`). It builds Base with Xcode 27.0, packs the disk image and publishes both as the
release `v0.2.0`, with an `appcast.xml` beside them. The build number is the number of commits, as in local builds.

Installed copies find new versions through Sparkle (`Base/App/Updates.swift`). Once a day they read the latest
release's `appcast.xml`; when it lists a newer build, Base says so and installs it if the user agrees, or right away
from Base → Check for Updates…. A Debug build doesn't check, and neither does a copy run against a scratch profile.

Two keys keep this safe, both kept as the repository's Actions secrets:

- `SPARKLE_PRIVATE_KEY` signs each disk image. Base installs only what that key signed (its public half is
  `SUPublicEDKey` in `Base/Resources/Info.plist`). Lose it and installed copies can't be updated any more, so it is
  also in the login keychain of the Mac it was made on: Sparkle's `generate_keys --account base-browser -x <file>`
  exports it.
- `BASE_SIGNING_P12` and `BASE_SIGNING_PASSWORD` are the certificate "Base Release Signing" (self-made, valid
  until 2046). Every release signed with it has the same identity, so macOS keeps Base's keychain access and the
  permissions people gave it (camera, microphone, folders) from one version to the next. A copy is in the same
  login keychain.

A release is still not notarized: the first time it is opened on a Mac, Gatekeeper stops it as described above.
Updates installed by Base itself are not stopped.

The app icon is drawn by `scripts/app-icon.swift`; `make icon` redraws `Base/Resources/Assets.xcassets` after
changing it.

### Keeping Chromium up to date

Nobody updates Chromium for you: security fixes come out about once a week, and they reach Base only when you move
it to a newer build. Do this regularly.

```sh
make cef-update    # pins the newest stable build in scripts/fetch-cef.sh and fetches it
make check         # lint + tests, built against it
make release       # then browse for a minute before relying on it
git commit scripts/fetch-cef.sh
```

`make cef-latest` only looks: it prints the newest stable build next to the one Base uses. When a month has gone
by since the pinned version last changed, `make release` says so after it builds.

A newer build of the same Chromium version line rarely needs code changes. A new major version sometimes renames
or changes a CEF call; the compiler then points at `Base/Chromium/Bridge/BaseChromium.mm`, the only file that
talks to CEF, and the new headers in `Vendor/cef/include` document every call. Settings → General shows the
Chromium version that is running.

### Trying a build without touching your real tabs

```sh
BASE_SUPPORT_DIR=/tmp/base-scratch build/Build/Products/Debug/Base.app/Contents/MacOS/Base
```

This runs against a scratch profile in that folder: its own session and history, with Chromium's cookies and site
data in a `Chromium` folder inside it.

## Comparing with Chrome

```sh
make release                      # build what you want measured
make bench                        # launch, memory and idle cost: about 12 minutes, behind your windows
make bench ARGS="--quick"         # a two-minute pass to see it work
make bench ARGS="--speedometer"   # also Speedometer 3.1; each window takes the screen for under a minute
make bench ARGS="--help"          # every option (--runs, --settle, --idle, --sites, --only, …)
```

`make bench` runs the Release build and Google Chrome side by side on this Mac and prints a table; every run goes
to a JSON file in `build/bench/`. Both get a new, empty profile in a temporary folder and the same four pages
(`scripts/bench/pages`, served from this Mac), open in a page area of the same size. It measures launch time to
the first page loaded, the memory of the whole browser (physical footprint over all its processes, as Activity
Monitor counts it), and what the open pages cost when left alone: CPU time, wake-ups and energy. Each is
repeated, and the table gives the median and the range.

Your own Base and Chrome, and their profiles, are not touched: the benchmark starts its own copies, in the
background, and stops only those, however it ends. Arc, if it is open, is only read, and its row is marked as not
comparable (it has your tabs). Nothing needs sudo, and no settings are written.

A run on an Apple M2 Mac with 16 GB:

```
Base and Chrome on this Mac, 2026-11-28 14:51
  Mac     Mac14,3, Apple M2, 16 GB, macOS 26.6.2 (Build 25G83), mains power, load 2.2
  Base    0.1.0 (build 39), on Chromium 158.0.8127.89
  Chrome  158.0.8127.38, on Chromium 158.0.8127.38

LAUNCH  to the first page loaded, 5 launches each, new profile every time
           median           range   first launch
  Base     0.53 s   0.48 – 0.99 s         0.99 s
  Chrome   0.49 s   0.48 – 0.88 s         0.88 s

MEMORY  4 pages open, 30 s after they loaded, 3 runs each
            memory          range   processes   after idle
  Base      323 MB   323 – 325 MB           9       262 MB
  Chrome    388 MB   387 – 390 MB          16       268 MB

    of which   app itself   graphics         pages   extensions     services       other
    Base            73 MB      48 MB   184 MB in 5            –   20 MB in 2           –
    Chrome          78 MB      48 MB   170 MB in 6   61 MB in 4   23 MB in 2   7 MB in 2

IDLE  the same pages left alone for 60 s, 3 runs each
           CPU per minute           range   of one core   wake-ups/s   energy (top)   power
  Base             3.45 s   3.24 – 3.98 s         5.8 %           32            5.3    7 mW
  Chrome           5.72 s   5.65 – 7.49 s         9.5 %           36            8.8   13 mW
```

Under the table come notes on what was and wasn't even between the two, and on what the figures include (the
components Chromium fetches in a new profile's first minutes, for one, in both browsers).

Page speed is the one place Base is behind: Speedometer 3.1 gives it about 40 where Chrome gets about 45 on the
same Mac. That is the Chromium build, not Base. CEF's own sample browser, from the same download, scores the same
40: Chrome's build gives its framework the highest link-time optimisation level
(`thinlto_optimize_max` in `chrome/BUILD.gn`) and CEF's build doesn't ask for it. Closing it means building
Chromium from source, or CEF's builds changing.

[scripts/bench/README.md](scripts/bench/README.md) says how each figure is taken, what the pages are, and how
Speedometer's score is read back.

### Twenty real sites

The four local pages are small. For a load closer to a working day, the same benchmark opened 20 real sites at
once in each browser: GitHub (trending, a repository, its pull requests), MDN, React, Next.js and Python docs,
Hacker News, Wikipedia, YouTube, a Trello board, Slack, Notion, Tailwind CSS and Vercel docs, BBC News, Reddit,
Linear, GitHub Docs and Apple's SwiftUI documentation.

```sh
make bench ARGS="--launch-runs 0 --runs 3 --settle 40 --sites <the 20 addresses, comma-separated>"
```

Two runs on the same Apple M2 Mac with 16 GB, Base (build 49) against Chrome 158, both on 2026-11-30.
Medians of 3 runs each; lower is better in every row.

| | Run 1, Base | Run 1, Chrome | Run 2, Base | Run 2, Chrome |
|---|---:|---:|---:|---:|
| Memory, 40 s after the pages loaded | 2,098 MB | 1,855 MB | 2,078 MB | 1,932 MB |
| Memory after a minute left alone | 1,983 MB | 1,995 MB | 1,966 MB | 1,887 MB |
| CPU per minute while left alone | 6.4 s | 27.3 s | 5.5 s | 19.2 s |
| Wake-ups per second | 83 | 296 | 75 | 294 |
| Processor power while left alone | 33 mW | 192 mW | 25 mW | 133 mW |

What it shows:

- **Left alone, Base costs a fraction of what Chrome does**: about a quarter of the CPU time and wake-ups, and a
  fifth of the power. Pages in tabs you aren't looking at are let rest, and Base runs no built-in
  extensions of its own.
- **Memory is about even.** The pages themselves took the same in both (about 1.8 GB in run 2). Base starts
  some 150–240 MB higher just after loading, and is level with Chrome, or within 80 MB of it, a minute later.
- **Real sites move.** They change from one load to the next and show different things to a new profile, so
  Chrome's own memory ranged from 1.66 to 2.12 GB across runs. Compare runs taken close together, on a Mac that
  isn't busy with much else (both of these ran beside other work, at a load average of about 12).

## Staying green

```sh
make check   # lint + tests + no compiler warnings — run before committing (about a minute)
make lint    # SwiftLint only (rules in .swiftlint.yml)
make test    # unit tests only
```

`make setup` points git at `.githooks/`: **pre-commit** lints the staged Swift files, **commit-msg** turns away messages that credit an AI tool or mention agents (see [AGENTS.md](AGENTS.md)), and **pre-push** runs `make check`.

Compiler warnings fail the build (deprecations excepted), and a failing test stops the run within seconds
(`scripts/run-tests.sh`) instead of waiting on Xcode.

Tests live in `BaseTests/` and cover the tab/space/profile engine, session persistence, private browsing,
address-bar input, history search, the command bar, error pages, external-link handling, zoom, download naming,
context menus, keyboard shortcuts, bookmarks, extensions (IDs, packages, the list Chromium loads), the importers (bookmarks, history and cookies), and the safety rules
above (`NavigationSafetyTests`, `DataSafetyTests`). Two rules keep them safe and fast:

- Tests never start Chromium (tabs stay without a page) or touch the network. Build stores with `TestSupport.makeStore()`.
- All on-disk paths go through `AppPaths`, which redirects to a temporary directory under tests, so a test run
  never reads or writes your real tabs, history, bookmarks or extensions.

`PersistenceTests.stateFileFromVersion010StillLoads` pins the saved-session format. If a change makes it fail,
add a migration rather than editing the fixture — otherwise existing users lose their tabs on update.
