# AI Switch account core

Windows PowerShell 5.1 source foundation for protected local Codex and Claude account records. **Native save/login/switch/remove is blocked for both providers.** No supported native credential backend or complete read-only identity/resource contract has been established. The fixture models are not native adapters.

Run from source:

```powershell
.\ai-switch.cmd --help
.\ai-switch.cmd --version
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\run-tests.ps1 -Area Core
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\tests\check-syntax.ps1
```

Only help/version and argument validation are delivered at the command line. Root/provider invocations report the pending picker or reject redirected input/output. No installation, usage collection, browser login, PATH change or persistent configuration change is performed. No runtime dependencies beyond Windows PowerShell/.NET are added.

The core coordinates save/import, official-login adapter callbacks, selected reauthentication, activation/no-op, refresh-state reconciliation and confirmed local removal. The disposable tests simulate two subscription providers with a credential file and an auth-owned field in a shared JSON file. They also exercise larger saved-account lists. The public module has no fixture/mock-mode flag.

## Native capability limits

Codex 0.172.0 on the inspected host selects a custom provider. Managed routing and the effective file/keyring backend remain unverified. Tagged Codex source also shows that browser login clears existing auth before login completes. The switcher must not infer ownership from an auth.json file.

Claude Code 2.1.319 documents Windows file credentials, but the complete installed identity/cache resources and a side-effect-free identity verifier remain unverified. Environment, helper, profile, cloud and gateway credentials are outside the supported subscription scope. The application never copies a whole native home or restores a whole shared settings file as an account record.

Native adapter factories refuse mutation before accessing credentials or creating an account store. Future adapter work must resolve every native resource, auth precedence, stable user/account/workspace dimensions, refresh state, managed restrictions, login side effects and verification behavior. Different terminal environment overrides can select different native homes/accounts. A provider upgrade requires renewed capability evidence.

## Storage and recovery contract

The intended store is `%LOCALAPPDATA%\AI Switch\<provider>`, separate from source and future installation. Records use random IDs. Complete records, journals and application staging copies use CurrentUser DPAPI and private user/SYSTEM ACLs. There is no plaintext fallback or ordinary credential index. Native file resources use native formats; the fixture transaction model stages replacement files beside native resources under their required ACLs. No real credential is used by tests.

DPAPI records are tied to the Windows user/platform. They are not portable backups, secure erasure, or protection from code already executing as that user. Record removal deletes only the saved copy. It never calls logout, revokes credentials or deletes native state.

Mutations share one cross-process mutex per Windows user/provider across homes. Process/service uncertainty blocks mutation. External providers do not honor this lock, so an external process can race even after the final recheck. Content and permission fingerprints detect observed changes; a conflict preserves the journal and refuses blind rollback.

The future UI can call these public module APIs:

```powershell
Import-Module .\src\AiSwitch.psm1
Get-AiProviderCapability -Provider codex
Get-AiPendingRecovery -Provider codex
Restore-AiPendingOperation -Provider codex -Confirm
```

Recovery requires explicit confirmation and a verified native adapter; it currently refuses both providers. It does not bypass capability or process guards. Help/version remain usable regardless of a pending journal. Other exported operations are `Get-AiSavedAccount` and `Invoke-AiAccountOperation`; their native account paths also refuse. There is no public CLI recovery subcommand.

| Protected transaction state | Explicit recovery behavior |
| --- | --- |
| Prepared backup / unverified partial writes | Check every resource against recorded before/after states; restore only owned writes, including original absence |
| NativeVerified / Promoting | Require unchanged verified native state; finish revision-checked, idempotent record promotion |
| Completed, cleanup interrupted | Remove the completed journal; do not replay native writes |
| External edit / permissions conflict | Preserve current state and protected evidence; refuse automatic rollback |
| Corrupt, unknown or undecryptable record/journal | Refuse mutation; preserve evidence; never overwrite with an empty store |

Do not delete a journal or edit native files to bypass a refusal. Preserve the protected store and current native state for diagnosis. Rollback does not undo server-side revocation. There is no implemented conflict override or automatic repair; a separately authorized native login may ultimately be necessary.

## Verification boundary

Core tests use disposable targets, actual Windows DPAPI/ACLs and synthetic `synthetic-codex-file-cache-v1` / `synthetic-claude-file-cache-v1` models. They use child PowerShell processes for inherited-I/O fake-login exits, lock contention and abrupt interruption. Only owned disposable children are terminated. Native provider sessions and services are never killed or restarted.

The runner retains failed fixture runs under a unique `ai-switch-test-*` temporary directory. Successful runs remove disposable evidence only after asserting recovery/conflict behavior. Synthetic native credential files are fixture inputs, not ordinary logs. The runner redacts unexpected diagnostics and reports source locations. Only `Core` is implemented; other test areas fail with exit 2.

Live OAuth, native switching/refresh, actual keyboard interaction, usage and installation remain NOT_RUN. The accepted package's PROGRESS.md contains the versioned capability investigation, executed commands, failures, proof limits and source hashes. Account switching is not operational.
