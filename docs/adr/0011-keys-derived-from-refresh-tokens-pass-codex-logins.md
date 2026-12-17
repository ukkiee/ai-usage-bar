# A Codex login is kept in step with keys derived from its own refresh tokens

This replaces the key a user made on one Mac and pasted on the others (ADR 0010), and the receive switch on the account screen (ADR 0006). A login is sealed for a Mac behind on it with a key derived from the refresh token that Mac still holds, so only a Mac that held that token can open it. "Sync" ("동기화하기"), pressed on one Mac, is the consent for every Mac holding the login; "Stop Syncing" ("동기화 끄기") on any of them takes it back. The rest of ADR 0006 (the folder, the fingerprints, a Mac behind never renews, a shared login is never signed out) stands.

## Why

- **The pasted key was the hard part.** Moving 32 bytes between Macs by hand, then a switch on each receiving Mac's account screen, is where users stopped. Every Mac that holds a copy already holds a secret it shares with the others: the refresh token.
- **A token key reaches only the Macs that should have the login.** `K(h) = HKDF-SHA256(refresh token, salt "ai-usage-bar codex login sync token key", info "1\n" + Login Identity)`, 32 bytes, where `h` is the token's SHA-256 fingerprint already in iCloud Drive. Knowing `h` does not give `K(h)`.
- **A spent token is useless at the server, so its key can be kept.** A Mac keeps `K(h)` for every head in its lineage, so it can still seal for a Mac at an older head after Codex renewed on its own.

## How it works

