# The interface language follows macOS's first preferred language, picked once at launch

Every on-screen text comes in Korean and English. The app shows Korean when the **first** language in macOS's preferred languages (`Locale.preferredLanguages.first`) is Korean, and English otherwise: when Korean is second or lower, when the first language is Chinese with a Korean region (`zh-Hans-KR`), and when the list is empty. It picks once at launch and keeps that language while it runs; to switch, the user changes the language order in System Settings and reopens the app. Each text is written in code as a Korean and English pair, never looked up through `Bundle`.

## Why not Bundle localization

A String Catalog (`.xcstrings`) or `Localizable.strings` is looked up through `Bundle`, and `Bundle` walks the whole preference list for the first language the app has. Measured: `Bundle.preferredLocalizations(from: ["en", "ko"], forPreferences: ["ja-JP", "ko-KR", "en-US"])` returns `["ko"]`, so a user whose first language is Japanese would get Korean. The request was English whenever the first language is not Korean.

Getting the first-language rule out of `Bundle` means picking the `.lproj` by hand, which is the same decision code as a pair in code, with a resource bundle added. The core has no resources today, and the app's SwiftPM resource bundle is put in place by a copy `scripts/bundle.sh` makes by hand, since codesign refuses unsealed files at the bundle's root; a second resource bundle would need the same.

## How it works

- **Pairs, not keys.** A text takes both languages at once, so none can ship in one language only. Korean and English put words in a different order, so a sentence built from parts is built per language.
- **Once at launch.** The app sets the language before it draws anything. A text never changes language under the user while the panel is open.
- **Korean by default in tests.** The tests' expected strings are Korean; a test that needs English sets the language for its own task only, so tests running beside it in parallel keep Korean.

## Considered options

- **Bundle localization** (`.xcstrings`, `Localizable.strings`). Picks a Korean further down the list, as measured above.
- **Korean whenever Korean is anywhere in the list.** The same outcome as Bundle, against the request.
- **Overriding the app's `AppleLanguages` at launch** so that macOS's own texts match the app's. Its effects and side effects were not measured.

## Consequences

- **Texts macOS draws follow macOS's own rule,** not this one: the file picker's buttons, a text field's context menu and the permission prompts go by `Bundle` and the localizations the app declares, so they can be in another language than the app's own texts.
- **A language change needs a relaunch.** Changing the order in System Settings does nothing to a running app.
