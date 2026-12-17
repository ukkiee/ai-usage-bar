# ai-usage-bar

Shows how much of each AI coding Provider's rate limit every Account has left, and how many tokens each Account has spent, from one macOS menu-bar item. The language below is what we use when talking about limits, readings, and what the user ends up looking at.

## Language

### Providers and their limits

**Provider**:
A service whose rate-limit usage this app tracks. Currently Claude Code and Codex.
_Avoid_: vendor, backend, service, source

**Account**:
One login to a **Provider**. Both Providers can hold several on one machine, one per home: a Codex home (`CODEX_HOME`) or a Claude Code config directory (`CLAUDE_CONFIG_DIR`). Each Account has its own credential and **Usage Reading**, and a name: its home folder's name without the leading dot (`claude-sub`), unless the user gave it another.
_Avoid_: profile, user, instance

**Default Account**:
The **Account** that lives in a **Provider**'s standard home (`~/.claude`, `~/.codex`). It starts with no **Account Badge**. Every other Account starts with one, unless its folder name has nothing after the Provider prefix (a `.codex-` folder added by hand).
_Avoid_: main account, primary

**Hidden Account**:
An **Account** the user chose to leave out of the **Menu-Bar Item**, the **Usage Panel**, its totals and the **Usage Chart**. Its limits are not requested and its credential is not refreshed; its login and email are still read and its **Token Usage** still counted.
_Avoid_: disabled account, muted

**Removed Account**:
An **Account** the user took off the list. Removing it signs its folder out through the **Provider**'s own CLI, moves the folder to the Trash, and forgets the Account (name, badge, hiding, place in the order). Its own **Token Usage** leaves the totals; what it logged in a folder shared with another **Account** counts for the Account that owns that folder. A folder that may not go to the Trash (such as a linked folder, one outside the home, or one holding a **Default Account**'s folder) is signed out and stays where it is, and the app does not find it again under any name until the user adds that folder back by hand or a new account's login succeeds in it. A copy of another **Account**'s login, or one the app cannot tell apart from a copy, is not signed out, since that could end the other's login too; its folder still goes to the Trash when it may. A sign-out that fails changes nothing, unless the user then removes the Account without signing out. A **Default Account** cannot be removed, only hidden.
_Avoid_: deleted account, uninstalled account

**Plan**:
The subscription tier that determines a **Provider**'s limits, e.g. "Ultra" (Claude), "Pro 100" (Codex).
_Avoid_: tier, subscription, subscriptionType

**Window**:
A rate-limit period, carrying how much of it has been used and the moment it resets. A **Provider** exposes several at once.
_Avoid_: limit, quota, bucket, period

**Session Window**:
The short rolling **Window**, five hours wide.
_Avoid_: 5h, hourly, current

**Weekly Window**:
The account-wide **Window**, seven days wide.
_Avoid_: 7d, long-term

**Model-Scoped Window**:
A seven-day **Window** that applies to one model only, e.g. Fable. A **Provider** may expose several, or none.
_Avoid_: per-model limit, scoped quota

**Reset**:
The moment a **Window**'s used share returns to zero. Distinct from refreshing a credential.
_Avoid_: refresh, rollover, expiry

**Reset Credit**:
An early **Reset** a **Provider** grants an **Account** to use when it chooses: Codex as single credits that refill every limit, Claude as grants that may hold several Resets and name the **Windows** they refill. Using one cannot be undone. The app only shows them, how many are left and each one's kind and expiry, and never uses one.
On screen: "Reset credits", counted as "N available", in English; "한도 재설정", counted as "N회", in Korean.
_Avoid_: limit reset, bonus reset, grant (alone)

**Delegated Refresh**:
Starting Claude Code briefly so it refreshes its own expired credential, which the app then reads back. The app never writes a Claude credential itself.
_Avoid_: touch, poke, wake-up

### Tokens

**Token Usage**:
The tokens an **Account** consumed over a period (today since local midnight, or the last 7 or 30 calendar days including today), counted from the session logs its **Provider**'s CLI writes on this machine. With **Mac Totals** on, the **Usage Panel** adds what every **Other Mac** counted for the same **Login Identity**.
_Avoid_: consumption, spend, usage (alone)

