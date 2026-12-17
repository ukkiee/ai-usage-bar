# AI Usage Bar

**English** | [한국어](README.ko.md)

A native macOS menu-bar app that shows, for each **Claude Code** and **Codex** account, how much of the rate limit is left, how many tokens were spent, and what they would cost at API prices. It finds accounts on its own and reuses the logins already on your Mac.

The interface is in Korean when Korean is the **first** language in macOS's preferred languages, and in English otherwise, even when Korean is second or lower. The app picks once at launch: to switch, change the language order in System Settings and reopen the app. Design: [ADR 0008](docs/adr/0008-interface-language.md).

<p>
  <img src="assets/icon.png" alt="AI Usage Bar icon" width="96">
</p>

<img src="assets/preview.png" alt="Usage panel with four example accounts" width="428">

**Contents:** [Install](#install) · [What you see](#what-you-see) · [Accounts](#accounts) · [Reset credits](#reset-credits) · [Several Macs](#several-macs) · [Credentials and safety](#credentials-and-safety) · [Where the numbers come from](#where-the-numbers-come-from) · [Known limits](#known-limits) · [Development](#development)

## Install

You need macOS 14 or later and the `claude` or `codex` CLI. The app signs accounts in and out through it.

### Download

Download `AI-Usage-Bar-<version>.dmg` from [the latest release](https://github.com/ukkiee/ai-usage-bar/releases/latest), open it, and drag "AI Usage Bar.app" onto Applications.

**Not notarized.** macOS blocks the first launch of a downloaded copy. Allow it under **System Settings > Privacy & Security**, or run `xattr -dr com.apple.quarantine /Applications/"AI Usage Bar.app"`. 

**Updates.** Once a day the app asks GitHub which release is the latest. This check cannot be turned off. To ask now, click **Check Now** beside the version at the bottom of the settings; it also brings back a version you skipped. When a newer one is out, the menu bar shows the update badge, a line above the panel's footer offers **Update to 1.3.0** (with the new version's number), and the button beside the version in the settings turns into the same button, with "A new version is available" under it. Both do the same thing, and the progress or the reason an install stopped shows in both places. **Skip** is only on the panel. On **Update** the app downloads the disk image, checks its signature, puts the new copy in place of the old one and opens it. A release without a signature file offers **Download** instead, which opens the release page; install that one the same way as above.

### Build from source

This needs Xcode 27.2 (Swift 6.4.2). The Command Line Tools alone cannot build it.

```sh
git clone https://github.com/ukkiee/ai-usage-bar
cd ai-usage-bar
scripts/bundle.sh                 # builds "AI Usage Bar.app" into ~/Applications
scripts/bundle.sh ~/some/folder   # or into another folder
```

`scripts/bundle.sh` builds a universal (arm64 + x86_64), ad-hoc signed app with today's [LiteLLM price table](https://github.com/BerriAI/litellm) bundled (the repository's copy if the download fails). The app lives in the menu bar with no Dock icon, and "launch at login" is on by default.

A build opens as is on the Mac that built it. To update, pull and run `scripts/bundle.sh` again.

## What you see

**Menu bar.** Each shown account's logo, optional one-letter badge, and share of its **weekly** limit left (`72%`).

- Green at 50% left or more, yellow from 25%, orange from 10%, red below 10%.
- Grey with `~` (`~72%`) when the last successful reading is more than 15 minutes old.
- Grey without `~` (`72%`) as soon as a login expires; the panel says which.
- `–` before the first reading, or for an account with no weekly limit.
- A small circle with an up arrow on the first logo's bottom right corner (the top right when that logo has a one-letter badge, on the app icon when no account is shown) while a newer version you have not skipped is out. It goes away once the new version runs.

**Usage panel** (click the item). Per account: name, login email, plan, and every limit (5-hour session, weekly, per-model weekly, Codex windows of other lengths) with the share left and reset time. Below: tokens and API-equivalent cost for today, 7 and 30 days (with a total row for two or more accounts), and a 30-day chart in dollars or tokens.

An expired login shows a warning at once. A failed connection or unreadable answer shows once the reading is more than 15 minutes old, or at once if there is no reading yet.

