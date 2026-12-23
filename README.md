# StaleMater

Identify and archive stale accounts in 1Password.

## What it does

Open Watchtower in 1Password and many people see the same thing: hundreds of logins flagged for reused passwords. Most of them are not live accounts at all. They are the barnacles of years of browsing: one-off hotel sites, old employers, shops you used once, services that shut down years ago. You cannot fix a reused-password warning on an account you no longer use, and you cannot tell which logins are dead just by looking at them.

Your browser knows, though. Chromium browsers (Chrome, Edge, Brave, Opera, Vivaldi) record when each saved login was created, when it was last used, when its password last changed, and how many times it has been used. StaleMater reads that metadata, sorts every login into a pile (alive, recent, probably an app, stale, dead, never used), and then archives the dead piles from 1Password for you, in bulk, using the official 1Password CLI.

Archived is not deleted. Anything archived by mistake can be restored from the Archive in the 1Password app at any time.

## Safety first

This tool exists because the job involves your password vault, so it is built to be cautious and easy to audit. Read the scripts before you run them; they are short on purpose.

- **It never reads your passwords.** The triage script queries only metadata columns from the browser database (site, username, created, last used, password changed, times used). The query never selects the password column, and nothing is decrypted at any point.
- **Dry run first.** The archive step changes nothing until you run it with `-Go` and type `ARCHIVE` at the prompt. Before that it writes a plan file listing exactly what it would archive.
- **Archive, never delete.** Items go to the 1Password Archive, where they stay until you restore them or delete them yourself.
- **Keep-list protection.** Logins the triage counts as alive, recent, probably an app, or stale go on a keep list and are never touched, even if they also appear somewhere else.
- **Ambiguous matches are skipped.** If a site is on the archive list but the username in your vault differs, the item is reported and left alone.
- **Your lists stay yours.** The CSVs the triage writes contain your sites and usernames. They are personal data. The included `.gitignore` excludes all CSVs, and you should never publish or share them.

## Requirements

- Windows, with PowerShell (run it as your normal user, not as administrator)
- Python 3 (for the triage step)
- A Chromium browser: Chrome, Edge, Brave, Opera, or Vivaldi
- A 1Password account, the 1Password desktop app, and the 1Password CLI (`op`)
- In the 1Password app: Settings, then Developer, then turn on "Integrate with 1Password CLI"

## Usage

1. Install the 1Password CLI:

   ```
   winget install --id AgileBits.1Password.CLI
   ```

2. Open the 1Password desktop app, unlock it, and check the CLI integration is on (Settings, Developer). For the final archive run, set auto-lock to a long interval or Never (Settings, Security) so the app does not lock halfway through.

3. Run the wizard. It finds your browser, runs the triage, then runs the archive step as a dry run:

   ```
   powershell -ExecutionPolicy Bypass
   cd <folder with these files>
   .\stalemater.ps1
   ```

4. Review the outputs:
   - `stalemater-triage.csv` lists every login and its pile.
   - `stalemater-archive-plan-<date>.csv` lists exactly what would be archived.

5. Happy with the plan? Run the real thing:

   ```
   .\stalemater-archive.ps1 -Go
   ```

   Type `ARCHIVE` when asked. Afterwards the script re-lists the vault to verify, and writes a results file.

You can also run the two stages separately. `stalemater-triage.py` takes `--profile-dir <browser profile folder>` or `--chrome-db <path to a Login Data file>`, and `--out-dir` to say where the CSVs go. `stalemater-archive.ps1` takes `-Vault <name>` and `-ListDir <folder>` if your lists live somewhere else.

## The piles

Ages are worked out from the last-used date your browser recorded.

| Pile | Meaning | Goes to |
| --- | --- | --- |
| Alive | Used in the last 90 days | Keep list |
| Recent | Used in the last year | Keep list |
| Probably an app | Not used in the browser for over a year (or never), but the password changed in the last year, after the login was first saved. That pattern usually means the login lives on in a phone app or another browser | Keep list |
| Stale | Last used 1 to 2 years ago | Keep list |
| Dead | Last used over 2 years ago | Archive list |
| No use recorded | The browser has no last-used date for it, and it does not fit Probably an app | Archive list |
| Never-save | Sites you told the browser never to save a password for | Neither list |

Stale is a judgement call, so it sits on the keep list by default. If you disagree with any pile, edit the two list CSVs by hand before running the archive step. The lists are the contract; the archive script only does what they say.

One honest limitation: "last used" only covers sign-ins in that browser. A login you only ever use in an app or a different browser can look dead when it is not. That is what Probably an app catches some of, and why the dry run and the plan file matter.

## FAQ

**My vault is called "Personal", not "Private". Is that a problem?**
No. 1Password has used both names depending on when and how the account was created. The archive script detects a single vault automatically, and picks Personal or Private when there are several. You can also name it yourself with `-Vault Personal`.

**Should I run PowerShell as administrator?**
No. Run it as your normal user. The 1Password CLI talks to the desktop app through your user session, and an elevated (administrator) PowerShell window cannot reach it. You will get a "cannot connect to 1Password app" error even though the app is open.

**It says it cannot connect to the desktop app, but the app is open.**
Check three things: the app is unlocked, the CLI integration is on (Settings, Developer), and PowerShell is not running as administrator. The connection can also be flaky and drop mid-run. The script retries every call up to three times, which gets past most drops. If a run still fails partway, just run it again: archived items disappear from the vault listing, so a second run only picks up what is left.

**Does it work with Edge, Brave, Opera, or Vivaldi?**
Yes. All Chromium browsers store logins in the same database format, in a file called `Login Data` (plus `Login Data For Account` for the account-synced store). Only the folder differs, and the wizard knows the standard locations. Note that the triage checks both files, because on some setups the plain `Login Data` is empty and everything lives in the "For Account" one.

**Does it work with Firefox?**
Not in this version. Firefox uses a different store and encrypts the usernames in it, which breaks the metadata-only matching this tool relies on.

**Does it work on Mac or Linux?**
Not yet. The browser databases are the same format there, but the scripts are written and tested for Windows.

**What if I archive something I still need?**
Open the 1Password app, go to the Archive, right-click the item, and choose Restore. It goes back to your vault complete with password, notes, and two-factor codes. There is no time limit on restoring.

**Will this close the accounts on those sites?**
No. It only archives the saved logins in your vault. The accounts themselves still exist at the sites. If you want an account properly closed, do that at the site first, then archive the login.

## Made by

Built by Phill Burns, a cloud gaming hobbyist from North Shields, England, after his own vault triage turned up 1,369 logins and 981 of them were dead.

- Hub: https://phillb.co.uk
- Can I Stream It, a cloud gaming checker: https://canistreamit.phillb.co.uk
- Top Forty Bingo: https://top40bingo.co.uk
- X: https://x.com/phillburns
- Bluesky: https://bsky.app/profile/canistreamit.bsky.social
