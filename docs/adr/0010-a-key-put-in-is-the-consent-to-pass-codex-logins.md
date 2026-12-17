# Putting a key in is the consent to pass Codex logins through iCloud Drive

> Superseded by [ADR 0011](0011-keys-derived-from-refresh-tokens-pass-codex-logins.md): no key is put in; "Sync" pressed on one Mac is the consent.

This replaces the part of ADR 0006 where the user turns sealing on with a switch, "Codex 로그인 공유" under "iCloud 동기화" in settings (일반). There is no switch any more. With "iCloud 동기화" on, a copy of a Codex login on another Mac is seen with no key (ADR 0006), and settings shows a block, **"Codex 로그인 사본"**, only while a key matters. Making a key there or pasting one is the consent to seal and take logins through iCloud Drive; "키 지우기" takes it back. The rest of ADR 0006 (the files, the seal, when a login is renewed) stands.

## Why

- **Nobody could tell why the switch was there.** It said "share", next to iCloud Sync, to every user: one with a single Mac, one with the same account signed in on each Mac, and one with a copied `auth.json` who needed it but had no reason to look.
- **Seeing a copy no longer needs a key.** Fingerprints go to iCloud Drive with "iCloud 동기화" alone, so the app knows when another Mac holds a login of this one and can ask for a key at that moment, saying why.
- **A login in iCloud Drive, even sealed, is outside what "iCloud 동기화" agreed to.** Its card lists logins under what is never uploaded. So the consent is not taken from iCloud Sync; it is the act that makes sealing possible at all, putting a key in.

## How it works

- **The block shows** while "iCloud 동기화" is on and (a) another Mac holds one of this Mac's Codex logins (`AccountSnapshot.isSharedWithOtherMacs`), (b) this Mac uses a key, or (c) a key file is left that this Mac does not use, on a Mac with no Codex login too, where only that the file is there is looked at and nothing in iCloud Drive is touched. Otherwise nothing shows: a Mac with no Codex login and no key file, or the same account signed in on its own on each Mac.
- **What it offers:**
  - No key here and none on the Macs holding the login: "새 키 만들기" and "붙여넣은 키 쓰기", naming the other Mac and what a key does.
  - No key here, but a Mac holding the login has one: "붙여넣은 키 쓰기", naming the Mac to copy it from. "새 키 만들기" stays, drawn as a link: a new key would part this Mac from that one, but a Mac that is gone keeps its file for 30 days, and without the button a user who cannot reach it could not start over.
  - A key in use: "키 복사" and "키 지우기", how it stands (as in ADR 0006), and the Macs holding the login with no key yet: nothing is renewed early until they have it.
  - A key file left from before, not used: "이 키 쓰기" and "키 지우기".
  - Under each, a line on devices without the app (below).
- **`codexLoginSync` stays in `settings.json`** and now means "a key was put in on this Mac". "새 키 만들기", "붙여넣은 키 쓰기" and "이 키 쓰기" turn it on only once the key file holds a key. "키 지우기" asks first, on a card, since a removed key comes back only from another Mac; it deletes the key file and then turns the setting off. A key file that cannot be deleted leaves the setting as it was. The next pass writes this Mac's file with no key check and nothing sealed.
- **Without the consent a key file is not read.** Only whether it is there is looked at, so a key the user stopped using is never used or read until "이 키 쓰기" is pressed.
- **A Mac with no key is not "a Mac with a different key".** Settings names a Mac holding the login with no key as one without a key, and counts only Macs whose key check matches as using this key.

## Considered options

- **Keep the switch and explain it.** The words would explain sealing to every user, most of whom it does not concern. The block appears only to those it concerns, at the moment it does.
- **Use a key file that is there.** Someone who turned the switch off meant "do not upload my login"; a key left behind is not a new consent. "이 키 쓰기" asks.
- **Keep the key in iCloud Drive, or in iCloud Keychain.** Rejected in ADR 0006, for the same reasons.
- **Choose the receiving Mac automatically.** A separate decision, not taken here: "다른 Mac에서 로그인 받기" stays on the account screen while a key is put in.

## Consequences

- **Nothing but fingerprints goes to iCloud Drive without a key.** They go with "iCloud 동기화" alone, as in ADR 0006.
- **A Mac that had the switch on with a key** keeps using it after the update, with no button pressed. One that had it off with a key file left sees "이 키 쓰기".
- **A copy on a device without the app** (a Linux server, say) cannot be protected: its Codex renews on its own and spends the token the Macs hold. The block says to rename `auth.json` there first and then sign in with `codex login`, which revokes the login it finds in the folder.
- **Mixed with an app from before this step,** the files read the same (format 1). That app still shows the switch, and its user turns it on there; a Mac that removes its key here looks to it like a Mac without Login Sync, as in ADR 0006.
