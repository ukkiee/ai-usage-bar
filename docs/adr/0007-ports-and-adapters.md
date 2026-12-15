# The core reaches the OS only through ports, and the adapters are a target of their own

The package is laid out as ports and adapters (hexagonal). `UsageCore` holds the logic in four folders, `Domain`, `Application`, `Ports` and `Presentation`, and never calls the OS itself: the network, the Keychain, processes, pseudo-terminals, files and iCloud Drive reach it only through the protocols in `Ports`, gathered in `Environment`. `UsageAdapters` holds the real implementations of those protocols, and only the app and the tests link it. `AIUsageBar` is the AppKit and SwiftUI app, and its `main.swift` is the one place the ports are wired to their adapters. `render-states` draws the screen states as PNGs. `UsageCoreTests` runs the core against a fake `Environment`.

## Why the core never calls the OS

- **Everything runs under `swift test` with fakes.** A refresh round, an account removal, a **Delegated Refresh** or a **Login Sync** round can be driven to its end with a fake `Environment`, with no real Keychain, network, CLI or iCloud Drive. A test that reached the real OS would depend on the Mac running it, and could read or change the real logins on it.
- **The rules stay readable as rules.** Whether a token is renewed, a folder may go to the Trash or a Mac is behind is decided in the core, on values. How a file is opened or a process stopped lives in the adapter.

## What keeps it that way

- **The compiler** stops the core from using the adapters: `UsageCore` does not depend on `UsageAdapters`, so importing it, or naming one of its types, in the core does not build.
- **`ArchitectureGuardTests`** stops what the compiler cannot. The core imports Foundation, and Foundation alone opens `FileManager`, `URLSession`, `Process` and the Darwin calls; SwiftPM has no setting that bans a system framework for one target. The test reads the core's sources and fails on a direct OS call. It is a text search over code, not comments, so a new kind of OS call needs a line there too.

## Considered options

- **One target, with the live `Environment` inside it.** The fakes worked the same, but nothing but review kept a direct OS call out of the core, and the live implementations sat next to the code they served.
- **A separate `UsageDomain` target as well** (`UsageDomain`, `UsageCore`, `UsageAdapters`). The compiler would also stop domain code from using `Environment`, but only one domain type reads through a port (the Codex login file). In exchange, 21 domain types the application and presentation code use would need wider access, counting types only, not their members, and the tests would need a `@testable import` per module. It would not stop OS calls either: the domain imports Foundation too, so the guard test would still be needed.
- **A separate `Presentation` target.** Few types cross that line, but it stops no risk the guard test leaves open.

## Consequences

- **A new need from the OS takes three pieces:** a protocol in `Ports`, its implementation in `UsageAdapters`, and a fake for the tests.
- **The guard test sees names, not behaviour.** An OS call it does not list passes, so it is as good as its list.
