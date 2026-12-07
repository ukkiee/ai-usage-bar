# The app is Swift, built as a SwiftPM package, not Rust

The app replaces RunCat Neo, SwiftBar and OpenUsage with one **Menu-Bar Item**, a glass **Usage Panel** and a settings window, and it absorbs the Python poller, so it alone reads usage, refreshes Codex tokens and runs **Delegated Refresh**. We build it in Swift as a SwiftPM package compiled from the command line with Xcode's toolchain (no `.xcodeproj`): AppKit draws the **Menu-Bar Item**, SwiftUI draws the **Usage Panel** and the settings window. Adding an **Account**, or signing one back in, runs the Provider's own CLI login (`claude auth login`, `codex login`) in that home, so the app still never writes a Claude credential (ADR 0001).

*Later:* the separate settings window gave way to a settings screen inside the **Usage Panel**; the choice of Swift and SwiftPM above is unchanged.

## Considered options

- **Rust + GPUI 0.2.2**: measured to build (with `runtime_shaders`, since `xcrun metal` was absent) and to open a PopUp window from a status item. But GPUI has no status-item API, so the item, its colored title and any glass are unsafe AppKit calls through `cocoa`/`objc`. `block 0.1.6` carries a future-incompatibility warning, the release binary was 5.8 MB at 94 MB resident with the panel open, each build left a 3.4 GB target directory, and x86_64 needed a hand-fetched `rust-std` because rustup is killed on this machine.
- **Rust + Tauri 2**: the tray title is plain text, so color needed the same unsafe AppKit escape through `ns_status_item`, and the panel would be a WebView. Release binary 11.4 MB at 87 MB resident with no window open.
- **Swift with the Command Line Tools only**: works, but the CLT ships no `SwiftUIMacros` plugin (`@State` fails to compile) and neither its Testing macros nor XCTest are usable, so tests needed the swift-testing package plus a manual linker path. Xcode 27.2 removed both workarounds.
- **Keep the Python poller under launchd**: keeps token refresh independent of the app and keeps its 239 tests, but leaves two programs and a Python dependency.
- **In-app OAuth**: would borrow each CLI's OAuth client and write credentials in that CLI's format, which breaks ADR 0001.

Swift measured 69 KB and 51 MB resident, cross-built to x86_64 with `-target` as is, and built `.glassEffect` against SDK 27.0.

## Consequences

- **macOS 14 is the floor**, because shared state uses `@Observable`. Glass is used on macOS 26 and later, with a translucent fallback below.
- **Token refresh stops whenever the app is not running.** The Login Item keeps it running.