**API-Equivalent Cost**:
What a **Token Usage** would have cost at the **Provider**'s public API prices. Never what the user is billed: a **Plan** is a flat fee.
_Avoid_: cost, spend, bill, price

**Unpriced Model**:
A model the price table has no exact price for, or whose entry is damaged: a per-token price outside 0–1 dollars or a multiplier outside 0–100. Its tokens count toward **Token Usage** but not toward **API-Equivalent Cost**, so a cost that leaves one out is shown as a lower bound.
_Avoid_: unknown model, free model

### Several Macs

**Mac Totals**:
**Token Usage**, **API-Equivalent Cost** and the **Usage Chart** summed over this Mac and every **Other Mac**, through iCloud Drive (ADR 0005). Off until the user turns it on; while off, the app never touches iCloud Drive. Limits need no sum: a **Window** comes from the **Provider**'s server and is the same on every Mac.
On screen: "iCloud Sync" in English, "iCloud 동기화" in Korean, the word users know for it, though nothing is kept equal: each Mac adds the others' values to its own.
_Avoid_ (in code and docs): sync, cloud backup

**Mac Ledger**:
One Mac's **Token Usage** by day, **Login Identity** and model for the last 31 days, with that Mac's name, app version and kind (laptop or desktop), as a file in iCloud Drive that only that Mac writes. It holds no credential, token, email, prompt or path.
_Avoid_: sync file, shared ledger, export

**Other Mac**:
A Mac whose **Mac Ledger** this Mac reads, signed in to the same iCloud account with **Mac Totals** on. Its values are as old as its Mac Ledger's last write.
_Avoid_: remote, peer, device

**Login Sync**:
A Codex login copied between Macs kept in step through iCloud Drive (ADR 0006, ADR 0011). With **Mac Totals** on, each Mac publishes fingerprints of its Codex logins, so a copy on another Mac is seen and never signed out; once "Sync" ("동기화하기") is pressed on one of them (settings, "Codex Login Copies", "Codex 로그인 사본" in Korean), the Mac that renewed it hands the new login to the others, sealed with a **Token Key**. The consent is each login's own, by Login Identity: "Sync" turns on every login the Mac shares with another Mac, "Stop Syncing" turns off every login on. The press reaches every Mac that can check its **Consent Tag**: those at the same token as the Mac it was pressed on, or behind it, not those ahead. A Mac behind on it never renews it. Works only while **Mac Totals** is on.
_Avoid_: token sync, auth sync, sharing

**Token Key**:
The key a login is sealed with for a Mac behind on it, derived (HKDF-SHA256) from the refresh token that Mac still holds and the **Login Identity** (ADR 0011). Each Mac keeps the keys of its own past tokens on its disk; none goes to iCloud Drive.
_Avoid_: Login Sync Key, password, secret

**Consent Tag**:
An HMAC-SHA256 of "Sync" or "Stop Syncing" and when it was pressed, made with a key derived from a **Token Key**, one for each token of the login a Mac keeps the key of (ADR 0011). Another Mac takes the press only with a tag for the token it holds now, and only for the login that token is of.
_Avoid_: signature, consent key

**Login Identity**:
What makes **Accounts** on two Macs the same login: the **Provider**, the Provider's user id, and the organization or workspace the login belongs to, read from the local login files. Not the email, since one email can hold a personal and a team login with separate **Plans**. Distinct from the Account id, which is the home folder.
_Avoid_: account identity, account id, email, user

### What we record and show

**Usage Reading**:
A provider-neutral record of every **Window** for one **Account** at one moment. The thing we persist; everything the user sees about limits is derived from it.
_Avoid_: snapshot, usage data, metrics, state

**Stale Reading**:
A **Usage Reading** we could not replace in time, because the **Provider** was unreachable or the credential had expired. **Windows** whose **Reset** has since passed count as zero.
_Avoid_: fallback, cached usage, last-good

