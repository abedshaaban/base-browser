# Base

A fast, simple, native macOS browser inspired by Arc — spaces, sidebar or top-bar layout, no AI bloat.

- Swift + SwiftUI/AppKit on WebKit (`WKWebView`), macOS 15.4+
- Spaces with isolated profiles (`WKWebsiteDataStore(forIdentifier:)`)
- Idle tabs are suspended (web view discarded, history kept) to save memory
- Web extensions via `WKWebExtensionController`
- Cookie import from other browsers

## Build

```sh
brew install xcodegen
xcodegen generate
xcodebuild -project Base.xcodeproj -scheme Base -derivedDataPath build build
open build/Build/Products/Debug/Base.app
```

The `.xcodeproj` is generated from `project.yml` and not checked in.
