# AI Usage Bar

**English** | [한국어](README.ko.md)

A native macOS menu-bar app that shows how much of each **Claude Code** and **Codex** account's rate limit is left, how many tokens each account spent, and what those tokens would cost at API prices. It finds your accounts on its own and reuses the logins already on your Mac.

<p>
  <img src="assets/icon.png" alt="AI Usage Bar icon" width="96">
</p>

<img src="assets/preview.png" alt="Usage panel with four example accounts" width="428">

The interface is in Korean only.

**Contents:** [Install](#install) · [What you see](#what-you-see) · [Accounts](#accounts) · [Reset credits](#reset-credits) · [Credentials and safety](#credentials-and-safety) · [Where the numbers come from](#where-the-numbers-come-from) · [Known limits](#known-limits) · [Development](#development) · [License](#license)

## Install

You need:

- macOS 14 or later.
- Xcode 27.2 (Swift 6.4.2). The Command Line Tools alone cannot build it ([ADR 0003](docs/adr/0003-swift-not-rust.md)).
- The `claude` or `codex` CLI on this Mac. The app signs accounts in, and back in, through these CLIs.

Then:

```sh
git clone https://github.com/ukkiee/ai-usage-bar
cd ai-usage-bar
scripts/bundle.sh                 # builds "AI Usage Bar.app" into ~/Applications
scripts/bundle.sh ~/some/folder   # or into another folder
```

`scripts/bundle.sh` builds a universal (arm64 + x86_64), ad-hoc signed app. It downloads today's [LiteLLM price table](https://github.com/BerriAI/litellm) to bundle with the app, and uses the copy in this repository when that download fails.

Open the app from the folder it was written to. It has no Dock icon; it lives in the menu bar. "Launch at login" is on by default. Opening it again while it runs does nothing: the new copy quits at once.

**The app is not notarized.** On the Mac that built it, it opens as is. If you copy it to another Mac, Gatekeeper blocks the first launch; allow it under **System Settings > Privacy & Security**. There is no auto-update: pull and run `scripts/bundle.sh` again.

## What you see

**Menu-bar item.** Every shown account sits side by side: its provider logo, an optional one-letter badge, and the share of its **weekly** limit left (`72%`).

- Green at 50% left or more, yellow from 25%, orange from 10%, red below 10%.
- Grey with a `~` (`~72%`) when the last successful reading is more than 15 minutes old.
- `–` before the first reading, and for an account with no weekly limit.

**Usage panel** (click the item). For each account: its name, login email and plan, then every limit (5-hour session, weekly, per-model weekly, Codex windows of other lengths) with the share left and when it resets. Below the accounts:

- tokens and API-equivalent cost for today, 7 days and 30 days, with a total row when two or more accounts are shown;
- a 30-day bar chart, in dollars or tokens.

A warning line appears at once when a login has expired. A failed connection, or an answer the app cannot read, shows once the reading is more than 15 minutes old, or at once for an account with no reading yet.

Shortcuts while the panel is open: ⌘R refresh, ⌘, settings, ⌘Q quit, Esc close. A click outside the panel, or on the item again, closes it.

**Settings** live inside the panel: the gear or ⌘, slides them in, "‹" goes back.

- **계정** (accounts): reorder accounts by dragging the ≡ handle, open an account's screen, or add one.
- **표시** (display): show the share left (default) or used; show reset times as a countdown, a clock time, or both (auto, the default: the 5-hour session counts down, the rest show weekday and time); turn the token table, the chart and the account emails on or off. These apply to every account. The colour always follows the share left.
- **일반** (general): launch at login, and the version. The refresh interval is fixed at 5 minutes.
- **An account's screen**: its name and badge, a "보이기" (show) switch, a switch for each per-model weekly limit, "다시 로그인" (sign back in) for an expired login, and "계정 제거" (remove account).

**When it refreshes:** every 5 minutes, right after launch, right after the Mac wakes, and when you press refresh. A hidden account is left out of the menu bar, the panel, the totals and the chart, and its limits are not requested at all.

## Accounts

### How accounts are found

Every folder directly in your home named `.claude`, `.claude-<name>`, `.codex` or `.codex-<name>` (letters, digits, `-`, `_`) **that holds a login** is an account.

- A Claude login is its Keychain item or `.credentials.json`. A Codex login is the `tokens` in `auth.json`.
- Folders without a login are skipped.
- Two paths to the same real folder count once.
- `~/.claude` and `~/.codex` are the default accounts and start with no badge. Any other account starts with the first letter after its prefix (`~/.claude-sub` gets "S"). You can change or clear any badge on the account's screen.

A folder with any other name can be added with **설정 → 계정 추가 → 기존 폴더 추가…** (add existing folder), as long as it already holds a login.

**Copies of one login.** If two accounts hold the same refresh token, both are marked as copies. The app never refreshes a copy, since refreshing a backup copy would sign the real login out. It remembers that login by its SHA-256 fingerprint, never the token itself, so the folder stays a copy until you sign it in again.

### Adding an account

**설정 → 계정 추가** (add account) goes service, then name, then login:

1. Pick Claude or Codex.
2. Pick a name. The field starts with the next free number.
3. "계속" (continue) creates `~/.claude-<name>` or `~/.codex-<name>` and runs `claude auth login` or `codex login` in it.

The login screen has "링크 복사" (copy link) and "브라우저 열기" (open browser) for the link the CLI prints.

- **Claude** ends on a page with a code: paste it into the "코드" field. The code is never logged or saved.
- **Codex** gets the browser's answer by itself. It also offers "기기 코드로 로그인" (`codex login --device-auth`): open the address on another device and enter the one-time code there within 15 minutes.

The login keeps running when the panel closes, up to 15 minutes. The X cancels it.

The new folder gets the same shared links (settings, skills, plugins and so on) as your first secondary account of that service, or a built-in list when there is none. Claude user MCP servers are not copied and must be registered again.

If a new-account login ends without a login, the folder it made goes to the Trash, where you can put it back. The app deletes nothing in this flow, and keeps the folder whenever it cannot tell it is safe to move.

### Signing back in

"다시 로그인" (sign back in) appears on an expired account's warning line and on its account screen. It opens the same login screen for that account's folder.

Nothing runs until you press "브라우저로 로그인" (log in with browser) or, for Codex, "기기 코드로 로그인", because `codex login` clears the folder's login as soon as it starts. The account is read again as soon as the login finishes.

### Removing an account

"계정 제거" is on every account but the two defaults. It asks first.

- **Left as is:** the folder and its login stay, and the app forgets the account, even after a restart. Adding the folder again brings it back.
- **"폴더도 휴지통으로 옮기기" ticked** (also move the folder to the Trash): the folder goes to the Trash first, and if that fails nothing changes. A linked folder, a default account's folder and anything outside your home never go to the Trash.

A Claude login stays in the Keychain either way.

## Reset credits

The app only **shows** reset credits. It never spends them.

Each Claude and Codex account ends its limits with a "한도 재설정" (limit reset) line and a chip, "N회 사용 가능" (N available) or a dimmed "0회". Click the chip to see the list: each credit's kind, its expiry, and the time left until it expires.

- **Codex:** the count comes with the usage answer. The list is read from `GET https://chatgpt.com/backend-api/wham/rate-limit-reset-credits` when you open it, and kept for 15 minutes.
- **Claude:** the count and list come from `GET https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1`, read at most once an hour per account. While the count is unknown, Claude shows no line rather than a guessed 0.

**Claude's credits are asked for with a Claude Code User-Agent**, `claude-cli/<installed claude version> (external, cli)`. These endpoints are private: they may be blocked or change, and whether this use is allowed by the terms of service has not been checked.

## Credentials and safety

**Claude logins are read, never written** ([ADR 0001](docs/adr/0001-claude-credentials-read-only.md)). The app reads the Keychain item with Apple's `/usr/bin/security` tool and also reads `<home>/.credentials.json`, using whichever expires later. Writing the Keychain from another program can lock Claude Code out of its own login, and refresh tokens rotate, so refreshing without writing back would sign Claude Code out.

**An expired Claude login is refreshed by Claude Code itself** ([ADR 0002](docs/adr/0002-delegated-refresh.md)). When a token has expired, or the usage request is refused with 401, the app starts `claude --safe-mode` on a pseudo-terminal in an empty folder of its own and types `/status`. Claude Code refreshes its token as it does on every start, and the app reads it back.

- At most once per account every 30 minutes.
- No prompt is sent, so it spends no tokens.
- Claude Code is stopped 2 seconds after the new token reads back, or after 40 seconds.
- Never for a copy or a hidden account, and not when `claude` cannot be found (in `~/.local/bin`, `PATH`, `/opt/homebrew/bin`, `/usr/local/bin`). Then the account shows "로그인 만료" (login expired) with a sign-back-in button.

**Codex logins are refreshed by the app** when the access token has 300 seconds or less left, the same way Codex does. Just before saving, the app reads `auth.json` again and keeps Codex's own token if it changed meanwhile. It replaces the file atomically and changes only the refreshed tokens and `last_refresh`. A refresh token already sent is never sent again.

**What it writes in your account folders:** only that Codex `auth.json` refresh, the folders and links a new-account login creates, and moves to the Trash described above. Everything else lives in `~/Library/Application Support/AI Usage Bar/`.

**Where tokens go:** only to each provider's own endpoints, listed below.

## Where the numbers come from

**Limits** come from each provider's usage endpoint. It is a metadata `GET`, not a model request, and costs no tokens.

- Claude: `GET https://api.anthropic.com/api/oauth/usage`
- Codex: `GET https://chatgpt.com/backend-api/wham/usage`

These endpoints are undocumented and can change without notice.

**Tokens** come from the session logs the CLIs write on this Mac, read locally. Usage from another machine is not counted.

- Claude: `<home>/projects/**/*.jsonl`, split between accounts that share one log folder by each home's `history.jsonl`.
- Codex: `<home>/sessions/**/rollout-*.jsonl` and `archived_sessions`.
- Days are local calendar days: today since midnight, 7 and 30 days including today.

**API-equivalent cost** is the tokens priced with the [LiteLLM price table](https://github.com/BerriAI/litellm). It is what the tokens would cost at public API prices, **never what a subscription bills**.

- The first launch uses the copy bundled at build time. After that the app downloads the table again once its copy is more than 24 hours old (an hour after a failed download).
- Tokens of a model the table has no exact price for are left out of the cost, and that cost ends in `+`.

## Known limits

- **Korean only.** Every word on screen is Korean.
- **Not notarized.** The app is ad-hoc signed, so Gatekeeper blocks it on any Mac but the one that built it until you allow it under System Settings > Privacy & Security. There is no auto-update.
- **macOS 14 or later.** Glass is used on macOS 26 and later, with a translucent fallback below. The bundle includes Intel (x86_64), but it has not been run on an Intel Mac, and the fallback has not been checked on macOS 14–25.
- **Unofficial endpoints.** Limits and reset credits come from private endpoints that can change or be blocked.
- **This Mac only.** Tokens spent on another machine are not counted.
- **No keyring Codex logins.** Codex set to keep its login in the system keyring instead of `auth.json` is not found. API-key logins (`OPENAI_API_KEY`) are not supported either.
- **Reusing a removed Claude account's name.** Removing a Claude account leaves its login in the Keychain. Adding a new account under the same name later is refused with "이미 로그인된 폴더예요", and the folder it made stays and shows up again as the old account. Use another name.
- **A full menu bar** can hide the item; the app does nothing about it.
- **Copies across a restart.** If the app cannot write its state folder when it finds a copy, and quits before it can, it may refresh that copy's old token after a restart.

Not confirmed on real use yet:

- A new account's Claude browser login completing on the app's pseudo-terminal. Signing back in with `claude auth login` and `codex login`, and `codex login --device-auth`, have been.
- Turning "launch at login" off removing the login item, and the app starting at the next login. Registration itself works for the ad-hoc signed app.
- A delegated Claude refresh on a token that expired on its own.
- How fast later refreshes are. The first reading took about 45 to 55 seconds on a real set of logs.
- Price multipliers for `fast` and `us` requests (no such log lines seen yet).
- Whether Codex's reset credit list answers without the `OpenAI-Beta` and `originator` headers the app sends.
- VoiceOver names of buttons, rows and the ≡ handle, by ear.

## Development

```sh
swift test                                # unit tests (UsageCore)
swift run render-states <folder>          # draws every panel and menu-bar state as PNGs, dark and light
swift scripts/render-icon.swift assets    # redraws assets/icon.png and assets/AppIcon.icns
```

- `Sources/UsageCore` holds the logic and has no AppKit: everything outside the process comes in through `Environment`, so it runs under `swift test` with fakes.
- `Sources/AIUsageBar` is the app: AppKit for the menu-bar item, SwiftUI for the panel.
- `Sources/render-states` draws the states with made-up `@example.com` accounts. [`assets/preview.png`](assets/preview.png) comes from it.
- Design records are in [`docs/adr`](docs/adr), and the words the code uses are in [GLOSSARY.md](GLOSSARY.md).

## License

[MIT](LICENSE). The provider logos come from [OpenUsage](https://github.com/robinebers/openusage) (MIT); see [`Sources/AIUsageBar/Resources/Logos/NOTICE`](Sources/AIUsageBar/Resources/Logos/NOTICE). The usage endpoints and OAuth details were learned from OpenUsage too.

*Unofficial. Not affiliated with or endorsed by Anthropic or OpenAI.*
