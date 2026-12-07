# Claude credentials are read-only; we never write the Keychain

Codex tokens live in a plain file and can be refreshed and written back, so the obvious symmetry would be to refresh Claude's token the same way. We deliberately do not: the Claude token lives in the macOS login Keychain, and the program reading it is not Claude Code, so it can read the credential but cannot update it the way the signed Claude Code app does. This was decided for the old Python poller, an unsigned script run by `launchd`, and the measurements below were made with it; the Swift app that replaced it (ADR 0003) keeps the rule. When the Claude token is valid we read live usage. When it has expired, Claude Code itself is started to refresh it (ADR 0002); when that does not happen, the **Account** keeps its last **Usage Reading** and shows its login as expired until the user signs in again or Claude Code refreshes its own token on next use.

## Considered options

- **`SecItemUpdate` via ctypes** — the ACL-preserving call the signed apps use. Measured: an unsigned interpreter calling it raises a GUI Keychain authorization prompt, which blocks indefinitely under `launchd` where nobody can answer it.
- **`security add-generic-password -U`** — no prompt, because the `security` binary is Apple-signed, but the coarse update can reset the item's access control list and lock Claude Code out of its own credential. The failure mode is the user being logged out of Claude Code by a usage widget.
- **Refresh without writing back** — rejected outright. Anthropic rotates refresh tokens, so consuming one without persisting the replacement invalidates the copy Claude Code still holds. This causes exactly the logout we are trying to avoid.

Reading via the signed `security` CLI was measured to work with no prompt, so read-only access is both safe and sufficient.

## Where we read it from

The Keychain is Claude Code's credential home on a desktop login, but not on every machine: a headless or remote login writes `.credentials.json` in its config folder instead, and there the Keychain holds no item at all. We read that file as well, in every **Account**'s folder (`<home>/.credentials.json`). When both stores hold a credential, the one that expires later wins: a login that moved to the file store leaves its old Keychain item behind, never refreshed again, and in the old poller trusting the Keychain first kept such an Account stale for days. A tie, or a missing expiry, keeps the Keychain's. The read-only rule covers it unchanged — Claude Code rotates that file too, so writing it back would be the same logout, only in a different place.

## Consequences

On its own, this rule keeps Claude usage live only while its token is valid — roughly, while you have used Claude within the last hour. Beyond that the old poller showed a Stale Reading, and usage incurred on another machine was not reflected until it read successfully again. That gap is the price of never touching the Keychain, and it is why the Stale Reading concept exists at all. ADR 0002 closes most of it without the app writing anything: Claude Code itself is started to refresh an expired token. A login it cannot refresh shows as expired with a re-login button, which runs Claude Code's own `claude auth login` in that folder (ADR 0003).