**Menu-Bar Item**:
The one item this app puts in the macOS menu bar: every **Account** that is not a **Hidden Account**, side by side in the user's order, each as its **Provider** logo, its **Account Badge** if it has one, and the share of its **Weekly Window** left, or the share used when the user picks so. While the **Usage Panel** has an **Update Line** for a newer release (its notice or its install under way), the first logo carries the update badge: a circle with an up arrow cut out, at the bottom right, or the top right when that logo has an **Account Badge**; with no Account shown it sits on the app icon. VoiceOver hears "업데이트 있음" / "update available" last.
_Avoid_: status item, tray icon, widget, card

**Account Badge**:
One letter drawn as a capital on an **Account**'s **Provider** logo in the **Menu-Bar Item**; a letter that capitalises to two ("ß" to "SS") keeps the first. It starts as the first letter of what follows the **Provider** prefix (`claude-`, `codex-`) in the folder name ("S" for `claude-sub`), the folder name's first letter when there is no prefix, or as none for a **Default Account**. The user can change or clear any Account's, a **Default Account**'s included; a cleared one leaves the logo alone.
_Avoid_: initial, label, tag

**Usage Panel**:
What opens when the user clicks the **Menu-Bar Item**: for each **Account** that is not a **Hidden Account**, its name, login email and **Plan**, every **Window** with its share left (or used, as the user picks) and **Reset**, its **Reset Credits**, and its **Token Usage** with **API-Equivalent Cost**; then their totals and the **Usage Chart**, minus any of these the user turned off. The settings are screens inside it, not a window of their own: the settings screen, each **Account**'s screen, and the screens of an account login, which slide in over this first screen.
_Avoid_: dropdown, popover, card, menu

**Usage Chart**:
The bar chart in the **Usage Panel**: one bar per calendar day for the last 30 days, each the sum over every **Account** that is not a **Hidden Account** (and with **Mac Totals** on, every **Other Mac**'s shown Accounts), in **API-Equivalent Cost** or **Token Usage** as the user picks.
_Avoid_: graph, history, sparkline

### Updates

**Update Check**:
The once-a-day request for this app's latest release on GitHub, made after a refresh round once the last answer is a day old (an hour after a first failure). It sends only the app's name and version, and has no off switch. A newer release it finds shows as an **Update Line**, until the user skips that version. "업데이트 확인" / "Check Now" beside the version in the settings sends it at once: it skips the day's wait and the backoff after failures but not a wait GitHub asked for, joins a check already out, and tells about a skipped version again when it finds it.
_Avoid_: auto-update, update poll, version ping

**Update Line**:
The line above the **Usage Panel**'s footer that names a newer release, with "건너뛰기" / "Skip" and either "1.3.0 업데이트" / "Update to 1.3.0" (**Install and Relaunch**), which names the version so the line has no text of its own, or "내려받기" / "Download" (the release page) after "1.3.0 버전이 나왔어요" / "Version 1.3.0 is available". While an install runs it shows the step instead, and a line under it says why an install stopped or did not happen. The version line in the settings shows the same text with its one next step beside the version in place of "Check Now"; Skip is only on the panel. Where the panel's line is its Update button alone, the settings say "새 버전이 나왔어요" / "A new version is available" under the version, where "최신 버전이에요" / "You're up to date" goes after a check.
_Avoid_: banner, update notification, toast

**Install and Relaunch**:
Downloading a release's disk image, checking it and its **Release Signature**, staging its app next to the installed one, then quitting so a small script puts the new app in place and opens it. Only when the user presses its button ("1.3.0 업데이트" / "Update to 1.3.0"), and not while an account sign-in or removal runs.
_Avoid_: auto-update, silent update, upgrade

**Release Signature**:
The `.sig` file beside a release's disk image: an Ed25519 signature over the image's bytes, made with the key whose public half is in the app, on the Mac that built the image and never over a downloaded one. It is what **Install and Relaunch** trusts; GitHub's digest and `codesign` only catch damage. A release without one offers only the release page.
_Avoid_: checksum, digest, code signature
