# AI Usage Bar

**English** | [한국어](README.ko.md)

A native macOS menu-bar app that shows, for each **Claude Code** and **Codex** account, how much of the rate limit is left, how many tokens were spent, and what they would cost at API prices. It finds accounts on its own and reuses the logins already on your Mac. The interface is Korean only.

<p>
  <img src="assets/icon.png" alt="AI Usage Bar icon" width="96">
</p>

<img src="assets/preview.png" alt="Usage panel with four example accounts" width="428">

**Contents:** [Install](#install) · [What you see](#what-you-see) · [Accounts](#accounts) · [Reset credits](#reset-credits) · [Credentials and safety](#credentials-and-safety) · [Where the numbers come from](#where-the-numbers-come-from) · [Known limits](#known-limits) · [Development](#development)

## Install

You need:

- macOS 14 or later.
- Xcode 27.2 (Swift 6.4.2). The Command Line Tools alone cannot build it.
- The `claude` or `codex` CLI. The app signs accounts in through it.

```sh
git clone https://github.com/ukkiee/ai-usage-bar
cd ai-usage-bar
scripts/bundle.sh                 # builds "AI Usage Bar.app" into ~/Applications
scripts/bundle.sh ~/some/folder   # or into another folder
```

`scripts/bundle.sh` builds a universal (arm64 + x86_64), ad-hoc signed app with today's [LiteLLM price table](https://github.com/BerriAI/litellm) bundled (the repository's copy if the download fails). The app lives in the menu bar with no Dock icon, and "launch at login" is on by default.

**Not notarized.** It opens as is on the Mac that built it. On another Mac, allow it under **System Settings > Privacy & Security**. There is no auto-update: pull and run `scripts/bundle.sh` again.

## What you see

**Menu bar.** Each shown account's logo, optional one-letter badge, and share of its **weekly** limit left (`72%`).

- Green at 50% left or more, yellow from 25%, orange from 10%, red below 10%.
- Grey with `~` (`~72%`) when the last successful reading is more than 15 minutes old.
- `–` before the first reading, or for an account with no weekly limit.

**Usage panel** (click the item). Per account: name, login email, plan, and every limit (5-hour session, weekly, per-model weekly, Codex windows of other lengths) with the share left and reset time. Below: tokens and API-equivalent cost for today, 7 and 30 days (with a total row for two or more accounts), and a 30-day chart in dollars or tokens.

An expired login shows a warning at once. A failed connection or unreadable answer shows once the reading is more than 15 minutes old, or at once if there is no reading yet.

Shortcuts: ⌘R refresh, ⌘, settings, ⌘Q quit, Esc close.

**Settings** (gear or ⌘,):

- **계정** (accounts): drag ≡ to reorder, open an account's screen, add an account.
- **표시** (display): show share left (default) or used; reset times as countdown, clock time, or auto (default: the 5-hour session counts down, the rest show weekday and time); turn the token table, chart and emails on or off. Applies to every account. The colour always follows the share left.
- **일반** (general): launch at login, version.
- **Account screen**: name and badge, "보이기" (show), a switch per per-model weekly limit, "다시 로그인" (sign back in), "계정 제거" (remove account).

**Refresh:** every 5 minutes (fixed), at launch, on wake, and when you press refresh. A hidden account is left out everywhere and its limits are not requested.

## Accounts

### How accounts are found

Every folder directly in your home named `.claude`, `.claude-<name>`, `.codex` or `.codex-<name>` (letters, digits, `-`, `_`) **that holds a login** is an account. A Claude login is its Keychain item or `.credentials.json`; a Codex login is the `tokens` in `auth.json`. Two paths to the same real folder count once. A folder with any other name can be added with **설정 → 계정 추가 → 기존 폴더 추가…** (add existing folder) if it holds a login.

`~/.claude` and `~/.codex` start with no badge. Other accounts start with the first letter after the prefix (`~/.claude-sub` gets "S"). Badges can be changed on the account screen.

**Copies.** Two accounts with the same refresh token are both marked as copies and never refreshed, since refreshing a backup would sign the real login out. The app remembers this by SHA-256 fingerprint, never the token, until the folder is signed in again.

### Adding an account

**설정 → 계정 추가** (add account): pick Claude or Codex, pick a name (prefilled with the next free number), then "계속" (continue) creates `~/.claude-<name>` or `~/.codex-<name>` and runs `claude auth login` or `codex login` in it.

- **Claude** ends on a page with a code: paste it into "코드". The code is never logged or saved.
- **Codex** gets the browser's answer by itself. "기기 코드로 로그인" (`codex login --device-auth`) lets you enter a one-time code on another device within 15 minutes.