Shortcuts: ⌘R refresh, ⌘, settings, ⌘Q quit, Esc close.

**Settings** (gear or ⌘,):

- **Accounts**: drag ≡ to reorder, open an account's screen, add an account.
- **Display**: show share left (default) or used; reset times as countdown, clock time, or auto (default: the 5-hour session counts down, the rest show weekday and time); turn the token table, chart and emails on or off. Applies to every account. The colour always follows the share left.
- **General**: launch at login, "iCloud Sync" (off by default), "Codex Login Copies" (shown only while a key matters, see below), version.
- **Account screen**: name and badge, "Show", a switch per per-model weekly limit, "Receive login from other Macs" (Codex, while this Mac uses a key), "Sign In Again", "Remove Account".

**Refresh:** every 5 minutes (fixed), at launch, on wake, and when you press refresh. A hidden account is left out everywhere and its limits are not requested.

## Accounts

### How accounts are found

Every folder directly in your home named `.claude`, `.claude-<name>`, `.codex` or `.codex-<name>` (letters, digits, `-`, `_`) **that holds a login** is an account. A Claude login is its Keychain item or `.credentials.json`; a Codex login is the `tokens` in `auth.json`. Two paths to the same real folder count once. A folder with any other name can be added with **Settings → Add Account → Add Existing Folder…** if it holds a login.

`~/.claude` and `~/.codex` start with no badge. Other accounts start with the first letter after the prefix (`~/.claude-sub` gets "S"). Badges can be changed on the account screen.

**Copies.** Two accounts with the same refresh token are both marked as copies and never refreshed, since refreshing a backup would sign the real login out. The app remembers this by SHA-256 fingerprint, never the token, until the folder is signed in again.

### Adding an account

**Settings → Add Account**: pick Claude or Codex, pick a name (prefilled with the next free number), then "Continue" creates `~/.claude-<name>` or `~/.codex-<name>` and runs `claude auth login` or `codex login` in it.

- **Claude** ends on a page with a code: paste it into "Code". The code is never logged or saved.
- **Codex** gets the browser's answer by itself. "Sign In with Device Code" (`codex login --device-auth`) lets you enter a one-time code on another device within 15 minutes.

The login keeps running up to 15 minutes after the panel closes; the X cancels it. The new folder gets the same shared links (settings, skills, plugins and so on) as your first secondary account of that service, or a built-in list. Claude user MCP servers are not copied. If the login fails, the folder goes to the Trash, never deleted, and stays put when the app cannot tell it is safe to move.

### Signing back in

"Sign In Again" is on an expired account's warning line and its account screen. Nothing runs until you press "Sign In with Browser" or "Sign In with Device Code", because `codex login` clears the folder's login as soon as it starts.

### Removing an account

"Remove Account" is on every account but the two defaults, and asks first; the card says in one line what will happen. "Remove" signs the folder out with `claude auth logout` or `codex logout`, checks that no login is left, moves the folder to the Trash, and forgets the account. The folder is never deleted: put back from the Trash, it is signed out. The account's tokens leave the token table and chart at once.

- **Folders that stay.** A linked folder, one outside your home, or one holding a default account's folder or the app's state never goes to the Trash. It is signed out and stays where it is.
- **Copies are not signed out**, since signing one out can end the other account's login too (`codex logout` tries to revoke the token on the server). The folder goes to the Trash, or stays when it may not be moved, with its login still valid. An account the app cannot confirm is not a copy is treated as one, for example while it cannot read another login of the same service; the card then says it will not sign out.
- **A failed sign-out changes nothing.** No CLI found, the CLI still running after 30 seconds, an exit code other than 0, or a login still there afterwards: the card shows "Couldn't sign out" and offers "Remove Without Signing Out". That moves the folder to the Trash with its login left as it is (a Claude Keychain item stays) and asks nothing more.
- **Token refreshes wait.** No token refresh starts for the account while it is removed. One already running is waited for until the latest it could still stop, plus two seconds; past that the sign-out fails as above.
- **Signed out but not moved.** If the Trash fails after a sign-out, the app says so ("Signed out, but couldn't move it to the Trash") and still forgets the account. The folder stays, with no login, so it is not listed again.
- **Leftover logins are cleared.** A Claude login can be left in the Keychain with no folder, by an account removed with an older version, removed without signing out, or removed as a copy. A new Claude account under that name signs it out first ("Clearing the previous login…"). If that fails, the login does not start ("Couldn't clear the previous login"), and the folder the sign-out made goes to the Trash if no login file is in it.