- **Keys are kept, never sent.** Each Mac writes `K(h)` to `codex-login-keys.json` in the state folder, mode 0600, in the first round that sees head `h`, and drops keys for heads that left the lineage (`LoginSyncCoding.longestLineage`), never the key of the token `auth.json` holds when it drops them, and nothing while the app is renewing that login. Before the app writes a login it renewed, it saves `K(new)`; if that fails it does not renew early. Keys are kept whether or not Sync is on, while "iCloud Sync" is on and the Mac has a Codex account.
- **A login is sealed per Mac behind, not as a chain.** When another Mac's file, read this round and less than 30 days old, sits at a head `h` in this Mac's lineage, this Mac seals its current login with `K(h)` (AES-GCM). The associated data binds this Mac's id, the Login Identity, the head it seals (to) and `h` (from); opening also checks that the refresh token inside has the "to" fingerprint. A Mac more than one renewal behind takes the latest login in one step.
- **A seal stays until a file shows the Mac caught up.** It goes only once that Mac's readable file holds the sealed head or a later one. A file missing, unreadable or not downloaded keeps it. Only a Mac whose last file is more than 30 days old is forgotten; a file dated ahead of this Mac's clock counts from when this Mac first saw it.
- **A Mac with no key for its head is out of reach.** Settings and the account screen name it and ask for this Mac's `auth.json` to be copied to it again.
- **A rewound login is never spread.** A head this home held before (a backup put back, say) is rewound: it is not added to the lineage, nothing is sealed or renewed early from it, and the Mac counts as behind if another Mac is ahead. A Mac never takes a login whose head is already in its own lineage, nor, rewound, one this home renewed past before it went back (each head between the rewound one and its last). Its last head is not one of those: a Mac ahead at it may still hold it live, so it is taken back.
- **Roles come from mac id order.** Among the Macs holding the login with Sync on, the lowest mac id renews from 5 days left until 2 days and 6 hours left (half a turn before the first receiver's window). The others take 12-hour turns from 2 days left, in mac id order. Each window ends half a turn (6 hours) before the next begins: an hour for a login renewed at the end of one to reach the next Mac, the rest for a clock offset the check below cannot see.
- **Early renewal waits until it is safe.** Not before an hour of rounds after a launch or a gap of 15 minutes; not while any Mac's file in the folder was not read as it is now in the last pass (not downloaded, from a newer app, does not read), read earlier in this run or never, since that Mac may hold the login and count itself the source, until that file has not changed for 30 days; not while a holder runs an app from before this design (its file has no `loginChain`), which settings names; not while a holder's file was written further ahead of this Mac's clock than half a turn less the hour of delivery and the oldest a file can be when read (a 30-minute heartbeat and a 15-minute-old read), 4 hours 15 minutes; not while this round's key could not be saved. Then the source renews at the app's own margin, 10 minutes before expiry (`CodexTokenRefresh.margin`), and a receiver never renews early. Settings says nothing of a file that was not read: the block still reads "Syncing".
- **The consent is a value and a time.** Pressing writes `{on, at}` to `codex-login-sync-consent.json` and into this Mac's iCloud file (`syncOn`, `syncAt`). Every Mac takes the latest mark it reads (a tie is off), keeps it, and writes it into its own file, so Sync outlives the Mac it was pressed on, and "Stop Syncing" anywhere stops it everywhere. The block shows on the Mac where Sync was pressed while that Mac's file is there; otherwise on every Mac holding the login. `codexLoginSync` in `settings.json` means "Sync was pressed on this Mac"; a Mac that had it on with a pasted key counts as on.
- **Stopping finishes the hand-over first.** After Sync is turned off, Macs behind at that moment are still sealed for, and still take, until they catch up; no new Mac is added, and nothing is renewed early.
- **Before Sync, fingerprints only.** With "iCloud Sync" alone, the file holds fingerprints, nothing is sealed or taken, and copies renew as without Login Sync: the app at 10 minutes before expiry, Codex at its 5 when the app is not running. A login is taken only once a consent was read.
- **A login once seen on another Mac is never signed out from here,** even after no file shows that Mac any more: removing the account skips `codex logout`, and "Sign In Again" sets `auth.json` aside before `codex login`, which would revoke the login it finds. Both decide from `SharedLogin`.
- **The app renews 10 minutes before expiry,** Codex's 5 minutes plus one round, so a running app renews before Codex and Codex, which re-reads `auth.json` under the commit lock the app also takes, finds the new login.
- **Old files still read, and old apps read the new file.** Format stays 1. The new fields (`loginChain`, `syncOn`, `syncAt`, `syncPressed`, `sealedLogins`) are optional and never written by 0.7.0 to 0.9.x, whose decoder ignores unknown keys. The new app writes no `keyCheck` or `sealed`, which those apps read as "no key". A pasted key file left from before is deleted.

## Considered options

- **Keep the pasted key.** Rejected: the hand step is what failed.
- **Put a key in iCloud Keychain.** Rejected in ADR 0006: no access from an ad-hoc signed app without entitlements.
- **A chain of links in iCloud Drive (`K(old)` sealing `K(new)`).** Rejected: a chain of fixed length still loses a Mac behind by more renewals than it holds, and every link is one more secret in iCloud Drive. Keys kept locally reach as far back as the lineage.
- **Turns only, no source** (option 나). Rejected for option 가: a source renewing at 5 days gives the receivers about 3 more days to take the login before the first turn, and its window never overlaps a turn.

## What no design here prevents

- **A device without the app.** Its Codex renews on its own and spends the token the Macs hold; settings asks for `auth.json` to be removed there.
- **Two Macs that cannot see each other's files.** With iCloud Drive not delivering for days, each Codex renews at 5 minutes and the login splits. The app only sees that afterwards.
- **One Mac that cannot read another's file while that Mac reads its own.** The Mac that cannot read does not renew early, but the other cannot tell: it renews early as the source (from 5 days left) or in its turn (from 2 days left), and the Mac that cannot read does not take the login unless the file arrives before its Codex renews at 5 minutes with the spent token. A file iCloud has not listed at all is not known to exist, so that Mac sees the login alone.
- **A Mac behind by more renewals than it kept,** or one whose key was lost (state folder deleted, renewed by Codex while the app never ran): the newest `auth.json` has to be copied to it again by hand.
- **Someone with an old refresh token and access to the iCloud folder** can open a seal made for that token's head, while a Mac is still waiting at it (at most 30 days after that Mac's last file).
- **The consent and "behind" entries are not authenticated.** Anyone who can write the iCloud folder can turn Sync on or off, or keep a seal there by faking a Mac behind; neither lets them open a seal without the old token.
- **A clock off by less than the check sees.** A Mac's clock is judged only by the times in the other Macs' files: one whose clock is behind sees theirs ahead and does not renew early. An offset up to 4 hours 15 minutes plus the file's age (up to 45 minutes) goes unseen and still leaves an hour between windows; a file iCloud held back longer hides more.

## Assumptions with no evidence in this repository

- **The server keeps an unspent refresh token valid** after a newer one from the same login was used elsewhere, and does not revoke a login for one reuse every time. ADR 0006 records a revoked login after 30 reuses.
- **Codex 0.177.4 behaves as its source read in ADR 0006** (renews at 5 minutes, re-reads under its lock). Later versions are not checked.
- **iCloud Drive delivers a Mac's file within hours.** The port tells only whether a file is downloaded, not whether the server holds a newer one, so "read this round" stands in for "current".
- **Access tokens last 10 days,** which the 5-day and 2-day windows assume.

## Consequences

- **One button on one Mac** turns Login Sync on for every Mac holding the login; nothing is pasted, and no switch is left on the account screen.
- **Mixed with 0.7.0 to 0.9.x,** files read both ways, but no login is renewed early while such a Mac holds it, and settings names that Mac to update.
- **ADR 0006 and ADR 0010** are superseded where they describe the key, the receive switch, and how early a login is renewed.
