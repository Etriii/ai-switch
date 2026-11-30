# AI Switch

Windows PowerShell 5.1 account picker, protected account core and current-user runtime installer. Codex has a narrowly supported subscription file adapter and isolated inactive-account usage refresh. **Real-account acceptance is pending. Claude switching and collection are deferred from the initial release.** No real login, account switch, quota query or user installation is exercised by the automated tests.

## GitHub and npm installation

Two distribution options use the same runtime from [Etriii/ai-switch](https://github.com/Etriii/ai-switch). These commands require the source and matching `v0.1.1` tag/release to be published. Local changes must be published before remote installation or update can retrieve them.

**npm from GitHub**, with Node.js 18+ and Git installed:

```powershell
npm install -g "github:Etriii/ai-switch#v0.1.1"
ai-switch --help
ai-switch update
npm uninstall -g ai-switch
```

The npm launcher forwards arguments and exit codes to Windows PowerShell without a shell wrapper. npm manages its global install location and command/PATH placement; it does not prompt for a folder or run the standalone installer. Use the release installer below to choose a folder. Native provider commands are unchanged; uninstall keeps saved accounts. The package is marked private to prevent accidental npm-registry publication; GitHub package installation still works. No dependency packages or install-time scripts are required. npm-registry publication would require choosing an available package name and explicitly publishing it.

**GitHub Releases**, without Node.js or Git:

```powershell
Invoke-WebRequest -UseBasicParsing 'https://raw.githubusercontent.com/Etriii/ai-switch/v0.1.1/get-ai-switch.ps1' -OutFile .\get-ai-switch.ps1
# Review the downloaded script, then:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\get-ai-switch.ps1 -Version v0.1.1
```

The downloader checks the versioned ZIP's SHA-256 checksum, archive paths, size and runtime manifest, then the installer asks where to put AI Switch and creates the selected folder. Press Enter to accept the default. Checksums detect corruption; trust still comes from the chosen repository/release. It retains downloaded source for recovery. Re-run for an updated tag, or omit `-Version` for the latest stable release. Choose the same installation folder when updating. Use the retained source `uninstall.ps1` to remove this installation; account records remain.

When switching from npm to the standalone installer, run `npm uninstall -g ai-switch` first so the older npm launcher does not take precedence. Saved accounts are retained.

Maintainers: `.github/workflows/release.yml` runs the full disposable suite and npm checks on Windows before packaging a matching `v<runtime version>` tag and publishing its ZIP/checksum. Manual workflow dispatch verifies/builds an artifact without publishing. Build locally with `npm run pack:release`; inspect the ignored `dist/` files. Tagging, pushing and publishing are separate actions; nothing is published by editing this checkout.

## Run and command interface

After installation, run these commands from any folder:

```powershell
ai-switch --help
ai-switch --version
ai-switch update
ai-switch update --source 'D:\projects\ai-switch'
ai-switch
ai-switch codex
ai-switch claude
```

These are the complete command forms. Installation and uninstall use separate scripts below; account actions use the picker. ExecutionPolicy Bypass is process-local; do not change persistent execution policy or profiles.

| Screen/action | Behavior |
| --- | --- |
| Root | Codex, Claude (deferred), Exit |
| Provider header | Observed native identity: saved, unmanaged, signed out or Unknown; setup problems have plain-language guidance |
| Unsupported setup | View setup instructions, Check again and Back; account actions are unavailable until the capability check passes. Instructions include the effective home and specific refusal reason |
| Saved account | Enter activates its verified identity; already active is a no-op. Duplicate labels include opaque record IDs; no account count cap |
| Save current login | Appears for a verified unmanaged login; imports its protected snapshot |
| Add account | Saves/imports an unmanaged login first or requires a separate warning/confirmation; official browser login through an established adapter |
| Remove saved account | Select one and confirm provider/label/local-only consequences; defaults to Cancel. Native login remains, becoming unmanaged if its saved record is removed |
| Refresh usage / R | Targets one account, reloads cache and explains unavailable refresh; never cycles native logins |
| Claude | Guidance to use official claude and native /usage; only Back is available. Switching and collection are deferred |
| Review pending recovery | Appears for a pending journal; explicit confirmation and adapter/process guards required |
| Back / Esc | Returns to the previous screen |

Saved accounts and actions have separate headings. The selected account shows a usage summary; U opens the full cached usage without making a query. Up/Down navigates and scrolls; Home/End and Page Up/Down move through long lists/messages; Enter selects; Esc returns; R refreshes the highlighted account or asks for one; Ctrl+C cancels and restores terminal state. Error messages are scrollable text with recovery guidance. Successful actions show a status in the picker. Login callbacks inherit terminal stdin/stdout/stderr. Help/version work with redirected I/O; interactive invocations refuse redirected input/output. Unknown is not signed out; a selected record is not native identity proof. Codex actions require the supported backend described below.

### Standard OpenAI/ChatGPT setup

`UnsupportedBackend` means the effective native configuration is outside this adapter's supported authentication mode. A custom model provider is one cause; AI Switch does not change that route automatically. For standard ChatGPT subscription accounts, back up the effective `config.toml`, close native sessions, and use these settings at the top level, before any TOML table:

```toml
model_provider = "openai"
cli_auth_credentials_store = "file"
```

Remove custom `model_providers` definitions, profiles and authentication/workspace overrides from the effective configuration. Preserve unrelated settings. Clear authentication environment overrides in the terminal running the picker. If file storage has no ChatGPT login, use the official `codex login` before saving the current login. Reopen AI Switch and choose **Check again**. The binary, process, configuration and identity checks still apply; fixing one setup issue can reveal the next prerequisite.

The global command uses the installed runtime. `ai-switch update` refreshes that copy from the latest stable GitHub release. For npm installations it installs the matching GitHub tag through npm, with lifecycle scripts disabled; Node.js, npm and Git must remain available. It verifies that the active npm global prefix owns this copy before installing. For standalone installations it reuses the checksum-verified release downloader and transactional installer with the existing destination. Remote update refuses an older release; it requires a published stable release and network access.

To install reviewed local changes before publishing, run `ai-switch update --source '<source folder>'` using the installed command. Relative folders resolve from the current directory. This explicitly installs that source revision, including an older version if selected. npm installs a copy rather than linking the checkout. Standalone updates preserve unrelated app files and current-user PATH ownership using the existing installer. Both methods retain saved accounts and leave native provider installations alone. Close other AI Switch windows before updating; restart the picker afterward. Failed updates return exit code 1; success is reported only after the installer exits successfully.

An older installed version without the update command needs one bootstrap refresh. For npm, pack the checked source with `npm pack --ignore-scripts`, then run `npm install -g --ignore-scripts '<path to the resulting .tgz>'`. For standalone, run the checked source `install.ps1` and choose the existing installation folder. Afterward, `ai-switch update` is available. Running update directly from an uninstalled checkout refuses; use the installed command.

ai-switch exit codes: 0 success/Back, 2 invalid/noninteractive invocation, 3 safety/unsupported refusal, 4 confirmed reauthentication required, 1 other failure, 130 cancellation. Action errors inside a functioning menu are displayed without closing it. Install/uninstall use 0 success/cancellation/no-op, 2 invalid arguments and 1 failure/refusal.

## Runtime, native versions and homes

Windows PowerShell 5.1 and native .NET/Windows DPAPI are required. No Node, Python, Pester or database dependency is added. Install official codex/claude separately; AI Switch never updates, wraps, replaces or changes resolution of those provider commands.

| Inspected native version | Native support |
| --- | --- |
| Codex CLI 0.172.0 | Adapter restricted to the exact inspected executable SHA-256 `3f42b12274b353ecb3ec555e6c8d0a43f6c6cb29c3a546179bc12dee4855deb6`, native-resolved user/system configuration, explicit `cli_auth_credentials_store = "file"`, default OpenAI subscription routing and no managed requirements. Other binaries/modes refuse. Custom routing remains unsupported; the picker never changes native configuration |
| Claude Code 2.1.319 | No supported mutation backend. Candidate Windows subscription file is documented, but complete identity/cache resources and a side-effect-free verifier remain unverified. Immutable session/account/home provenance is missing |
| synthetic-codex-file-cache-v1 / synthetic-claude-file-cache-v1 | Test-only injected disposable models; no production mock flag |

Environment/API key, helper, OAuth token override, profile, cloud, enterprise, managed and gateway modes are unsupported or unresolved and refuse native mutation. File presence never establishes the active backend. No file-backend override or weaker protection is forced to pass a check.

Homes use current-process absolute CODEX_HOME / CLAUDE_CONFIG_DIR, otherwise %USERPROFILE%\.codex / %USERPROFILE%\.claude. Relative overrides refuse. Persistent home variables are unchanged; different terminals may use different homes/accounts. Stable user/account/workspace dimensions establish ownership; emails and labels do not. Current native identity headers remain Unknown without a verifier.

Use accounts sequentially. Close affected native sessions/background services before mutation, reauthentication or recovery. Matching provider actors, unattributed Node hosts or an uncertain process/service census block across homes. The tool never kills/restarts them or offers force. External providers do not honor its mutex; an external writer can still race after a check.

## Install, reinstall-refresh and uninstall

Disposable installation, reinstall, uninstall and installed-runtime integration pass on Windows PowerShell 5.1. Tests use disposable runtime folders and injected PATH persistence. They do not change the real user PATH or collector setup. Keep the checked source checkout for recovery/uninstall retry.

The standalone installer asks for an installation folder, creates it if needed, and puts the runtime in its `app` subfolder. Enter an absolute local folder; spaces and environment-variable references are supported. Press Enter for the default under your local application data. Tests, planning output and native homes are not installed wholesale. Saved accounts stay in local application data regardless of the runtime location.

```powershell
# From the downloaded or checked source folder:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\install.ps1'
# Reopen the terminal, then:
ai-switch --help
ai-switch --version
```

Use `ai-switch update` for a release update, or re-run the installer after checking a local source revision and choose the same folder to refresh installed files. The installed installer defaults to its own location. For unattended installation, both `install.ps1` and the release downloader accept `-InstallDirectory`; omitting it with redirected input/output refuses without installing. Source manifest, script syntax, version output and copy hashes are validated. A complete staged tree precedes directory promotion; app\.ai-switch-install.json records installed asset hashes. Existing unrelated app files survive promotion. An unowned runtime filename collision or reparse point refuses, including new updater filenames when upgrading an original 0.1.0 installation. Reinstall intentionally replaces manifest-owned files; keep custom changes elsewhere.

Only current-user PATH changes. One canonical app entry is appended if no equivalent entry exists; raw unrelated segments, variable references and empty segments remain. A pre-existing equivalent entry is never claimed; reinstall does not duplicate it. Observed concurrent changes refuse; uncoordinated external writers can still race. Machine/provider PATH entries, profiles and the invoking process environment are untouched. An environment-change broadcast is sent; reopen the terminal to reload PATH.

```powershell
# From the retained source folder; select the installation folder when prompted:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File '.\uninstall.ps1'
```

The source uninstaller asks for the installation folder, or accepts `-InstallDirectory`. The installed uninstaller discovers its own folder. It previews every owned asset, receipt, exact PATH entry, effective Claude user key/receipt and retained accounts. Type exactly UNINSTALL to proceed; anything else cancels. Redirected I/O never confirms removal. Only unchanged manifest files and the install receipt are deleted, along with one exact installer-added PATH entry and empty owned directories. Pre-existing/equivalent or independently edited entries remain. Source, unrelated app files, native credentials/settings/history and account data remain. There is no purge command.

A changed owned runtime file refuses deletion: preserve the edit outside app, rerun the checked source installer, then uninstall. After partial removal, rerun the retained source uninstaller; install refuses a receipt marked Removing until uninstall finishes. Missing owned files are tolerated on that retry.

A pending installation journal refuses uninstall before any change or confirmation; first recover with the retained source installer. Cancellation never performs installation recovery.

### Collector preservation

Picker enable/disable remains capability-blocked. The callback bounds/parses stdin, drops token/transcript/context/cost fields and stores no raw payload. Every sample is skipped because provenance is unproven. No provider or network query is spawned. Use normal Claude activity and native /usage; do not send a model request just to obtain quota.

Existing status-line commands are refused intact on enable: preserving their stdin/stdout/working context/exit behavior through composition is unimplemented. Managed/project settings are never overwritten; complete precedence resolution remains blocked. Disable requires the same capability and refuses edited keys. Inspection never executes commands.

Uninstall uses separate conditional cleanup without enabling collection or changing authentication. A DPAPI claude\collector.owner receipt records installed and previous value/absence. Only an unchanged owned key is restored; unrelated and later unrelated settings edits survive. Legacy/fixture receipts with an existing previous key can restore it; this is not working enable-time composition. An independent replacement is retained. Corrupt/mismatched receipts or failed restoration retain runtime/evidence.

If an edited command still references app/the callback, uninstall refuses. Edit only statusLine in the effective %CLAUDE_CONFIG_DIR%\settings.json (default %USERPROFILE%\.claude\settings.json): remove all installed AI Switch invocations or replace the key with a truly independent command; preserve other keys, then retry. A literal callback filename is conservatively treated as a possible reference, including relative/shell-variable/short-name invocations. Restore the original home override if the receipt targets another home. Never delete a receipt to bypass refusal. Cleanup does not inspect project/managed settings; their owners must remove any independently added runtime invocations before deleting their target.

## Quota and protection limits

Observations belong to one verified account. Codex helpers parse returned buckets, primary/secondary windows, actual durations, valid percentages and reset instants. Missing/malformed is Unknown. Failure retains previous successful data/time with its error. Codex older than five minutes is Stale; Claude is always Cached / Last observed, with age. Identical Claude payloads do not advance meaningful sample time. Passed resets show Needs refresh, never an inferred refill. Another device can consume allowance after any sample.

Codex R/Refresh queries one inactive saved user in a private disposable native home. Native account/rate-limit identities and the credential's login-owner generation must match before accepting quota or promoting rotated credentials. Active-user refresh, including another workspace for that user, refuses: rotating that login's tokens from an isolated process could invalidate the untouched native login. Missing login-owner generations also refuse. Failures retain the last observation. Pending recovery retains isolated credentials until safe promotion/cleanup; do not delete its journal or private `.codex-login-<id>` directory. There is no account cycling, automatic refresh, daemon or all-account live guarantee. Claude cannot accept any sample; parsing fixtures are not collector acceptance.

Codex Add/Reauthenticate runs official `codex login` in an empty, private disposable home because this CLI revokes the previous login in its target home. After successful credential-derived identity checks, the existing transaction owner activates only `auth.json`. Settings/history stay in the normal home. Cancellation preserves the previous native login. Temporary native credential files inherit the private directory ACL; saved snapshots/journals use DPAPI. Interrupted disposable homes remain private recovery evidence until the provider is closed and journal recovery succeeds. Local JWT identity parsing follows the native format; it is not an online signature/validity check or proof that a server still accepts an old token.

Stores: %LOCALAPPDATA%\AI Switch\codex and \claude. Opaque IDs name complete DPAPI CurrentUser records; account journals and collector receipts are also encrypted under restrictive user/SYSTEM ACLs. Native credentials keep provider formats/protection. No whole native home or shared settings file is saved as an account. Ordinary output, metadata and package evidence must not contain credentials or raw provider/status-line output.

DPAPI depends on the Windows user/platform: records are not portable backups, secure erasure or protection from malware running as you. Corrupt/unknown/undecryptable records refuse mutation; do not replace them with an empty store. Preserve the original encrypted files and Windows identity. Local removal never signs out, revokes credentials or deletes native state. Uninstall retains records/recovery. Manual retained-data deletion permanently discards local switch-back/recovery copies and cannot undo server revocation.

## Recovery

Account journal: %LOCALAPPDATA%\AI Switch\<provider>\pending.journal. Further credential mutations block until explicitly recovered; help/version remain available. In the provider picker choose Review pending recovery and confirm only after reviewing the provider/state. Equivalent implemented APIs:

```powershell
Import-Module '.\src\AiSwitch.psm1' -Force
Get-AiProviderCapability -Provider codex
Get-AiPendingRecovery -Provider codex
# User-run only with a supported adapter, process checks and explicit approval:
Restore-AiPendingOperation -Provider codex -Confirm
# Substitute claude for the other provider.
```

Codex recovery uses the same supported-backend/process guards. Claude recovery still refuses. There is no recovery CLI subcommand or conflict override.

| State | Explicit recovery |
| --- | --- |
| Prepared backup / unverified partial writes | Validate before/after content and permissions; restore only owned changes, including original absence |
| NativeVerified / Promoting | Require unchanged verified native state; finish revision-checked record promotion idempotently |
| Completed, cleanup interrupted | Clean journal without replaying native writes |
| External writer / permissions conflict | Preserve current state and encrypted evidence; refuse blind rollback |
| Corrupt, incompatible or undecryptable record/journal | Refuse mutation; retain evidence; no plaintext fallback |

Do not delete journals, edit native files or retry switches around a conflict. Close affected sessions and preserve protected provider data/current native state for diagnosis without copying credentials into ordinary logs. A separately authorized official login may ultimately be needed. Local rollback cannot reverse server-side revocation or guarantee reuse of an invalidated refresh token. Offline/429/quota exhaustion/token age alone are not reauthentication proof; keep saved records. Mismatched reauthentication must not replace another saved identity.

Installation recovery uses `install.pending.json`, `.app-stage-<id>` and `.app-backup-<id>` in the selected installation folder. Re-run the checked source installer and choose the same folder: it discards interrupted staging only while the old app is unchanged, restores a moved old runtime before promotion, or finishes verified promotion cleanup. Source/version mismatch or copy failure preserves the old runtime when recovery succeeds. External changes, unreadable state and cleanup failure retain evidence and refuse. Do not manually rename/delete artifacts; retain source and trees for diagnosis. A PATH failure after promotion can leave a coherent installed app; rerun the source installer to recheck/add its missing entry.

Provider upgrades require renewed version-bound backend/resource/auth precedence, identity, login-side-effect and refresh-ownership proof before enabling adapters. Revalidate Claude provenance/settings precedence. Unknown mode/schema stays unsupported. Do not force a weaker backend or transplant DPAPI records across users as a repair.

## Verification and live acceptance

Implemented disposable commands, from the project root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area Install
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area Update
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area All
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\check-syntax.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area Codex
npm test
# Existing focused areas:
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area Core
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area PickerUsage
```

All composes Core, Codex, PickerUsage, Install, Update and an installed-copy two-provider synthetic journey. Claude synthetic coverage remains as a regression safeguard; it does not enable the deferred provider. Homes, settings/PATH persistence, providers/processes and login outcomes are synthetic internal injections. Actual DPAPI/ACL/mutex behavior is separate platform proof. No real user installation occurs in these suites. Fake cancellation uses child exit 130. Failed runs retain unique ai-switch-test-* temporary roots; success removes only validated owned roots after all checks. npm tests also exercise self-update from a local source folder in a disposable npm prefix, with offline mode and lifecycle scripts disabled. Release metadata and command routing use fixtures; live GitHub download/update is separate acceptance.

Live OAuth, native switching/recovery/rotation, authenticated quota, standalone user installation and real settings/PATH edits remain NOT_RUN. The package RUNBOOK.md delivers the user-run Codex checklist, switch-back and recovery steps. Begin only when the target terminal has a supported capability and no affected native actors. The inspected host's custom route remains unsupported; do not overwrite that configuration just to pass a check. Save the original supported account and record its ID/home privately before adding another. Stop on the first native-state risk and preserve evidence. Claude real-account/collector testing is deferred.