## Reset credits

The app only **shows** reset credits, never spends them. Each account ends with a "Reset credits" line and a chip, "N available", dimmed when none are left. Click it for each credit's kind and expiry.

- **Codex:** the count comes with the usage answer. The list is read from `GET https://chatgpt.com/backend-api/wham/rate-limit-reset-credits` at the first refresh and once an hour after that, and when opened, and kept for 15 minutes.
- **Claude:** the count and list come from `GET https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1`, at most once an hour per account. No line is shown until a read of the count works; a later read that fails keeps the last count and list.

**Colors show how soon credits expire,** in the four usage colors: red under 3 days, orange under 7, yellow under 14, green at 14 days or more or with no expiry. The chip takes the color of the account's soonest-expiring credit, and each row's number circle takes its own credit's color.

**Claude's credits are asked for with a Claude Code User-Agent**, `claude-cli/<installed claude version> (external, cli)`. Whether this is allowed by the terms of service has not been checked.

## Several Macs

"iCloud Sync" (settings, General) adds the tokens, API-equivalent cost and chart of your other Macs through iCloud Drive. Limits need nothing: they come from the provider's server and are the same on every Mac. It is **off by default**, and while off the app never touches iCloud Drive. Turn it on on each Mac you want added. Design: [ADR 0005](docs/adr/0005-mac-totals-through-icloud-drive.md).

- **macOS asks for iCloud Drive access** when you turn it on. Allow it: reports say a denial may not be undone in System Settings. Each new build may ask again, since the app is ad-hoc signed.
- **One file per Mac:** `iCloud Drive/AI Usage Bar/<mac id>.json`, written only by that Mac, read by the others. It holds token counts by day, login and model for 31 days, the Mac's computer name, app version and whether it is a laptop, and account names. No credential, email, prompt or path; a login is a SHA-256 of its user and organization ids.
- **Codex login fingerprints:** a Mac with a Codex account also writes `iCloud Drive/AI Usage Bar/codex-logins/<mac id>.json`: for each Codex login, one-way SHA-256 hashes of its refresh token now and before, and when its access token expires. No token. This is how a login copied to another Mac is seen (next section). The login itself goes to iCloud Drive only encrypted, between Macs that hold the same key.
- **Accounts match by login,** not email: Claude's account and organization ids in `.claude.json`, Codex's user and workspace ids in its `auth.json` id token. A personal and a team login under one email stay apart. A login found only on another Mac gets its own row, with that Mac's name under it.
- **Values are as old as the other Mac's last write.** A Mac writes when its counts change, and at least hourly. A line under the chart names each Mac and how long ago it wrote (a MacBook Air 4 minutes ago, for example). Settings lists every Mac with its app version and when it last wrote. A Mac that is off keeps its last values.
- **Files iCloud has not downloaded** ("Optimize Mac Storage") are not read; the app asks iCloud for them and keeps that Mac's last values meanwhile. That Mac shows as "Syncing" (one never read yet as "Another Mac"), and the app checks again every 10 seconds instead of waiting for the next refresh. A file still not there 15 minutes after it was first asked for shows as a warning, "Sync delayed".
- **Turning it off deletes this Mac's files,** so the other Macs drop it.

### Sharing one Codex login between Macs

Copying `auth.json` to another Mac makes both Macs hold one refresh token. Codex spends it on every renewal, so the Mac that renews second presents a spent token and the server can end the login for both. With "iCloud Sync" on, the app sees such a copy by itself: the Codex account's screen names the other Mac and warns of the risk, removing the account skips `codex logout`, and neither Mac renews the login early. Settings, General, then shows **"Codex Login Copies"** under "iCloud Sync", naming the other Mac. Put the same key on both Macs there and the copy is kept in step: the Mac that renews hands the new login to the other. **Making or pasting a key is what allows this**; without one, only fingerprints go to iCloud Drive. The block shows only while another Mac holds one of this Mac's Codex logins, this Mac uses a key, or a key file is left from before. Design: [ADR 0006](docs/adr/0006-codex-login-sync-through-icloud-drive.md), [ADR 0010](docs/adr/0010-a-key-put-in-is-the-consent-to-pass-codex-logins.md).