The login keeps running up to 15 minutes after the panel closes; the X cancels it. The new folder gets the same shared links (settings, skills, plugins and so on) as your first secondary account of that service, or a built-in list. Claude user MCP servers are not copied. If the login fails, the folder goes to the Trash, never deleted, and stays put when the app cannot tell it is safe to move.

### Signing back in

"다시 로그인" (sign back in) is on an expired account's warning line and its account screen. Nothing runs until you press "브라우저로 로그인" (log in with browser) or "기기 코드로 로그인", because `codex login` clears the folder's login as soon as it starts.

### Removing an account

"계정 제거" is on every account but the two defaults, and asks first. By default the folder and login stay and the app forgets the account; adding the folder again brings it back. With "폴더도 휴지통으로 옮기기" (also move the folder to the Trash) ticked, the folder goes to the Trash first, and nothing changes if that fails. A linked folder, a default account's folder and anything outside your home never go to the Trash. A Claude login stays in the Keychain either way.

## Reset credits

The app only **shows** reset credits, never spends them. Each account ends with a "한도 재설정" (limit reset) line and a chip, "N회 사용 가능" (N available) or a dimmed "0회". Click it for each credit's kind and expiry.

- **Codex:** the count comes with the usage answer. The list is read from `GET https://chatgpt.com/backend-api/wham/rate-limit-reset-credits` at the first refresh and once an hour after that, and when opened, and kept for 15 minutes.
- **Claude:** the count and list come from `GET https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1`, at most once an hour per account. No line is shown while the count is unknown.

**Colors show how soon credits expire,** in the four usage colors: red under 3 days, orange under 7, yellow under 14, green at 14 days or more or with no expiry. The chip takes the color of the account's soonest-expiring credit, and each row's number circle takes its own credit's color.

**Claude's credits are asked for with a Claude Code User-Agent**, `claude-cli/<installed claude version> (external, cli)`. Whether this is allowed by the terms of service has not been checked.

## Credentials and safety

**Claude logins are read, never written.** The app reads the Keychain item with `/usr/bin/security` and `<home>/.credentials.json`, using whichever expires later. Writing the Keychain from another program can lock Claude Code out, and refresh tokens rotate, so refreshing without writing back would sign Claude Code out.

**Expired Claude logins are refreshed by Claude Code itself.** On an expired token or a 401, the app runs `claude --safe-mode` on a pseudo-terminal in an empty folder of its own and types `/status`. Claude Code refreshes its token on start, and the app reads it back.

- At most once per account every 30 minutes. No prompt is sent, so it spends no tokens.
- Claude Code is stopped 2 seconds after the new token reads back, or after 40 seconds.
- Never for a copy or a hidden account, and not when `claude` cannot be found (in `~/.local/bin`, `PATH`, `/opt/homebrew/bin`, `/usr/local/bin`). The account then shows "로그인 만료" (login expired) with a sign-back-in button.

**Codex logins are refreshed by the app** when the access token has 300 seconds or less left. Just before saving, it reads `auth.json` again and keeps Codex's own token if it changed meanwhile. It replaces the file atomically and changes only the refreshed tokens and `last_refresh`. A refresh token already sent is never sent again.

**Writes to account folders** are only that Codex refresh, the folders and links a new-account login creates, and the Trash moves above. Everything else lives in `~/Library/Application Support/AI Usage Bar/`. Tokens go only to each provider's own endpoints.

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
- **This Mac only.** Tokens spent on another machine are not counted.
- **Untested platforms.** Glass is used on macOS 26 and later, with a translucent fallback below that has not been checked on macOS 14–25. The Intel (x86_64) build has not been run on an Intel Mac.
- **No keyring or API-key Codex logins.** Codex set to keep its login in the system keyring, or logged in with `OPENAI_API_KEY`, is not found.
- **Reusing a removed Claude account's name.** Its login stays in the Keychain, so a new account under the same name is refused with "이미 로그인된 폴더예요", and the folder it made shows up as the old account. Use another name.
- **Copies across a restart.** If the app cannot write its state folder when it finds a copy, and quits before it can, it may refresh that copy's old token after a restart.
- **A full menu bar** can hide the item.

## Development

```sh
swift test                                # unit tests (UsageCore)
swift run render-states <folder>          # draws every panel and menu-bar state as PNGs, dark and light
swift scripts/render-icon.swift assets    # redraws assets/icon.png and assets/AppIcon.icns
```

- `Sources/UsageCore`: the logic, with no AppKit. Everything outside the process comes in through `Environment`, so it runs under `swift test` with fakes.
- `Sources/AIUsageBar`: the app. AppKit for the menu-bar item, SwiftUI for the panel.
- `Sources/render-states`: draws the states with made-up `@example.com` accounts, including [`assets/preview.png`](assets/preview.png).
- Design records are in [`docs/adr`](docs/adr), and the words the code uses are in [GLOSSARY.md](GLOSSARY.md).
