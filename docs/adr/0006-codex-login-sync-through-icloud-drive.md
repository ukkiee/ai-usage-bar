# A Codex login copied to another Mac is kept in step through iCloud Drive

Codex rotates the refresh token on every renewal. When one `auth.json` is copied to a second Mac, both Macs hold one refresh token: whichever renews first spends it, and the other then presents a spent token. The server answers `refresh_token_reused` and can end the whole login (seen on 2026-12-07: 30 "already used" refusals across 4 Codex processes, then a revoked login). **Login Sync**, off until the user turns it on, keeps such a login in step: the Mac that renewed it hands the new one to the others through iCloud Drive, sealed with a key that never goes there, and a Mac that is behind never presents its spent token.

What Codex CLI 0.177.4 does, from its source (tag `rust-v0.177.4`):

- It renews **5 minutes** before the access token expires (access tokens last 10 days), and re-reads `auth.json` under its commit lock `auth.json.lock` first, so a login written into the file before then is used instead of renewing.
- `codex login` revokes the login it finds in the folder before it starts, and `codex logout` revokes it too (`https://auth.openai.com/oauth/revoke`).

## How it works

- **Off until the user turns it on,** with "Codex 로그인 공유" under "iCloud 동기화" in settings (일반). It works only while **Mac Totals** is on too: it uses the same folder and the iCloud Drive access the user granted for it (ADR 0005). Turning it off deletes this Mac's file.
- **The key** is 32 random bytes, made on one Mac ("새 키 만들기") and moved by the clipboard as `AUB1-` and base64url ("키 복사", then "붙여넣은 키 쓰기" on the other Mac). It is kept in the state folder as `codex-login-sync.key`, mode 0600, and never goes to iCloud Drive. Each file carries a key check (16 hex digits of an HMAC-SHA256 of a fixed string under the key), so a Mac with another key is named in settings instead of failing silently.
- **One file per Mac:** `iCloud Drive/AI Usage Bar/codex-logins/<mac id>.json`, written only by that Mac (the mac id of ADR 0005), at least every 30 minutes while the app runs. A file not written for 30 days is taken as a Mac that is gone, and no login is sealed for it. For each Codex login that is not a local copy: its **Login Identity**, whether the user set it to receive ("다른 Mac에서 로그인 받기"), its head (SHA-256 of the refresh token it holds), its lineage (the heads it held before, the last 20), and when its access token expires. The login itself goes in only while another Mac is behind on it, sealed.
- **The seal** is AES-GCM under the key over the access, refresh and id tokens, `account_id` and `last_refresh`. The mac id, the Login Identity and the head are bound in as associated data, so a sealed login moved to another entry or file does not open. A login that opens is taken only when its refresh token hashes to the head and its id token gives the same Login Identity.
- **The lineage** of each home is kept in the state folder (`codex-lineage.json`, fingerprints only). Whenever the head changes, whoever changed it (Codex, the app's renewal, or a login taken from another Mac), the old head goes to the end. A login of another identity starts a line of its own.
- **Where a login stands,** against entries of the same Login Identity only: the same head is **shared**; this head in another Mac's lineage is **behind** (taken from the Mac furthest ahead); another Mac's head in this lineage is shared, with that Mac behind (this Mac seals its login); lineages that meet with neither head in the other's are **split** (both renewed from one login, and the server refused one). Anything else is **alone**.
- **Taking:** in every round, before any renewal, a Mac behind writes the sealed login into `auth.json` under Codex's commit locks, only while the file still holds the head it read. It changes `tokens`' access, refresh and id tokens, `account_id` and `last_refresh`, and keeps every other field. A login Codex wrote meanwhile is kept.
- **Fresh before the first round:** when the other Macs' files were not read within 15 minutes (a launch, a wake), the round reads them before its credential step, so a Mac that was off takes the login before Codex there can present the spent one. Files iCloud has not downloaded are asked for and skipped, never waited on.
- **When a login is renewed:**
  - Alone: 5 minutes before expiry, as without Login Sync.
  - Shared: the Mac where the user signs in renews at **5 days** left; a Mac set to receive renews from **2 days** left, only when the other has not (it is off). Codex on the other Macs renews at 5 minutes, so a new login reaches them days before they would.
  - Macs set to receive one login **take turns, in mac id order**: the first from 2 days left, each next one **12 hours** later, each only in the first **6 hours** of its turn. Copies expire at the same moment, so without turns every receiver would cross 2 days at once and renew in the same window. The last 6 hours of a turn let a login renewed at its end reach the next Mac before that Mac's turn opens. Each Mac counts every Mac whose file has a login of this Login Identity set to receive, whatever head it holds, so Macs reading the same files agree on the order. A turn must end 6 hours before expiry, so with 2 days only four receivers get one; the rest do not renew early.
  - Behind or split: never. The token here is spent, and presenting it is what ends the login.
  - Early (5 or 2 days) only once this run has gone **60 minutes** without a gap of **15 minutes** between rounds (a launch or a sleep), and the last pass read the other files within **15 minutes** and wrote this Mac's. Until then a source renews at 5 minutes and a receiver not at all.
  - Early only while **every other Mac holding the login** (the same head, or behind this one) has this Mac's key check. A Mac with another key cannot open the renewed login, so an early renewal would leave it behind for days and its Codex would present the spent token. Otherwise a source renews at 5 minutes and a receiver not at all, as without Login Sync; settings names that Mac.
- **Never revoked from here:** removing an Account whose login another Mac holds does not run `codex logout` (it is taken off like a copy). "다시 로그인" on one moves `auth.json` to `auth.json.before-login` before `codex login` starts, and back when the login leaves no `auth.json`.

## Considered options

- **Mark the copy and never renew it.** Codex on that Mac still renews at 5 minutes left, spending the shared token all the same.
- **A key in iCloud Keychain, or one derived from the iCloud account.** Needs entitlements the ad-hoc signed app does not have.
- **The key in iCloud Drive beside the files.** Anyone who reads the folder would open the logins.
- **Copy all of `auth.json`.** Its other fields belong to each Mac's Codex.
- **Keep the sealed login in iCloud Drive at all times.** It needs to be there only while another Mac is behind; it is left out as soon as every Mac has it.
- **Renew only on one Mac.** A source that is off for 10 days would let the login expire everywhere; the receiver's 2-day fallback covers that.
- **Stagger only when each receiver starts renewing.** A receiver that was off through its time would renew on waking, inside the next one's time.

## Consequences

- **A new login reaches another Mac in one or two rounds** after iCloud brings the file (5 to 10 minutes plus iCloud's delay). The source renews 5 days ahead, far earlier than any Codex would.
- **Two Macs both set as source** can renew in the same window before seeing each other's file and split the login. Set every Mac but the one where you sign in to receive.
- **Receiving Macs renew one at a time** while they read the same files. A Mac that has not yet seen another receiver's file (one just set up, or iCloud holding it back) can take that Mac's turn as its own until the file arrives, and a renewal held by iCloud for longer than 6 hours can reach the next Mac after its turn opens. A source back on inside a receiver's turn can still renew beside it.
- **A Mac with another key holding the login** turns early renewal off for that login on the Macs that see it hold the login: the copies renew at Codex's 5 minutes, as without Login Sync, until that Mac has the same key.
- **A sealed login is in iCloud Drive** while another Mac is behind, readable only with the key. The key is on each Mac's disk with mode 0600, as `auth.json` is.
- **The clipboard carries the key** once per Mac. It is marked concealed (`org.nspasteboard.ConcealedType`) so clipboard managers that honour it keep no copy.
- **A split, or a login revoked elsewhere,** is not mended: settings says so, and the user signs in on one Mac and copies `auth.json` again.