1. On the Mac where you run `codex login`, press "Make New Key". The key goes to the clipboard.
2. On the other Mac, copy the key there and press "Use Pasted Key". Then open the Codex account's screen and turn on "Receive login from other Macs".

- **The Mac where you sign in renews at 5 days left,** and the other Mac takes the new login within a round or two of iCloud bringing it. A receiving Mac renews by itself only from 2 days left, when the other Mac has not (it is off). Several receiving Macs take 12-hour turns in a fixed order, so only one of them renews. Early renewal waits for an hour of rounds after a launch or a sleep, so a Mac never acts on old files.
- **No early renewal while a Mac with another key, or none, holds the login.** It could not open the new login, so the copies renew at Codex's 5 minutes, as without login sharing. Settings names that Mac.
- **A Mac behind never renews.** Its token is spent; it waits for the new login, and its account screen says so. Without the key it cannot take it: the screen says by when it must be taken before Codex there presents the spent token.
- **"Remove Key"** asks first, deletes this Mac's key and writes this Mac's file again with the fingerprints alone. A key file left from before is not used, or even read, until you press "Use This Key", which starts passing logins with it, encrypted.
- **A device without the app (a Linux server, say) can't be protected.** Its Codex renews the copy on its own and spends the token the Macs hold. There, rename `auth.json` first, then sign in separately with `codex login` (it revokes the login it finds in the folder).
- **The login is in iCloud Drive only while another Mac is behind on it,** encrypted with the key (AES-GCM). The key never goes to iCloud Drive: it stays in the app's state folder, mode 0600. `iCloud Drive/AI Usage Bar/codex-logins/<mac id>.json` otherwise holds SHA-256 fingerprints of the refresh tokens, not the tokens.
- **No sign-out revokes a shared login,** key or not: removing it skips `codex logout`, and "Sign In Again" moves `auth.json` aside to `auth.json.before-login` before `codex login` (which revokes the login it finds).
- **Set only one Mac as the source.** Two source Macs can renew in the same window and split the login; then sign in on one and copy `auth.json` again.

## Credentials and safety

**Claude logins are read, never written.** The app reads the Keychain item with `/usr/bin/security` and `<home>/.credentials.json`, using whichever expires later. Writing the Keychain from another program can lock Claude Code out, and refresh tokens rotate, so refreshing without writing back would sign Claude Code out.

**Expired Claude logins are refreshed by Claude Code itself.** On an expired token or a 401, the app runs `claude --safe-mode` on a pseudo-terminal in an empty folder of its own and types `/status`. Claude Code refreshes its token on start, and the app reads it back.

- At most once per account every 30 minutes. No prompt is sent, so it spends no tokens.
- Claude Code is stopped 2 seconds after the new token reads back, or after 40 seconds.
- Never for a copy or a hidden account, and not when `claude` cannot be found (in `~/.local/bin`, `PATH`, `/opt/homebrew/bin`, `/usr/local/bin`). The account then shows "Login expired" with a sign-back-in button.

**Codex logins are refreshed by the app** when the access token has 300 seconds or less left. Just before saving, it reads `auth.json` again and keeps Codex's own token if it changed meanwhile. It replaces the file atomically and changes only the refreshed tokens and `last_refresh`. A spent refresh token is never sent again: one whose rotation the app could not save, or one the server refused with HTTP 401 (expired, already used or revoked). That account then shows an expired login until `codex login` replaces the token. A request that got no usable answer otherwise (a network error, another status) is tried again next round.

**Removing an account signs it out through its CLI.** The app runs `claude auth logout` or `codex logout` with `CLAUDE_CONFIG_DIR` or `CODEX_HOME` set to the account's folder exactly as written, without a pseudo-terminal, and stops it after 30 seconds. The CLI deletes its own login; the app still writes or deletes no credential itself. Both CLIs exit 0 even when nothing was signed in, so a sign-out counts only when the usual read-only check then finds no login: for Claude no Keychain item under that path and no token in `.credentials.json`, for Codex no `tokens` in `auth.json`. A Keychain or login file that cannot be read counts as a failure. Why the app signs in and out only through the CLIs: [ADR 0004](docs/adr/0004-provider-cli-signs-in-and-out.md).

