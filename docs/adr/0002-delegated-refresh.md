# An expired Claude token is refreshed by Claude Code itself

ADR 0001 keeps the app from ever writing a Claude credential, and that stands. Its price, in the old Python poller this was first decided for, was a Card stuck on a Stale Reading whenever a login went unused for about an hour, and usage from other machines going unseen for that whole time. A second Claude home that is rarely opened was stale most of the day.

So when a refresh finds an expired token, or the usage endpoint refuses a token that has not expired (401), the app starts Claude Code for a few seconds and lets Claude Code refresh the token, the way it does whenever it starts, into the store it owns. The app then reads the credential back through its usual read-only path, and reads the limits once more only when Claude Code left a different valid token and the **Account** is still shown. This is a **Delegated Refresh**: the app still writes nothing; the program that owns the credential does the write.

## How it runs

- **Only for an expired or refused credential that exists.** A valid token never starts anything, and a home with no credential at all needs a person to sign in. Never for a copy of another **Account**'s login, since refreshing a backup copy would rotate the real login out, nor while the app's record of copies cannot be read. Never for a **Hidden Account**, which gets no limit request and no token refresh; hiding is checked once more right before Claude Code starts, and an attempt stopped there still counts toward the 30 minutes. Its local login, email and token ledger are still read.
- **At most once per 30 minutes per home**, whatever the outcome, recorded in `delegated-refresh.json` in the app's state folder (`~/Library/Application Support/AI Usage Bar/`) before Claude Code starts. When that record cannot be written or read, Claude Code is not started, so neither a failed write nor starting the app again lifts the limit. The limit holds across processes because, of the app processes on one state folder, only the one holding `instance.lock` there starts a Delegated Refresh: a run that cannot make or open that lock (a pipe in its place included) still runs but starts none. Each home's entry is a line of its own, and a broken line costs that home's entry only. The 30 minutes are measured in time that actually passed (a monotonic clock), so setting the wall clock back neither repeats an attempt early nor holds the next one off longer. A revoked login would otherwise start Claude Code on every refresh.
- **Interactive Claude Code on a pseudo-terminal**, because that is the mode that refreshes on start and spends nothing: `claude --safe-mode` (no hooks, plugins, MCP servers, skills or CLAUDE.md), in an empty folder of the app's own (`claude-probe` in the same state folder), with `CLAUDE_CONFIG_DIR` set for any home but `~/.claude`, the auto-updater off, claude.ai MCP servers off, and no prompt ever sent. It types `/status`, which asks for nothing a model answers. `claude` is looked for in `~/.local/bin`, `PATH`, `/opt/homebrew/bin` and `/usr/local/bin`, since an app started at login has no shell `PATH`.
- **The folder-trust question is answered Yes, once per home.** It is asked of a new folder, and its default answer exits. The folder is empty and only the app uses it.
- **Stopped only once the refreshed credential reads back valid**, plus two seconds, or after 40 seconds if it never does. Stopping it between receiving a new refresh token and storing it would discard the only valid copy, which is a logout. Waiting for the read-back closes that window; the deadline only ends attempts where no refresh happened at all.
- **No off switch.** The old poller's `RUNCAT_CLAUDE_REFRESH=0` did not carry over to the app.

## Considered options

- **Keep the Stale Reading (ADR 0001 as it was).** Safe, but the gap it leaves is the reason for this record.
- **Refresh in the app itself.** Rejected by ADR 0001 for reasons that still hold: no safe way to write the Keychain item, and refresh tokens rotate.
- **`claude -p`.** Refreshes, but it is a model request: it spends tokens and counts against the very limits being shown.
- **`claude --bare`.** Never reads OAuth or the Keychain, so it cannot refresh.
- **`claude auth status`.** Reports the login without refreshing the access token.

CodexBar's Claude provider uses the same delegation (an interactive `claude` sent `/status`), only on user request, which is evidence that Claude Code refreshes on start in this mode.

## Consequences

- A `claude` process appears for a few seconds, about once per token lifetime per home. Its effects outside the credential: a trusted-folder entry for the probe folder in that home's config file, and the start counters Claude Code keeps. No session transcript is written, because nothing is sent.
- Concurrent refreshes are Claude Code's own problem, already solved: a refresh started here takes the same lock as one started by the user's own session.
- A login that needs a person (a revoked refresh token) shows as expired ("로그인 만료") with a "다시 로그인" button, and a log line every 30 minutes says Claude Code did not refresh it.
- The flow depends on Claude Code's terminal interface: the trust question's wording, its default answer, and `/status`. A change there makes an attempt fail, never misbehave: it types into nothing, the deadline stops it, and the Account shows its login as expired, as when no refresh is possible.
