# Token Usage from several Macs is summed through one file per Mac in iCloud Drive

Each Mac counts **Token Usage** from its own session logs, so the token table, the **API-Equivalent Cost** and the **Usage Chart** cover that Mac only. The limits (**Windows**) need nothing: they come per **Account** from the **Provider**'s server and read the same on every Mac. **Mac Totals**, off until the user turns it on, adds the other Macs' tokens: each Mac writes its own **Mac Ledger** to iCloud Drive and only reads the others', adding them up. No file has two writers, so there is no conflict to resolve.

## How it works

- **Off until the user turns it on**, with "iCloud Sync" in settings (General); in Korean, "iCloud 동기화" (일반). While it is off the app never touches the iCloud Drive folder, not even to look: macOS asks for permission on the first access, and developer-forum reports (not Apple's documents) say a denial cannot be undone in System Settings on macOS 26. The switch says so before the first access. Turning it off deletes this Mac's own Mac Ledger, so the other Macs drop it at their next read; turning it on again writes it anew from the local logs, which hold the same 31 days.
- **Where:** `~/Library/Mobile Documents/com~apple~CloudDocs/AI Usage Bar/<mac id>.json`. The app makes its own folder when it is missing, never `com~apple~CloudDocs`: without that folder iCloud Drive is off on this Mac, and the setting says so.
- **Mac id:** the first 16 hex digits of SHA-256 over the Mac's hardware UUID (`gethostuuid`) and a fixed app string. It survives a reinstall and a wiped state folder, either of which would otherwise leave an old file counting the same logs twice, and the UUID itself never leaves the Mac. A Mac whose UUID cannot be read takes no part and says so.
- **One writer per file.** A Mac writes only its own file, atomically. A file whose name does not match the id inside it (an iCloud conflict copy such as `<id> 2.json`) is not read.
- **What a Mac Ledger holds:** format version, mac id, the Mac's computer name, whether it is a laptop or a desktop (an internal battery or not), the app version, when it was written, its time zone, and for each Account its **Login Identity** (a hash), Provider, name, whether it is hidden there, and its token counts by day and model for the last 31 days (the fields of `TokenCounts`, with Claude's speed and inference region). Never a credential, token, email, prompt or path.
- **When:** in every refresh round (every 5 minutes, at launch, on wake, on the refresh button), after the token ledger. This Mac's file is written when its contents changed or its last write is 60 minutes old, so an idle Mac shows as alive at most an hour late. The other files are read in the same round. The step runs in the background: a permission prompt or a slow iCloud call never holds up the limits or the menu bar.
- **Login Identity:** the Provider, the Provider's user id and the organization or workspace of the login, all read from local login files, never from the network. Claude: `oauthAccount.accountUuid` and `organizationUuid` in `.claude.json`. Codex: `chatgpt_user_id` and `chatgpt_account_id` in the `auth.json` id token's claims. Only their SHA-256 goes in the file. An Account whose identity cannot be read is written without one and never merged.
- **Summing:** each shown Account's row adds the Other Macs' tokens with the same Login Identity; two local Accounts with one identity (copies) get them on the first in the user's order. An identity found only on Other Macs gets a row of its own, named as its Mac names it. A local **Hidden Account** hides its matches; an identity found only on Other Macs is hidden when every Mac that has it hides it. The total row and the Usage Chart add up the shown rows. Costs are priced here, with this Mac's price table.
- **How fresh:** a line under the token table and the **Usage Chart** names each Other Mac with the age of its last write (a MacBook Air written 4 minutes ago reads "MacBook Air 4분 전" in Korean). A Mac Ledger last written more than 31 days ago holds no day any period counts and is left out.
- **Files not downloaded:** with "Optimize Mac Storage", iCloud can keep a file in the cloud only (dataless), and reading it waits for the download. The app checks the dataless flag first and asks iCloud to download the file instead of reading it (`startDownloadingUbiquitousItem`, not yet measured for an ad-hoc signed app); that Mac shows as syncing and keeps the values of its last good read in this run. While a file is on its way, the next pass comes 10 seconds later instead of at the next round, since iCloud often brings it within minutes and a round can be 5 minutes off; a file still not there 15 minutes after it was first asked for shows as a warning, the same delay after which a failed limit reading shows. Reads also run with materializing dataless files turned off for the thread (`setiopolicy_np`), so one that slips past the check fails at once instead of waiting.
- **Files that do not read** (broken JSON, a newer format, numbers out of range) are skipped whole and named on the line. Counts are whole numbers from 0 up; a file over 4 MB is not read.

## Considered options

- **CloudKit or iCloud key-value storage.** Needs a provisioning profile from the paid Apple Developer Program; the app is ad-hoc signed (`codesign --sign -`).
- **One shared file every Mac edits.** iCloud Drive keeps one write and makes conflict copies of the rest, so two Macs writing within one sync delay would lose one Mac's tokens.
- **Sync the limits too.** They are per Account on the server and already the same everywhere.
- **Match Accounts by email.** One email can hold a personal and a team login, which have separate Plans and limits, and they would merge.
- **Copy the raw session logs.** They hold prompts and paths, and run to gigabytes.
- **A random mac id kept in the state folder.** A reinstall or a wiped state folder would make a second file counting the same logs, twice over for up to 31 days.

## Consequences

- **Other Macs' values are as old as their last write:** up to 60 minutes for an idle Mac, plus iCloud's own delay. A Mac that is off keeps its last values, which leave each period as their days pass.
- **Days are each Mac's own local days.** A Mac in another time zone counts its tokens on its own dates.
- **A folder's tokens follow its current login,** as on one Mac: the ledger counts by folder, so after a folder signs in to another account its earlier days go under the new Login Identity.
- **A Mac moved with Migration Assistant counts twice** for up to 31 days: the new Mac has a new hardware UUID and reads the copied logs, while the old Mac's file stays until it is turned off there or ages out.
- **The Mac's computer name is in iCloud Drive,** in a file only this iCloud account can read.
- **Ad-hoc signing:** each build has a new signature, so macOS may ask for iCloud Drive access again after an update. Not measured yet.