**Writes to account folders** are only that Codex refresh, a Codex login taken from another Mac that holds the same key, the folders and links a new-account login creates, and the Trash moves above; the CLIs the app runs to sign in or out write their own files. Everything else lives in `~/Library/Application Support/AI Usage Bar/`, plus this Mac's files in iCloud Drive while "iCloud Sync" is on. Tokens go only to each provider's own endpoints, and, encrypted with a key that stays on your Macs, to iCloud Drive while a Mac with the key hands a login to a Mac behind on it.

**The update check sends nothing about you.** Once a day, after a refresh round, the app requests `https://api.github.com/repos/ukkiee/ai-usage-bar/releases/latest` with no cookies or cache, a `User-Agent` of only the app's name and version, and an empty `Accept-Language`. It reads at most 256 KiB and gives up after 15 seconds. After a failure it waits an hour, then a day, or as long as GitHub asks. There is no setting to stop this request. **Check Now** sends the same request at once, except while GitHub's wait lasts.

**Installing starts only when you press Update**, and runs in this order. Why the signature is what it trusts: [ADR 0009](docs/adr/0009-install-trusts-a-release-signature.md).

1. The app must be a `.app` that macOS did not move to a temporary location (App Translocation), and both it and its folder must be writable.
2. It downloads the disk image and its `.sig` from this repository's release, and checks their sizes, the sha256 digests GitHub lists, and the Ed25519 signature against the public key built into the app.
3. It mounts the disk image read-only and hidden, and checks the "AI Usage Bar.app" inside: its bundle ID, a version equal to the release's and newer than the running one, and `codesign --verify --deep --strict`. It copies it into a `.ai-usage-bar-update.*` folder next to the installed app and detaches the image.
4. It quits. A `/bin/sh` script waits up to 20 seconds for it to end (changing nothing if it doesn't), moves the old app aside, puts the new one in its place (putting the old one back if that fails), opens it, and removes the folder with the old copy.

It does not start while an account sign-in or removal is running, and waits up to a minute for a refresh to finish before quitting. If the next launch finds the old version still there, the panel says the install did not happen and offers the release page.

## Where the numbers come from

**Limits** come from each provider's undocumented usage endpoint. It is a metadata `GET`, not a model request, and costs no tokens.

- Claude: `GET https://api.anthropic.com/api/oauth/usage`
- Codex: `GET https://chatgpt.com/backend-api/wham/usage`

**Tokens** are counted locally from the session logs the CLIs write on this Mac. Days are local calendar days: today since midnight, 7 and 30 days including today.

- Claude: `<home>/projects/**/*.jsonl`, split between accounts that share one log folder by each home's `history.jsonl`.
- Codex: `<home>/sessions/**/rollout-*.jsonl` and `archived_sessions`.

**API-equivalent cost** prices the tokens with the [LiteLLM price table](https://github.com/BerriAI/litellm), **never what a subscription bills**. The first launch uses the bundled copy; after that the table is downloaded again once it is more than 24 hours old (an hour after a failed download). Tokens of a model with no exact price are left out, and that cost ends in `+`.

## Known limits

- **Unofficial endpoints.** Limits and reset credits come from private endpoints that can change or be blocked.
- **This Mac only, unless "iCloud Sync" is on.** Then each Mac counts days in its own time zone, and a Mac moved with Migration Assistant is counted twice for up to 31 days (the new Mac reads the copied logs while the old Mac's file stays).
- **Untested platforms.** Glass is used on macOS 26 and later, with a translucent fallback below that has not been checked on macOS 14–25. The Intel (x86_64) build has not been run on an Intel Mac.
- **No keyring or API-key Codex logins.** Codex set to keep its login in the system keyring, or logged in with `OPENAI_API_KEY`, is not found.
- **Open sessions lose their login.** A Claude Code or Codex session still running in a removed account's folder is signed out with it.
- **A copy's login stays valid.** A removed copy is not signed out, so its token stays valid in the Trash or the Keychain. A new Claude account under the same name clears the Keychain one.
- **Folders that stay can't be added back at once.** A folder kept out of the Trash is left signed out, and "Add Existing Folder…" refuses it until you sign in there with the CLI.
- **Shared Codex settings.** With an Amazon Bedrock setting, `codex logout` edits the account's `config.toml`. If that file is a shared link, other Codex accounts' settings change too.
- **Removal with the panel closed.** A removal goes on to the end if the panel closes, but its result line is not shown (it is logged).
- **Settings that fail to save.** If saving fails after the folder went to the Trash, the card shows "Couldn't save settings", and the old name and badge may stay with a new account made under the same name.
- **A removed account's shared logs move.** Its sessions in a log folder shared with another account now count for the account that owns that folder (usually `~/.claude`).
- **Copies across a restart.** If the app cannot write its state folder when it finds a copy, and quits before it can, it may refresh that copy's old token after a restart.
- **Permissions after an update.** The app is ad-hoc signed, so macOS may ask again for permissions it gave the old copy after **Update** replaced it. This has not been confirmed either way.
- **Update needs a writable app folder.** An app that cannot be replaced where it runs (opened from the disk image or a translocated copy, or in a folder you cannot write) stops with a line saying why; install that release by hand.
- **A full menu bar** can hide the item.

## Development

```sh
swift test                                # unit tests (UsageCore)
swift run render-states <folder> [--language ko|en]   # draws every panel and menu-bar state as PNGs, dark and light (Korean by default)
swift scripts/render-icon.swift assets    # redraws assets/icon.png and assets/AppIcon.icns
```

The package is laid out as ports and adapters ([ADR 0007](docs/adr/0007-ports-and-adapters.md)). Each item below is a SwiftPM target.

- `UsageCore`: the logic, in `Domain`, `Application`, `Ports` and `Presentation` folders. It never calls the OS itself and reaches the outside only through the protocols in `Ports`.
- `UsageAdapters`: the real implementations of those ports: network, Keychain, processes, pseudo-terminals, files and iCloud Drive. Only the app and the tests link it.
- `AIUsageBar`: the app. AppKit for the menu-bar item, SwiftUI for the panel, and `main.swift`, where the ports are wired to their adapters.
- `render-states`: a development tool that draws the screen states as PNGs with made-up `@example.com` accounts, including [`assets/preview.png`](assets/preview.png) (the `01-normal-four` dark state in English; [`assets/preview.ko.png`](assets/preview.ko.png) is the Korean one).
- `UsageCoreTests`: runs the core under `swift test` against a fake `Environment`. `ArchitectureGuardTests` fails when core code calls the OS directly.
- Design records are in [`docs/adr`](docs/adr), and the words the code uses are in [GLOSSARY.md](GLOSSARY.md).

### Releasing

**A release is built and signed on the Mac that holds the private key, in one run.** CI builds no disk image: `tag-tests.yml` only runs the tests on a `v*` tag. Commit, tag and push, then run the script from a clean checkout of the tag:

```sh
git tag v<version> && git push origin v<version>
scripts/release.sh <version> <private-key-file>
```

`scripts/release.sh` stops before uploading anything when a check fails:

1. The work tree is clean (no changes, no untracked files), and HEAD is the commit of `v<version>` both here and on `origin`.
2. It builds the app with `scripts/bundle.sh` and makes `AI-Usage-Bar-v<version>.dmg` in a temporary folder.
3. `scripts/release-sign.swift` signs it and checks the signature the way the app does.
4. `gh release create --verify-tag` publishes the disk image and its `.sig`. An existing release is never replaced.

**Sign only a disk image you built yourself, never one downloaded from a release or built by CI.** The signature is what **Update** trusts. Anyone who can change a release's files or the CI workflow could swap those bytes, and signing them would vouch for the swap ([ADR 0009](docs/adr/0009-install-trusts-a-release-signature.md)). `sign` refuses a key that does not pair with the public key in `Sources/UsageCore/Application/Updates/UpdatePackage.swift` and writes nothing. A release without a `.sig` still works: the app offers **Download** (the release page) instead of **Update**.
