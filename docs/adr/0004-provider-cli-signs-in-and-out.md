# Accounts sign in and out through the provider's own CLI

The app adds and re-signs **Accounts** by running the unmodified `claude auth login` or `codex login` in the Account's folder. When an Account is removed, it signs that folder out with `claude auth logout` or `codex logout` before moving the folder to the Trash. It never runs an OAuth flow itself and never keeps a login of its own. It still never writes or deletes a credential itself (ADR 0001): the program that owns the credential does it, as in a **Delegated Refresh** (ADR 0002).

## Why not sign in inside the app

- **Claude:** Anthropic "does not permit third-party developers to offer Claude.ai login into their own applications", and developers "may not collect, store, or intermediate Claude.ai credentials or session tokens". Signing in to the unmodified Claude Code binary is allowed (`code.claude.com/docs/en/legal-and-compliance`, checked 2026-12-08). An in-app login with an app-only Keychain item, as OpenUsage does, is what those sentences rule out.
- **Codex:** OpenAI's Sign in with ChatGPT is for inference (`api.openai.com/v1/responses`) and says not to point it at ChatGPT's `backend-api` endpoints, which is where usage is read. An in-app login also failed for a business workspace account, where admins can block outside apps, while the CLI login worked.

## Why removal signs out

Claude Code names a folder's Keychain item after the config path as written. Removing an Account used to leave that item behind, so a new Account made under the same name found the old login, was refused as already signed in, and the folder it had made showed up as the old Account. Signing out through the CLI removes the item. Measured with Claude Code 2.1.339: the item for that path is gone after `claude auth logout`, whether or not the folder still exists. The same sign-out clears a leftover login before a new Claude Account is made at a path that has no folder.

The CLI runs with the Account's path exactly as written (`CLAUDE_CONFIG_DIR` or `CODEX_HOME`), never resolved, since that spelling names the Keychain item. It runs without a pseudo-terminal and is stopped after 30 seconds.

## Consequences

- **Exit codes don't prove a sign-out.** `claude auth logout` and `codex logout` both exit 0 when nothing was signed in, and `claude auth logout` prints success then too. A sign-out counts only when the usual read-only check then finds no login for that folder. A Keychain or login file that cannot be read counts as a failure.
- **Copies are not signed out.** Two Accounts holding the same refresh token are copies. `codex logout` tries to revoke the token on the server, which would sign the other copy out too. An Account the app cannot tell apart from a copy is treated as one, and so is every Account while the record of copies cannot be read. A copy's folder goes to the Trash, or stays where it is when it may not be moved, with its login still valid.
- **A folder that never goes to the Trash** (a linked folder, one outside the home, one holding a default or state folder, the home itself, or a path written with `.`, `..` or a trailing `/`) is signed out and stays where it is.
- **A failed sign-out changes nothing.** No CLI found, 30 seconds passed, an exit code other than 0, or a login still there: the folder, the settings and the token counts stay as they were. "로그아웃 없이 제거" (remove without signing out) is the way out for an Account whose CLI is broken or missing.
- **A sign-out that worked is kept even when the Trash then fails.** The Account is forgotten and its folder stays, with no login left to find it by, and the user is told the folder was not moved.
- **No login renewal runs during a removal.** A Delegated Refresh or Codex token refresh that wrote a new token after the sign-out would sign the folder back in. None starts for that home while it is removed, and the sign-out waits for one already running, up to 42 seconds (its 40-second deadline plus 2); past that the sign-out fails and nothing changes.
- **`claude auth logout` recreates a missing config folder** (`.claude.json`, `backups`). When the new-account flow clears a leftover login and the sign-out works, it takes that folder as its own, so the usual rule moves it to the Trash if the login then fails. When the sign-out fails, no login starts, and that folder goes to the Trash at once if no login file is anywhere in it.
- **`codex logout` can edit `config.toml`.** With an Amazon Bedrock setting it removes that entry, and a `config.toml` shared by link changes for every Codex Account using it.

## Considered options

- **In-app OAuth with an app-only login (OpenUsage).** Rejected for the policies above.
- **The app deletes the Keychain item itself** (`security delete-generic-password`). It would break ADR 0001, and only Claude Code knows every place it keeps a login (`.credentials.json` as well as the Keychain).
- **Leave the login behind**, as removal did before. That is the re-add bug above.
- **Delete the folder instead of the Trash.** Long-used folders hold data found nowhere else (Codex memories, Claude file history), and the Trash keeps a mistaken removal recoverable.
