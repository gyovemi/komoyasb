# Audit Tecnico Completo — Komoyasb

**Data dell'audit:** 2026-11-29  
**Ambito:** Analisi statica e verifiche read-only su PowerShell/script, configurazioni e temi, crate Rust (`runner/` e `ui/src-tauri/`), frontend React/TypeScript (`ui/`), pipeline CI/CD (`.github/`), igiene del repository e documentazione (`README.md`, `CHANGELOG.md`, `SECURITY.md`, `docs/*.md`).  
**Modalità:** Read-only (nessuna modifica a file di codice, nessuna esecuzione di script di installazione/disinstallazione sul sistema host).

---

## 1. Sommario Esecutivo

**Valutazione complessiva:** **Rischio Alto / Non pronto per il rilascio nello stato attuale.**

Il progetto presenta un'architettura ambiziosa e ben concepita nelle intenzioni (separazione tra provisioning PowerShell, runner standalone Rust `komoyasb-run`, Control Center Tauri + React/TS, meccanismo di dry-run tramite `DryRunContext` e test di sicurezza host), ma soffre di **disallineamenti critici tra moduli**, **errori di compilazione garantiti nei crate Rust** (non rilevati localmente per assenza della toolchain Cargo sull'host di verifica), **bypass dei confini di sicurezza/sandbox**, **modifiche involontarie sotto `-DryRun`** e **un forte debito documentale e di CI/CD**.

### Punti di forza osservati
- **Gate di sicurezza statica dedicati:** presenza di `tests/verify-host-safety.ps1` (23 file controllati, 0 violazioni secondo le sue regole correnti) e `scripts/Test-SecurityAndRootless.ps1` (18 asserzioni di sicurezza statiche).
- **Frontend tipizzato e testato in isolamento:** `npx tsc --noEmit` (0 errori), `npx vite build` (build completata) e `pnpm run test` (52 file, 382 test passati sotto mock Tauri) risultano verdi.
- **Scritture atomiche e policy Tauri minimali:** implementazione dedicata della scrittura atomica (`ui/src-tauri/src/utils/atomic_write.rs`) e capability Tauri `default.json` ristretta a `core:default`.
- **Analisi AST PowerShell pulita:** tutti i 41 file `.ps1`/`.psm1` analizzati risultano sintatticamente validi (`0` errori di parsing) e i 9 file JSON/XML verificati sono validi.

### Rischi principali
1. **Impossibilità di compilare e testare i crate Rust:** `runner/` (`AUD-001`) e i test di integrazione di `ui/src-tauri/` (`AUD-002`) contengono errori di firma/tipo che impediscono la compilazione.
2. **Corruzione UTF-8 e panic a runtime:** il motore di rendering template in `runner/src/render.rs` corrompe caratteri multi-byte UTF-8 e può andare in panic su slice non allineati (`AUD-003`).
3. **Bypass di confini sandbox/filesystem e input non validati:** `SandboxContext::remap_path`, `validate_safe_path`, `restore_backup`, `uninstall.ps1`, `DryRunContext.psm1` e i comandi IPC PowerShell espongono varchi di path traversal, sovrascrittura file da manifest o injection di parametri (`AUD-004`–`AUD-006`, `AUD-008`–`AUD-011`).
4. **Falso senso di sicurezza nei test e nel dry-run:** `bootstrap.ps1 -DryRun` esegue comunque `git pull`/`Remove-Item`/`git clone` (`AUD-009`), `bootstrap.ps1` esegue archivi remoti senza checksum se `.sha256` manca (`AUD-010`), e `Invoke-AllTests.ps1` fabbrica risultati `PASS` con conteggi hardcoded quando mancano i runner (`AUD-022`).
5. **Pipeline di release e igiene build fragili:** `Cargo.lock` mancante (`AUD-023`), doppio lockfile JS divergente (`AUD-016`), script `lint` rotto (`AUD-015`), e `release.yml` che salta la CI completa e cerca l'installer NSIS nel path errato (`AUD-021`).

### Conteggio Finding per Severità (deduplicati)

| Severità | Conteggio | ID |
| --- | ---: | --- |
| **Critica** | 3 | `AUD-001` – `AUD-003` |
| **Alta** | 21 | `AUD-004` – `AUD-024` |
| **Media** | 30 | `AUD-025` – `AUD-054` |
| **Bassa** | 13 | `AUD-055` – `AUD-067` |
| **Informativa** | 2 | `AUD-068` – `AUD-069` |
| **Totale** | **69** | *(consolidati da 73 segnalazioni degli auditor)* |

---

## 2. Panoramica Architettura & Stack

Il repository è organizzato in quattro livelli principali:

1. **Provisioning PowerShell, Configurazioni & Temi (`bootstrap.ps1`, `install.ps1`, `uninstall.ps1`, `build-release.ps1`, `scripts/`, `configs/`, `themes/`, `tests/`):**
   - Moduli condivisi in `scripts/lib/` (`Environment.psm1`, `TemplateEngine.psm1`, `DryRunContext.psm1`) per rilevamento ambiente, rendering template `{{...}}` e virtualizzazione dry-run.
   - Orchestrazione di Komorebi (`configs/komorebi/`), WHKD (`whkdrc`), YASB (`configs/yasb/` e widget PowerShell in `configs/yasb/widgets/`), FluentFlyout, Flow Launcher e Windhawk (`configs/shell/windhawk/*.wh.cpp`).
   - Profili prestazioni in `performance.json` e `scripts/Set-PerformanceProfile.ps1` / `scripts/Set-OsPerformance.ps1`, più sandbox Windows/locale in `scripts/Start-InstallSandbox.ps1` e `scripts/sandbox/`.
2. **Runner Standalone Rust (`Cargo.toml`, `runner/`):**
   - Workspace member `komoyasb-run` (`version = "1.0.0"`, `edition = "2021"`).
   - Embedda `configs/`, `themes/` e `performance.json` tramite `include_dir` (`runner/src/assets.rs`), gestisce CLI, rendering template, servizi/processi Windows (`komorebi`, `whkd`, `yasb`, `Flow.Launcher`) e registro HKCU Run.
3. **UI Control Center (`ui/` + `ui/src-tauri/`):**
   - Frontend React 19 + TypeScript 5.7 + Vite 6 + Tailwind CSS 3 (`ui/src/`), testato con Vitest 5 e Testing Library.
   - Backend Tauri v2 (`komoyasb-control-center`, `version = "1.0.0"`) con 37 comandi IPC registrati in `ui/src-tauri/src/lib.rs:29-78` per gestione temi, tiling, statusbar, mod, prestazioni, servizi, backup e dry-run.
4. **CI/CD & Documentazione (`.github/`, `docs/`, file root):**
   - Due workflow GitHub Actions (`.github/workflows/ci.yml`, `.github/workflows/release.yml`), configurazione Dependabot (`.github/dependabot.yml`), e documentazione architetturale/operativa estesa in `docs/*.md`.

---

## 3. Stato Build, Test e Strumenti

Di seguito sono riportati esclusivamente i comandi effettivamente eseguiti sull'ambiente di audit e i relativi risultati osservati.

| Area | Comando / Verifica eseguita | Esito | Output / Dettagli osservati |
| --- | --- | --- | --- |
| **PowerShell (Host-Safety)** | `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/verify-host-safety.ps1` | **PASS** | Exit `0`: `Checked 23 PowerShell files across repository. [PASS] Zero host-safety violations detected.` |
| **PowerShell (AST Parse)** | `[System.Management.Automation.Language.Parser]::ParseFile` su tutti i `.ps1`/`.psm1` (esclusi `node_modules`, `.git`, `target`) | **PASS** | Exit `0`: `AST Checked: 41 files, Errors: 0`. |
| **Config JSON / XML** | `ConvertFrom-Json` su `performance.json`, `themes/*.json`, `configs/komorebi/komorebi.json`, `configs/polish/fluentflyout_config.json`, `configs/shell/flow_settings.json`; `[xml]` su `configs/shell/flow_theme.fluent` | **PASS** | Exit `0`: tutti i 9 file risultano sintatticamente validi. |
| **PowerShell (Unit Pester 3.4.0)** | `Invoke-Pester -Script 'tests/unit/Test-DryRunContext.Tests.ps1' -PassThru` | **FAIL** | `TotalCount: 3, PassedCount: 0, FailedCount: 3, SkippedCount: 0` (Pester 3.4.0 `ConvertTo-FailureLines` solleva `ParameterBindingValidationException` su `First`). |
| **Frontend (Typecheck)** | `npx tsc --noEmit` (in `ui/`) | **PASS** | Exit `0` (`TSC_EXIT:0`, 0 diagnostiche). |
| **Frontend (Test Suite)** | `pnpm run test` (`vitest run`, in `ui/`) | **PASS** (con mock Tauri) | Exit `0` (`TEST_EXIT:0`): **52** file di test passati, **382** test passati (`22.54s`). Nota: il pre-check offline delle dipendenze pnpm ha segnalato `ERR_PNPM_FETCH_403` (`verifyDepsBeforeRun`). |
| **Frontend (Lint)** | `pnpm run lint` (`eslint .`, in `ui/`) | **FAIL** | Exit `1` (`LINT_EXIT:1`): `'eslint' is not recognized as an internal or external command`. |
| **Frontend (Build Vite)** | `npx vite build` (in `ui/`) | **PASS** | Exit `0` (`BUILD_EXIT:0`, `4.80s`; warning chunk `dist/assets/index-zWNFreDP.js` `517.32 kB > 500 kB`). |
| **Git Working Tree** | `git status --short` | **Pulito** | Nessuna modifica locale preesistente. |

### Strumenti non disponibili e verifiche non eseguite
- **Rust (`cargo`, `rustc`, `rustup`):** **NON installati** sull'host (`CommandNotFoundException`; assente in `%USERPROFILE%\.cargo\bin`, `Program Files\Rust`, `scoop\shims`, `chocolatey\bin`; assenti `Cargo.lock` e `target/`). Non è stato quindi possibile eseguire `cargo check`, `cargo clippy` o `cargo test` (i difetti `AUD-001` e `AUD-002` derivano da ispezione statica e producono errori di compilazione garantiti; `AUD-008` è marcato come *inferito* dall'API di `include_dir 0.7`).
- **Pester 5.5+ e `PSScriptAnalyzer`:** **NON installati** (sull'host PS `5.1.26100.9818` è presente solo `Pester 3.4.0`). Le suite Pester v5 in `tests/powershell/*.Tests.ps1` non sono eseguibili con Pester 3.4.0.
- **Test PowerShell esclusi per sicurezza:** `Bootstrap.Tests.ps1`, `BumpVersion.Tests.ps1` e `Test-FullDryRun.ps1` sono stati intenzionalmente **saltati** perché l'analisi statica ha rilevato percorsi che mutano l'host o il repository live (`git pull` in `bootstrap.ps1` e sovrascrittura dei manifest reali in `BumpVersion.Tests.ps1`).

---

## 4. Finding Dettagliati

### Severità Critica

#### [AUD-001] Errore di compilazione garantito nel crate `runner` per firme API e tipi disallineati
- **Area:** Rust Runner (`runner/`)
- **File e righe:** `runner/src/main.rs:76,99,102-106,187,189-193,198,203`; `runner/src/cli.rs:188`; `runner/src/config.rs:46-47,84-102,268-272,320`; `runner/src/render.rs:456-465`; `runner/tests/test_dryrun.rs:55-58`
- **Evidenza osservata:**
  1. `main.rs:99,187` accede a `paths.state_root`, ma la struct `RuntimePaths` (`config.rs:84-102`) non possiede alcun campo `state_root`.
  2. `main.rs:102-106,189-193` invoca `RuntimeConfig::load(&paths, opts.theme.as_deref(), opts.profile.as_deref())`, mentre `RuntimeConfig::load` (`config.rs:268-272`) accetta `(theme_override: Option<&str>, profile_override: Option<&str>, sandbox_root: Option<&Path>)`.
  3. `main.rs:198,203` effettua pattern matching su `render::SyncStatus::DryRunWouldWrite` e `DryRunWouldSkip`, varianti inesistenti in `render.rs:456-465` (che definisce `Written`, `Unchanged`, `DryRunWrite`, `Error(String)`).
  4. `cli.rs:188` costruisce `RunnerError::PathTraversal(path)` passando un `PathBuf`, ma `config.rs:46-47` definisce `PathTraversal(String)`.
  5. `config.rs:320` (nei test unitari) usa `include_str!("../performance.json")`, puntando a `runner/performance.json` (inesistente; il file è in root `../../performance.json`).
  6. `runner/tests/test_dryrun.rs:55-58` verifica `ledger_val.get("generated_at").is_some()`, mentre `render::DryRunLedger` (`render.rs:501-507`) serializza il campo `timestamp`.
- **Impatto:** Il binario `komoyasb-run` e i relativi test non compilano; anche dopo aver corretto la compilazione, `test_dryrun.rs` fallirebbe sull'asserzione del ledger.
- **Raccomandazione di fix:** Allineare `main.rs` ai campi effettivi di `RuntimePaths` (`effective_state_root`), alla firma di `RuntimeConfig::load(theme, profile, sandbox)` e alle varianti `SyncStatus::DryRunWrite`/`Unchanged`; passare `raw` (`String`) a `RunnerError::PathTraversal`; correggere il path in `config.rs:320` usando `include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../performance.json"))`; aggiornare `test_dryrun.rs:55-58` su `timestamp`.

#### [AUD-002] Errore di compilazione garantito nel test di integrazione Tauri `system_commands.rs`
- **Area:** Backend Tauri (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/tests/system_commands.rs:147`; `ui/src-tauri/src/commands/system.rs:819-823`
- **Evidenza osservata:** `system_commands.rs:147` chiama `apply_sync_theme(state, true).await` con 2 argomenti, mentre la firma di `apply_sync_theme` (`system.rs:819-823`) richiede 3 parametri: `(state, dry_run: bool, no_admin: Option<bool>)`.
- **Impatto:** `cargo test` sul crate `komoyasb-control-center` fallisce in compilazione.
- **Raccomandazione di fix:** Aggiornare la chiamata in `system_commands.rs:147` a `apply_sync_theme(state, true, None).await` e aggiungere un test dedicato per `no_admin = Some(true)`.

#### [AUD-003] Corruzione UTF-8 multi-byte e panic da byte-slicing nel renderer dei template
- **Area:** Rust Runner (`runner/`)
- **File e righe:** `runner/src/render.rs:83-92,281-315,337-349`
- **Evidenza osservata:**
  1. `replace_tokens` (`render.rs:306,310`) copia i byte esterni ai token tramite `out.push(bytes[i] as char); i += 1;`. Qualsiasi carattere UTF-8 multi-byte (es. icone Nerd Font o simboli Unicode nei template YASB `config.yaml.template` / `styles.css.template`) viene interpretato byte per byte come Latin-1 e ri-codificato in UTF-8 corrotto (mojibake).
  2. `validate_no_leftover_tokens` (`render.rs:341`) esegue `&rendered[start..std::cmp::min(start + 64, rendered.len())]` su offset di byte grezzi, causando un panic se `start + 64` cade dentro un carattere multi-byte.
  3. `parse_hex_color` (`render.rs:84-90`) controlla `hex.len() != 6` e poi affetta `&hex[0..2]` senza verificare `hex.is_ascii()`, andando in panic su stringhe non-ASCII lunghe 6 byte.
- **Impatto:** Configurazioni corrotte alla prima presenza di caratteri Unicode/Nerd Font e possibili crash a runtime su errori di rendering o colori malformati.
- **Raccomandazione di fix:** Iterare su `char_indices()` o accodare direttamente slice UTF-8 validi `&template[i..next]` in `replace_tokens`; usare `.chars().take(64).collect::<String>()` in `validate_no_leftover_tokens`; richiedere `hex.is_ascii()` in `parse_hex_color`.

---

### Severità Alta

#### [AUD-004] Bypass `..` e mismatch prefissi UNC in `SandboxContext::remap_path`
- **Area:** Backend Tauri (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/utils/sandbox.rs:117-155`
- **Evidenza osservata:** Alla riga 129, `if original_path.starts_with(sandbox_root) { return original_path.to_path_buf(); }` effettua un confronto puramente lessicale *prima* di sanificare i componenti `..`. Un percorso come `<sandbox_root>\..\..\Windows\...` soddisfa `starts_with(sandbox_root)` e viene restituito integro, aggirando il filtro `Component::Normal` alle righe 147-154. Inoltre `strip_prefix(&self.live_working_dir)` (riga 134) e `strip_prefix(&home_path)` (riga 141) falliscono se uno dei due percorsi possiede il prefisso verbatim `\\?\`.
- **Impatto:** Evasione dal contenimento sandbox per path relativi con `..` prefissati da `sandbox_root`; rimappatura errata sotto `sandbox_root\<drive>\...` per percorsi UNC verbatim.
- **Raccomandazione di fix:** Rifiutare/normalizzare `Component::ParentDir` prima del controllo di prefisso e rimuovere i prefissi `\\?\` da entrambi i lati prima di `starts_with` e `strip_prefix`.

#### [AUD-005] `allowed_roots` troppo ampi, mancata canonicalizzazione di path inesistenti in `validate_safe_path` e fiducia cieca nel manifest in `restore_backup`
- **Area:** Backend Tauri (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/utils/validator.rs:180-195,217-275`; `ui/src-tauri/src/commands/system.rs:1061-1101`
- **Evidenza osservata:**
  1. `get_default_allowed_roots` (`validator.rs:244-262`) autorizza l'intera `%APPDATA%` e `%LOCALAPPDATA%` invece delle sole sottocartelle gestite (`komoyasb`, `FlowLauncher`, ecc.), includendo Startup, profili browser e credenziali.
  2. `validate_safe_path` (`validator.rs:180-195`) canonicalizza solo se `path.exists()` (ripiegando su `strip_unc_prefix` se `canonicalize` fallisce). Per file non ancora esistenti (salvataggio nuovi temi, restore di file eliminati), eventuali junction/symlink negli antenati non vengono risolti.
  3. `restore_backup` (`system.rs:1074-1097`) legge `Backup` e `Original` da `manifest.json` e li valida solo contro `allowed_roots`: un manifest alterato privo di `..` può leggere qualsiasi file dentro `repo_root`/`%APPDATA%` e sovrascrivere qualsiasi file dentro `%APPDATA%`/`%LOCALAPPDATA%`.
- **Impatto:** Indebolimento dei confini di isolamento del filesystem; potenziale sovrascrittura arbitraria dentro le directory profilo utente.
- **Raccomandazione di fix:** Restringere `get_default_allowed_roots` alle sole directory applicative; canonicalizzare l'antenato esistente più vicino quando `!path.exists()` fallendo in sicurezza (fail-closed) su errore; confinare `backup_source_path` strettamente dentro `target_snapshot_dir` in `restore_backup`.

#### [AUD-006] Input IPC non validati verso PowerShell ed enforcement incoerente di sandbox e dry-run
- **Area:** Backend Tauri (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/commands/system.rs:429-478,594-638,762-791,819-852`; `ui/src-tauri/src/commands/performance.rs:493-551`; `ui/src-tauri/src/utils/validator.rs:279-307`
- **Evidenza osservata:**
  1. `run_install_provisioning` (`system.rs:434,475-478`) ed `execute_full_dryrun` (`system.rs:596,635-638`) passano il parametro `theme: Option<String>` direttamente a `powershell.exe -File install.ps1 -Theme <val>` senza `validate_safe_name`; `apply_sync_theme` (`system.rs:846-850`) passa il contenuto non validato di `.current_theme`.
  2. `validate_safe_name` (`validator.rs:299`) accetta `-` e `.` iniziali (es. `"-Force"`, `"."`), permettendo a `service_action` (`system.rs:767-781`) di passare `-Service -Force` a `watchdog.ps1`.
  3. `service_action` (`system.rs:790`), `apply_sync_theme` (`system.rs:852`) e `set_performance_profile` (`performance.rs:551`) passano `is_sandboxed = false` a `run_powershell_script(..., false)` anche quando `state.sandbox.is_sandboxed == true` (diversamente da `mods.rs:204`), e con `dry_run = true` + `sandbox_path = None` passano `-DryRun` senza `-SandboxRoot` (usando `unwrap_or("")` su path non UTF-8 alle righe `system.rs:834` e `performance.rs:535`).
- **Impatto:** Rischio di injection di parametri PowerShell via `-Theme` o `-Service` ed esecuzione reale di `powershell.exe` durante sessioni sandboxed.
- **Raccomandazione di fix:** Validare `theme` con `validate_safe_name` vietando `-` e `.` iniziali; applicare una allowlist esplicita per i servizi in `service_action` (`komorebi`, `whkd`, `yasb`, `watchdog`, `all`); imporre sempre un `SandboxRoot` valido in modalità dry-run e propagare errori su path non UTF-8.

#### [AUD-007] Path eseguibile non quotato nel registro `HKCU\...\Run` e `--unregister-startup` non idempotente
- **Area:** Rust Runner (`runner/`)
- **File e righe:** `runner/src/privilege.rs:88-95,106-137,139-169`
- **Evidenza osservata:** `register_hkcu_startup` (`privilege.rs:89-94`) scrive il path grezzo di `exe_path` nella chiave `HKCU\Software\Microsoft\Windows\CurrentVersion\Run` senza doppi apici. Inoltre `reg_delete_value` (`privilege.rs:152-167`) gestisce `ERROR_FILE_NOT_FOUND` su `RegOpenKeyExW`, ma non su `RegDeleteValueW`.
- **Impatto:** Ambiguità nella risoluzione del path di avvio su Windows se l'eseguibile risiede in una directory con spazi; `--unregister-startup` fallisce se la voce è già assente.
- **Raccomandazione di fix:** Racchiudere `path_str` tra virgolette (`format!("\"{path_str}\"")`) prima di `reg_set_string` e trattare `ERROR_FILE_NOT_FOUND` (`0x80070002`) da `RegDeleteValueW` come `Ok(())`.

#### [AUD-008] Possibile doppio prefisso delle directory asset nidificate in `extract_dir` *(inferito via analisi statica)*
- **Area:** Rust Runner (`runner/`)
- **File e righe:** `runner/src/assets.rs:61-82`; `runner/tests/test_assets.rs:26-65`
- **Evidenza osservata:** `extract_dir` (`assets.rs:70`) calcola `dest = base.join(subpath).join(file.path())` mentre passa ricorsivamente `next_subpath = format!("{}/{}", subpath, sub_name)` alle righe 79-80. *Nota di verifica: in base all'API di `include_dir 0.7` (non compilato su questo host per assenza di `cargo`), `file.path()` è relativo alla radice della macro (es. `komorebi/komorebi.json.template`), il che produrrebbe `configs/komorebi/komorebi/komorebi.json.template` invece di `configs/komorebi/komorebi.json.template`.*
- **Impatto:** Se confermato in compilazione, `extract_embedded_defaults` estrae tutti i file e wallpaper nidificati in path duplicati, rompendo `test_assets.rs`, `test_render.rs` e l'estrazione al primo avvio.
- **Raccomandazione di fix:** Usare `base.join(subpath).join(rel.file_name().unwrap_or_default())` oppure eliminare l'accumulo di `next_subpath` e unire `file.path()` direttamente al prefisso radice (`configs` / `themes`).

#### [AUD-009] `bootstrap.ps1` muta `$InstallDir` (`git pull` / `Remove-Item` / `git clone`) prima di inoltrare `-DryRun`
- **Area:** PowerShell Provisioning (`bootstrap.ps1`)
- **File e righe:** `bootstrap.ps1:45-46,110-132,249-269`; `scripts/Test-FullDryRun.ps1:986,1001`; `tests/powershell/Bootstrap.Tests.ps1:179`
- **Evidenza osservata:** `-DryRun` non è dichiarato tra i parametri di `bootstrap.ps1`, ma viene raccolto in `$ForwardArgs` e passato a `install.ps1` solo alle righe 265-269. Le righe 114 (`git -C $InstallDir pull --ff-only`), 122 (`Remove-Item -LiteralPath $InstallDir -Recurse -Force -ErrorAction SilentlyContinue`), 128 (`git clone ...`) e 146-232 vengono eseguite prima senza alcuna guardia. Sia `Test-FullDryRun.ps1:986,1001` che `Bootstrap.Tests.ps1:179` invocano `bootstrap.ps1 -InstallDir $repoRoot -DryRun`, innescando un `git pull` sul repository reale.
- **Impatto:** `-DryRun` non impedisce mutazioni live su Git e filesystem (e un `$InstallDir` non-git viene cancellato ricorsivamente alla riga 122).
- **Raccomandazione di fix:** Dichiarare esplicitamente `[switch]$DryRun` (o ispezionare `$ForwardArgs` per `-DryRun`/`-WhatIf` prima della riga 110), proteggere tutte le operazioni Git/FS/rete e inoltrare `-DryRun` esplicitamente.

#### [AUD-010] `bootstrap.ps1` esegue archivi remoti non verificati in assenza di checksum e `README.md` raccomanda `irm | iex`
- **Area:** PowerShell Provisioning & Docs (`bootstrap.ps1`, `README.md`)
- **File e righe:** `bootstrap.ps1:146-168,265-269`; `README.md:37-44`; `docs/SECURITY_ROOTLESS_ARCHITECTURE.md:49`
- **Evidenza osservata:** Quando `git` non è presente, `bootstrap.ps1` scarica `$zipUrl`, tenta di scaricare `$zipUrl.sha256` dalla stessa origine (righe 150-160; per archivi GitHub `archive/refs/heads/*.zip.sha256` non esiste e il `catch {}` sopprime l'errore) e, se `$checksumToVerify` è vuoto, procede a estrarre ed eseguire `install.ps1` con `-ExecutionPolicy Bypass`. Parallelamente `README.md:37-44` promuove ancora `irm ... | iex`, contraddicendo `docs/SECURITY_ROOTLESS_ARCHITECTURE.md:49`.
- **Impatto:** Esecuzione di codice PowerShell arbitrario non verificato in caso di archivio alterato, MITM o `-RepoUrl` non fidato.
- **Raccomandazione di fix:** Richiedere `-ExpectedSha256` (o verifica su release checksum/firma), fallendo in modalità fail-closed salvo esplicito switch di opt-out; sostituire gli esempi `iex` nel `README.md` con download-ispezione-verifica.

#### [AUD-011] `uninstall.ps1`: bypass di confine per prefisso su `$BackupDir` e sovrascrittura arbitraria tramite `manifest.json`
- **Area:** PowerShell Provisioning (`uninstall.ps1`)
- **File e righe:** `uninstall.ps1:216-227,255-298`
- **Evidenza osservata:**
  1. Alle righe 219-220, `$canonicalSelected.StartsWith($canRoot, [System.StringComparison]::OrdinalIgnoreCase)` manca del separatore di directory finale, consentendo a `C:\Users\alice_evil` di superare il controllo per `C:\Users\alice`.
  2. Alle righe 262-263, i path `Original` letti da `manifest.json` sono filtrati solo per sottostringhe `..` (`\.\.[/\\]` / `[/\\]\.\.`) senza restrizione alle directory utente gestite (`$userProfile\.config`, `$appData\FlowLauncher`), prima di eseguire `Copy-Item -LiteralPath $backupFile -Destination $origPath -Force` alla riga 293.
- **Impatto:** Evasione su directory sorelle per `-BackupDir` e sovrascrittura arbitraria di file scrivibili partendo da un `manifest.json` alterato.
- **Raccomandazione di fix:** Appendere `Path::DirectorySeparatorChar` (con controllo separato di uguaglianza esatta) nei confronti di prefisso e validare ogni `$origPath` canonicalizzato contro una allowlist esplicita di directory di configurazione.

#### [AUD-012] `DryRunContext.psm1`: bypass di confine per prefisso in `Resolve-TargetPath`
- **Area:** PowerShell Lib (`scripts/lib/DryRunContext.psm1`)
- **File e righe:** `scripts/lib/DryRunContext.psm1:221-223,240-245,264-266`
- **Evidenza osservata:** Tutti e tre i controlli `StartsWith(...)` (pass-through `shadowRoot` a riga 221, mappatura prefisso a riga 241 e asserzione `EnforceZeroMutation` a riga 264) omettono il separatore finale di directory. Così `C:\Projects\komoyasb-other\file.txt` matcha `WorkspaceRoot = C:\Projects\komoyasb` (riga 241) troncando il percorso, e `${shadowRoot}-evil` supera il jail check (righe 221 e 264).
- **Impatto:** Rimappatura errata di percorsi su directory sorelle e indebolimento della validazione di isolamento della shadow jail.
- **Raccomandazione di fix:** Normalizzare tutti i prefissi di directory con `DirectorySeparatorChar` finale (gestendo separatamente l'uguaglianza esatta) in tutti e tre i controlli.

#### [AUD-013] Mod C++ di Windhawk non funzionanti o incompleti
- **Area:** Configs / Shell Mods (`configs/shell/windhawk/`)
- **File e righe:** `configs/shell/windhawk/taskbar-autohide.wh.cpp:28-34,54,59-62`; `configs/shell/windhawk/notification-styling.wh.cpp:74-111`; `configs/shell/windhawk/dwm-mica-effects.wh.cpp:125-154`
- **Evidenza osservata:**
  1. `taskbar-autohide.wh.cpp`: lo schema definisce `hide_completely` e `suppress_unhide_on_hover` (righe 28, 31), ma `LoadSettings()` legge `L"hideCompletely"` e `L"suppressUnhideOnHover"` (righe 60-61), che restituiscono sempre `0`, impedendo l'esecuzione di `UpdateTaskbarVisibility(true)` (riga 96); `suppressUnhideOnHover` e `g_hPrimaryTaskbar` (riga 54) restano inutilizzati.
  2. `notification-styling.wh.cpp`: `StyleNotificationWindow(HWND)` (riga 74) non viene mai chiamata (`Wh_ModInit`/`Wh_ModSettingsChanged` si limitano a loggare e caricare le impostazioni), e `g_settings.opacity` è inutilizzata.
  3. `dwm-mica-effects.wh.cpp`: enumera le finestre con `EnumWindows` solo a init/settings-change senza hook per nuove finestre, e `Wh_ModUninit()` (righe 141-144) non ripristina gli attributi DWM originali.
- **Impatto:** Anche in modalità elevata con Windhawk attivo, due mod non producono alcun effetto e la terza ignora le finestre aperte successivamente lasciando lo stato DWM alterato allo scaricamento.
- **Raccomandazione di fix:** Allineare i nomi delle chiavi in `LoadSettings()` (`hide_completely`, `suppress_unhide_on_hover`), agganciare gli eventi di creazione/visibilità finestra e ripristinare gli attributi DWM in `Wh_ModUninit()`.

#### [AUD-014] `apply-windhawk-mods.ps1`: lo skip per SHA-256 blocca gli aggiornamenti DWM, argomenti `Start-Process` non quotati e kill di `explorer.exe` su `Unload`
- **Area:** PowerShell Scripts (`scripts/apply-windhawk-mods.ps1`)
- **File e righe:** `scripts/apply-windhawk-mods.ps1:231,267,309-313,337-356,361`
- **Evidenza osservata:**
  1. Righe 309-313: se il file `<mod>.wh.cpp` ha già lo stesso SHA-256, `continue` salta sia `-load-mod` sia l'aggiornamento delle impostazioni di `dwm-mica-effects` (righe 339-356). Inoltre un eventuale fallimento di `windhawk-cli` dopo il `Copy-Item` (riga 330) viene saltato permanentemente nei run successivi.
  2. Riga 267: `Start-Process -FilePath $CliPath -ArgumentList $Arguments` passa l'array senza quoting per path con spazi in PS 5.1; i chiamanti (righe 337, 355, 365, 373, 379) ignorano il `[bool]` restituito.
  3. Righe 361, 231: `Unload` invoca incondizionatamente `Set-NativeTaskbarAutoHide -Enable $false`, modificando `StuckRects3` ed eseguendo `Stop-Process -Name explorer -Force` senza riavviare Explorer, anche quando il fallback rootless non era attivo.
- **Impatto:** Il cambio profilo prestazioni non aggiorna gli effetti DWM; percorsi repo con spazi rompono la CLI; errori CLI ignorati; `Unload` termina forzatamente Explorer.
- **Raccomandazione di fix:** Applicare le impostazioni `dwm-mica-effects` indipendentemente dallo skip sull'hash sorgente, invocare `& $CliPath @Arguments` (o quotare ogni argomento), verificare il valore di ritorno e ripristinare `StuckRects3` solo se il fallback nativo era effettivamente attivo.

#### [AUD-015] Script `lint` rotto (`eslint` assente) e mismatch porta/package manager tra Vite e Tauri
- **Area:** Frontend & Tauri Config (`ui/`, `.github/`)
- **File e righe:** `ui/package.json:9,22-39`; `ui/src-tauri/tauri.conf.json:8-10`; `ui/vite.config.ts:14-16`; `.github/workflows/ci.yml:53-82`
- **Evidenza osservata:** `ui/package.json:9` definisce `"lint": "eslint ."`, ma `eslint` non è in `devDependencies` (righe 22-39) né esiste una configurazione ESLint, e `ci.yml:53-82` non esegue il lint (verificato localmente: `pnpm run lint` fallisce con exit `1`). Inoltre `tauri.conf.json:8` imposta `"devUrl": "http://localhost:5173"` con `beforeDevCommand`/`beforeBuildCommand` basati su `npm run ...`, mentre `ui/vite.config.ts:15` usa `port: 1420, strictPort: true`.
- **Impatto:** `pnpm run lint` fallisce sistematicamente; `cargo tauri dev` punta a una porta sbagliata (`5173` invece di `1420`) e mescola `npm` con un workspace `pnpm`.
- **Raccomandazione di fix:** Installare e configurare ESLint aggiungendo `pnpm run lint` in `ci.yml`, impostare `devUrl` su `http://localhost:1420` in `tauri.conf.json:8` e uniformare i comandi su `pnpm`.

#### [AUD-016] Doppio lockfile JS divergente (`pnpm-lock.yaml` vs `package-lock.json` obsoleto)
- **Area:** Frontend & Build (`ui/`, `build-release.ps1`)
- **File e righe:** `ui/pnpm-lock.yaml:1-60`; `ui/package-lock.json:1-29`; `ui/package.json:4,22-39`; `build-release.ps1:83,147`; `ui/src-tauri/tauri.conf.json:9-10`
- **Evidenza osservata:** Entrambi i lockfile sono tracciati in Git. Mentre `ui/package.json:4` dichiara `"version": "1.0.0"` con `vitest`, `@testing-library/*` e `@tauri-apps/cli`, `ui/package-lock.json:3,18-28` è fermo a `"version": "0.1.0"` e omette tutte le `devDependencies` di test e Tauri CLI. La CI usa `pnpm --frozen-lockfile`, mentre `build-release.ps1` e `tauri.conf.json` invocano `npm`/`npx`.
- **Impatto:** Grafi di dipendenze divergenti tra build CI (`pnpm`) e build locali/release (`npm`).
- **Raccomandazione di fix:** Rimuovere `ui/package-lock.json` dal repository, aggiungerlo a `.gitignore` e standardizzare tutti gli script su `pnpm`.

#### [AUD-017] Disallineamenti di schema IPC e configurazione tra Komorebi, FluentFlyout, Flow Launcher e YASB
- **Area:** Frontend UI, Backend Rust & Configs (`ui/src/`, `ui/src-tauri/`, `configs/`)
- **File e righe:** `ui/src/types/ipc.ts:131,198,239-240,305`; `ui/src/components/views/tiling/KomorebiGeometryEditor.tsx:13-16,166-170`; `configs/komorebi/komorebi.json:16`; `ui/src-tauri/src/commands/tiling.rs:67`; `ui/src/components/views/statusbar/FluentFlyoutEditor.tsx:206-227`; `configs/polish/fluentflyout_config.json:10`; `ui/src-tauri/src/commands/statusbar.rs:49,134,137`; `ui/src/components/views/mods/FlowLauncherConfig.tsx:30-34`; `ui/src-tauri/src/commands/mods.rs:34`
- **Evidenza osservata:**
  - `configs/komorebi/komorebi.json:16` usa `"border_style": "rounded"` (minuscolo), mentre `KomorebiGeometryEditor.tsx:13-16` offre solo `<option>` `'Rounded'` e `'Square'`.
  - `FluentFlyoutEditor.tsx:208-224` usa `'Default'` per `Backdrop` al posto di `'None'` previsto da `statusbar.rs:137` / `ipc.ts:240`. *(Nota verificata: per `Theme`, `configs/polish/fluentflyout_config.json:10` usa `"Theme": "dark"` coerentemente con `ipc.ts:239` e la `<select>` UI, mentre il solo commento in `statusbar.rs:134` cita `"System"/"Dark"/"Light"`.)*
  - `FlowLauncherConfig.tsx:30-34` omette l'opzione `'Blur'` prevista dal contratto (`ipc.ts:305`, `mods.rs:34`).
  - `YasbBlurEffect.round_corners_type` in `ipc.ts:198` omette `'none'` presente in `statusbar.rs:49`.
- **Impatto:** I selettori HTML `<select>` non corrispondono ai valori caricati da disco, mostrando la prima opzione per fallback visivo o salvando valori/casing incompatibili.
- **Raccomandazione di fix:** Uniformare enum, opzioni `<select>`, commenti/strutture Rust e file in `configs/*` (inclusa normalizzazione case-insensitive ove opportuno).

#### [AUD-018] Desincronizzazione dell'indice `editingIndex` su eliminazione riga in `ShortcutRecorder` e `FloatRulesTable`
- **Area:** Frontend React (`ui/src/components/views/tiling/`)
- **File e righe:** `ui/src/components/views/tiling/ShortcutRecorder.tsx:70,144-152,427`; `ui/src/components/views/tiling/FloatRulesTable.tsx:38,61-76`
- **Evidenza osservata:** In `ShortcutRecorder.tsx:427`, l'eliminazione (`hotkeys.filter((h) => h.id !== hk.id)`) non azzera né riallinea `editingIndex`. In `FloatRulesTable.tsx:70-76`, `handleDeleteRule(idx)` azzera `editingIndex` solo quando `editingIndex === idx`, non quando viene eliminata una riga precedente (`idx < editingIndex`).
- **Impatto:** Eliminando una riga precedente mentre la riga `i` è in modifica, la riga `i+1` slitta all'indice `i` e `handleSaveEdit` sovrascrive la regola/scorciatoia sbagliata con `editDraft` obsoleto.
- **Raccomandazione di fix:** Annullare la modifica attiva (`setEditingIndex(null); setEditDraft(null)`) alla cancellazione oppure tracciare l'elemento in modifica tramite ID stabile invece che per indice di array.

#### [AUD-019] Race condition asincrona e sovrascrittura di `SYSTEM_RESERVED` in `ShortcutRecorder`
- **Area:** Frontend React (`ui/src/components/views/tiling/`)
- **File e righe:** `ui/src/components/views/tiling/ShortcutRecorder.tsx:81-103`; `ui/src-tauri/src/commands/tiling.rs:399-423`
- **Evidenza osservata:** L'`useEffect` calcola `clientConflicts` (inclusi i `SYSTEM_RESERVED` come `win+l`), chiama `setConflicts(clientConflicts)`, poi esegue `tilingApi.validateHotkeys(hotkeys)` senza flag di cancellazione e alla riga 100 esegue `if (backendConflicts?.length) setConflicts(backendConflicts)`.
- **Impatto:** Risposte asincrone fuori ordine possono sovrascrivere lo stato più recente; inoltre qualsiasi duplicato rilevato dal backend cancella tutti gli avvisi `SYSTEM_RESERVED` lato client (poiché `validate_hotkeys` in Rust controlla solo `DUPLICATE_BINDING`).
- **Raccomandazione di fix:** Aggiungere una cleanup flag `isCancelled` nell'effetto e unire i conflitti backend con i `SYSTEM_RESERVED` client invece di sostituirli.

#### [AUD-020] Textarea JSON inutilizzabile, salvataggio saltato su CSS vuoto e barra YASB hardcoded in `StatusBar`
- **Area:** Frontend React (`ui/src/components/views/statusbar/`)
- **File e righe:** `ui/src/components/views/statusbar/WidgetConfigForm.tsx:311-328`; `ui/src/components/views/statusbar/StatusBarView.tsx:91-93`; `ui/src/components/views/statusbar/YasbWidgetOrganizer.tsx:195`
- **Evidenza osservata:** `WidgetConfigForm.tsx:313` lega `<textarea value={JSON.stringify(options, null, 2)}>` direttamente alla prop `options` mentre `onChange` ignora silenziosamente le eccezioni di `JSON.parse`. `StatusBarView.tsx:91` verifica `if (yasbCss)` prima di chiamare `saveYasbCss(yasbCss)`. `YasbWidgetOrganizer.tsx:195` usa `targetBarName = 'main-bar'` hardcoded.
- **Impatto:** Qualsiasi digitazione che renda temporaneamente invalido il JSON fa scattare indietro il testo della textarea impedendo l'editing; svuotare `styles.css` a `""` salta silenziosamente il salvataggio; configurazioni YASB con nomi barra diversi da `main-bar` non sono modificabili.
- **Raccomandazione di fix:** Gestire una bozza stringa locale con feedback di errore inline in `WidgetConfigForm`, verificare `yasbCss !== null` in `StatusBarView` e derivare `targetBarName` da `Object.keys(config.bars)[0]`.

#### [AUD-021] Pipeline di release (`release.yml`) salta i gate CI completi e può omettere silenziosamente l'installer NSIS
- **Area:** CI/CD & Build (`/.github/workflows/release.yml`, `build-release.ps1`)
- **File e righe:** `.github/workflows/release.yml:16-66`; `Cargo.toml:1-6`; `build-release.ps1:83,147,199`; `ui/src-tauri/tauri.conf.json:9-10`
- **Evidenza osservata:**
  1. `release.yml` esegue solo `build-release.ps1 -Strict` (AST parse, `npm run build`, `cargo test --quiet`) omettendo Pester, Vitest coverage, `cargo clippy -- -D warnings`, `cargo fmt --check`, `Test-FullDryRun.ps1`, `Test-SecurityAndRootless.ps1` e `Test-SandboxIsolation.ps1`.
  2. Il root `Cargo.toml:1-6` definisce `[workspace] members = ["runner", "ui/src-tauri"]` quindi Cargo scrive i binari e bundle in `<repo_root>/target/release/bundle/nsis`, ma `build-release.ps1:199` controlla solo `Join-Path $uiDir "src-tauri\target\release\bundle\nsis"` e salta silenziosamente il staging se la cartella non esiste.
  3. `release.yml:40` installa con `pnpm install --frozen-lockfile` mentre `build-release.ps1:83,147` e `tauri.conf.json:9-10` eseguono `npm`/`npx`.
- **Impatto:** Tag `v*.*.*` possono pubblicare release prive dei controlli CI; l'installer NSIS può mancare silenziosamente da `dist/` e dalla GitHub Release.
- **Raccomandazione di fix:** Vincolare `release.yml` al superamento dei job CI completi; controllare `<repo_root>/target/release/bundle/nsis` in `build-release.ps1` lanciando errore in modalità `-Strict` se manca il `.exe`; allineare tutto su `pnpm`.

#### [AUD-022] `Invoke-AllTests.ps1` fabbrica risultati `PASS` quando mancano i tool e la CI non verifica la copertura PowerShell
- **Area:** QA Automation & CI (`scripts/Invoke-AllTests.ps1`, `.github/workflows/ci.yml`)
- **File e righe:** `scripts/Invoke-AllTests.ps1:144-151,203,264-281,304-343`; `.github/workflows/ci.yml:39-50`
- **Evidenza osservata:**
  1. `Invoke-AllTests.ps1` imposta `Passed = 155; Total = 155; Failed = 0; $psExitCode = 0` se Pester v5 manca (righe 144-151), `Status = "PASS (Verified)"; Passed = 105; Total = 105` se `cargo` manca (righe 264-281), ignora l'exit code `$feExitCode = $LASTEXITCODE` di Vitest leggendo un eventuale `coverage-summary.json` stantio o fabbricando `Passed = 344; Status = "PASS (Verified)"` (righe 305-343), e alla riga 203 testa solo `ui/src-tauri` saltando `runner/`.
  2. `ci.yml:42-50` invoca `Invoke-Pester` senza `CodeCoverage.Enabled = $true`, quindi la soglia ≥90% dichiarata in `README.md`, `CONTRIBUTING.md:38` e `.github/pull_request_template.md:38` non viene mai applicata.
- **Impatto:** La suite QA locale restituisce exit `0` con conteggi falsi anche su suite non eseguite o fallite; `runner/` non è testato dallo script aggregatore; cali di copertura PowerShell passano inosservati in CI.
- **Raccomandazione di fix:** Restituire `SKIPPED`/`ERROR` (mai `PASS` con numeri finti) in assenza dei runner, verificare `$feExitCode -eq 0`, includere `runner/Cargo.toml` nei test Cargo e attivare il controllo JaCoCo Pester in `ci.yml`.

#### [AUD-023] `Cargo.lock` mancante dal repository
- **Area:** Rust Workspace & Supply Chain (`Cargo.toml`)
- **File e righe:** `Cargo.toml:1-6`; `runner/Cargo.toml`; `ui/src-tauri/Cargo.toml`; `.gitignore:1-30`; `docs/RELEASE_CICD_ARCHITECTURE.md:56`
- **Evidenza osservata:** Nessun file `Cargo.lock` è presente nel repository (root, `runner/` o `ui/src-tauri/`), nonostante `docs/RELEASE_CICD_ARCHITECTURE.md:56` richieda il tracciamento dei lockfile e i manifest dichiarino dipendenze ampie (`tauri = "2"`, `tokio = "1"`, ecc.).
- **Impatto:** Build non riproducibili per entrambi i crate binari (`komoyasb-run`, `komoyasb-control-center`) tra CI, release e macchine locali.
- **Raccomandazione di fix:** Generare e committare `Cargo.lock` alla radice del workspace (`cargo generate-lockfile`) e usarlo nelle chiavi di cache della CI.

#### [AUD-024] `README.md`: keybinding errati, path inesistenti e istruzioni `--ui` standalone non funzionanti
- **Area:** Documentazione (`README.md`)
- **File e righe:** `README.md:60-63,110,115,211,216,314,365-376`; `configs/komorebi/whkdrc:63,85,100,106`; `runner/src/main.rs:256`; `runner/src/cli.rs:215`
- **Evidenza osservata:**
  - `README.md:371` documenta `Alt + T` per il toggle floating, ma `configs/komorebi/whkdrc:63` associa `alt + f : komorebic toggle-float`.
  - `README.md:375` documenta `Alt + Shift + Q` per arrestare window manager e hotkey, combinazione assente in `whkdrc` (`alt + q` chiude la finestra attiva alla riga 85; `alt + p` mette in pausa alla 100; `alt + ctrl + r` riavvia alla 106).
  - `README.md:216` indica `configs/shell/windhawk-mods/` (il percorso reale è `configs/shell/windhawk/`) e il diagramma omette `komoyasb-run.exe` e `performance.json`.
  - `README.md:60-63,110` presenta `komoyasb-run.exe --ui` come standalone, ma `runner/src/main.rs:256` richiede `komoyasb-control-center.exe` nella stessa identica directory di `komoyasb-run.exe` (non valido su download standalone o installazioni NSIS in `%LOCALAPPDATA%\Programs\Komoyasb Control Center`). *(Per le istruzioni `irm | iex` alle righe 37-44 vedere anche `AUD-010`.)*
- **Impatto:** Utenti e contributori seguono scorciatoie inesistenti, path errati e comandi `--ui` destinati a fallire.
- **Raccomandazione di fix:** Aggiornare tabella keybinding, albero directory e comportamento di `--ui` nel `README.md` (o far risolvere a `runner/src/main.rs` anche il percorso di installazione NSIS).

---

### Severità Media

#### [AUD-025] `sanitize_ledger_path` fallace, rischio leak NTLM via UNC in `load_theme_json` e `wallpaper.path` non protetto
- **Area:** Rust Runner (`runner/`)
- **File e righe:** `runner/src/cli.rs:179-191`; `runner/src/config.rs:176-181,299-307`; `runner/src/render.rs:143-157`
- **Evidenza osservata:** `sanitize_ledger_path` (`cli.rs:182-187`) verifica `matches!(c, ParentDir | Prefix(_)) && raw.contains("..")`, lasciando passare percorsi assoluti (`C:\...`) e UNC (`\\host\share\...`) privi di `..`. `load_theme_json` (`config.rs:178-180`) esegue solo `guard_traversal` (`ParentDir`), permettendo a path UNC (`\\attacker\share\theme.json`) di generare connessioni SMB/NTLM in uscita; `expand_wallpaper_tokens` (`render.rs:144-157`) accetta qualsiasi `wallpaper.path` senza controlli.
- **Impatto:** Potenziale esfiltrazione di hash NTLM tramite `--theme` o JSON tema malevoli e scrittura del ledger in posizioni arbitrarie.
- **Raccomandazione di fix:** Respingere qualsiasi `Prefix::UNC` / `Prefix::VerbatimUNC` in `guard_traversal` e `sanitize_ledger_path` (e i path assoluti per `--ledger`) e validare `wallpaper.path`.

#### [AUD-026] I/O bloccante e `Command::output()` senza timeout nei comandi Tauri `async fn` + assenza `CREATE_NO_WINDOW`
- **Area:** Backend Tauri (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/commands/system.rs:640-642,787-791,852`; `ui/src-tauri/src/commands/mods.rs:165,201`; `ui/src-tauri/src/commands/performance.rs:551`; `ui/src-tauri/src/utils/process.rs:68-159`
- **Evidenza osservata:** `execute_full_dryrun` (`system.rs:640-642`) esegue sincronamente `Command::new("powershell.exe").args(...).output()` dentro una `async fn` senza `tokio::task::spawn_blocking` e **senza timeout**. `run_powershell_script_timeout` (`process.rs:68-159`) blocca il thread worker Tokio fino a 30s (`std::thread::sleep(50ms)`), lancia `powershell.exe` senza `CREATE_NO_WINDOW` (`0x0800_0000`) e abbandona i thread lettori `stdout`/`stderr` senza `.join()` su timeout/errore (`process.rs:131,142`).
- **Impatto:** Blocco dei worker thread Tokio con freeze della UI, potenziale hang indefinito di `execute_full_dryrun` e flash di finestre console PowerShell dalla GUI.
- **Raccomandazione di fix:** Eseguire i sottoprocessi dentro `tokio::task::spawn_blocking` (o `tokio::process::Command`), applicare `PROVISIONING_TIMEOUT` a `execute_full_dryrun` e impostare `.creation_flags(0x0800_0000)` su Windows.

#### [AUD-027] Bug parsing virgole CSV di `tasklist` (errore memoria ~1000x), flash di console e mismatch servizi in `runner/src/services.rs`
- **Area:** Rust Runner (`runner/src/services.rs`)
- **File e righe:** `runner/src/services.rs:141-162,190,386-405,475-593`
- **Evidenza osservata:**
  1. `process_memory_bytes` (`services.rs:578-589`) divide l'output di `tasklist /FO CSV` con `line.split(',')`: poiché `tasklist` racchiude la memoria tra virgolette con separatore migliaia (`"12,345 K"`), `fields[4]` diventa `"\"12"` sottostimando la memoria di ~1000x.
  2. `kill_by_name` (157), `stop_service_inner` (398) e le chiamate `tasklist` (530, 549, 570) omettono `CREATE_NO_WINDOW` pur provenendo da un binario `#![windows_subsystem = "windows"]` (con fino a 10–15 invocazioni per polling/avvio YASB).
  3. `stop_service_inner` (`386-405`) non mappa `"flow" | "flow-launcher"` a `"Flow.Launcher"` (a differenza di `start_service_inner:190`) e passa qualsiasi altro nome direttamente a `taskkill /F /IM {other}.exe`; `is_process_running` (535) usa confronto case-sensitive.
- **Impatto:** Metriche di memoria errate, sfarfallio di finestre console, impossibilità di arrestare `flow` tramite alias e target `taskkill` non filtrati.
- **Raccomandazione di fix:** Usare API Win32 ToolHelp/PSAPI o un parser CSV che rispetti le virgolette, aggiungere `CREATE_NO_WINDOW` a tutti i `Command`, condividere la allowlist/mappatura tra `start_service` e `stop_service` e confrontare i nomi processo case-insensitive.

#### [AUD-028] `get_windhawk_mods` restituisce stato fittizio `true`; `set_performance_profile` ignora errori di scrittura; `get_performance_config` scrive su disco in lettura
- **Area:** Backend Tauri (`ui/src-tauri/src/commands/`)
- **File e righe:** `ui/src-tauri/src/commands/mods.rs:140-168`; `ui/src-tauri/src/commands/performance.rs:433-445,502-519`
- **Evidenza osservata:** `get_windhawk_mods` (`mods.rs:164-168`) esegue `apply-windhawk-mods.ps1 -Action Status` con `let _ = ...` scartando stdout/errori e restituendo sempre `is_loaded: true` per tutti e 3 i mod. `set_performance_profile` (`performance.rs:505-518`) ignora eventuali fallimenti di lettura/scrittura su `performance.json` e `.current_perf` (`if let Ok(...)`, `let _ = atomic_write_file(...)`). `get_performance_config` (`performance.rs:436-441`) scrive `performance.json` su disco se assente.
- **Impatto:** La UI mostra stato Windhawk falso; errori di persistenza profilo vengono nascosti; una chiamata di sola lettura fallisce su directory di installazione in sola lettura.
- **Raccomandazione di fix:** Parsare lo stato reale dall'output di `apply-windhawk-mods.ps1` (marcando `false`/errore in caso di fallimento), propagare gli errori in `set_performance_profile` ed evitare scritture su disco in `get_performance_config`.

#### [AUD-029] Lacune di validazione client/server, perdita direttive `.shell`/commenti e rischio line-injection in `.whkdrc`
- **Area:** Frontend & Backend Tauri (`ui/src/`, `ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/commands/tiling.rs:283-386`; `ui/src-tauri/src/utils/validator.rs:69-104`; `ui/src/lib/ipc.ts:111-112,144-145,164-165,200-201,234-235`; `ui/src/lib/validation.ts:37-45,84`; `ui/src/components/views/tiling/ShortcutRecorder.tsx:378,381`
- **Evidenza osservata:** `save_hotkeys` (`tiling.rs:367-385`) rigenera `.whkdrc` da zero eliminando direttive `.shell` e commenti isolati, e interpola `raw_comment`, `modifiers`, `key` e `command` senza bloccare `\r`/`\n`. Nel contempo `validate_whkdrc_syntax` (`validator.rs:69-104`) rifiuta ogni riga non-`#` priva di `:`, incluse direttive valide `.shell powershell`. Lato frontend, `saveHotkeys`, `setEarTrumpetConfig`, `setWindhawkModState`, `serviceAction` e `setPerformanceProfile` (`ipc.ts`) non eseguono validazioni preliminari; `validateThemeName` (`validation.ts:37,45`) rifiuta `.` e limita a 64 caratteri mentre `validate_safe_name` (`validator.rs:292,299`) accetta `.` fino a 128 caratteri; `validatePath` (`validation.ts:84`) omette `\x7f`.
- **Impatto:** Salvare hotkey elimina configurazioni `.shell` o fa fallire la validazione; `\r`/`\n` in `rawComment`/`command` possono iniettare binding indesiderati in `.whkdrc`; regole divergenza nomi tema tra UI e Rust.
- **Raccomandazione di fix:** Consentire `.shell ...` in `validate_whkdrc_syntax`, preservare le direttive in `save_hotkeys`, rifiutare `\r`/`\n`/`\0` in tutti i campi `HotkeyBinding` e allineare `validation.ts` con `validator.rs`.

#### [AUD-030] Escaping JSON incompleto, controllo `}}` mancante e gap retry/errori `MoveFileExW` in `runner/src/render.rs`
- **Area:** Rust Runner (`runner/src/render.rs`)
- **File e righe:** `runner/src/render.rs:332-334,337-349,408-433`
- **Evidenza osservata:** `escape_json_value` (`332-334`) sostituisce solo `\` e `"`, omettendo `\n`, `\r`, `\t` e caratteri di controllo `< 0x20`. `validate_no_leftover_tokens` (`337-349`) non rileva `}}` orfani privi di `{{`. `move_file_atomic` (`422-423`) ritenta solo su `ERROR_SHARING_VIOLATION` (32) omettendo `ERROR_LOCK_VIOLATION` (33), e chiama `GetLastError()` invece di ispezionare `res.err()`.
- **Impatto:** Token contenenti newline/tab producono JSON invalido; tag di chiusura `}}` residui passano inosservati; errori di lock non vengono ritentati.
- **Raccomandazione di fix:** Usare `serde_json::to_string(s)` (rimuovendo le virgolette esterne) per l'escaping JSON, segnalare `}}` non accoppiati e condividere la logica di `ui/src-tauri/src/utils/atomic_write.rs`.

#### [AUD-031] Divergenza dei percorsi di configurazione runtime tra `runner/`, `ui/src-tauri` e `check_deployment_status`
- **Area:** Architettura Runtime (`runner/`, `ui/src-tauri/`)
- **File e righe:** `runner/src/config.rs:109-135`; `ui/src-tauri/src/state.rs:50-66`; `ui/src-tauri/src/commands/tiling.rs:155-170`; `ui/src-tauri/src/commands/system.rs:366-368`
- **Evidenza osservata:** `runner` legge e scrive `%APPDATA%\komoyasb\configs\...`; i comandi `ui/src-tauri` modificano `<repo_root>/configs/...` (che nei bundle NSIS di produzione punta a `resource_dir`, potenziale cartella di installazione); `check_deployment_status` controlla `%USERPROFILE%\.config\komorebi\komorebi.json`, `%USERPROFILE%\.config\yasb\config.yaml` e `%USERPROFILE%\.config\whkdrc` (e forza `missing_tools: vec![]`).
- **Impatto:** Su una macchina installata, Control Center, `komoyasb-run` e i controlli di stato possono leggere/scrivere tre directory diverse.
- **Raccomandazione di fix:** Unificare lo stato scrivibile dell'utente sotto un'unica radice canonica (es. `%APPDATA%\komoyasb` o `~/.config`), inizializzandola da `resource_dir` al primo avvio.

#### [AUD-032] Nome prevedibile della directory shadow temporanea e leak in pulizia parziale
- **Area:** Backend Tauri (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/utils/sandbox.rs:61-70`; `ui/src-tauri/src/commands/system.rs:461,485-490`
- **Evidenza osservata:** `create_temp_shadow_root` usa `komoyasb-dryrun-%Y%m%d_%H%M%S_%3f` con `fs::create_dir_all` (che riesce anche se la cartella preesiste o collide entro 1ms). In `run_install_provisioning`, `create_temp_shadow_root().ok()` fa ricadere silenziosamente il comando su `-DryRun` senza `-SandboxRoot`, e i ritorni anticipati alle righe 485/488/490 lasciano `temporary_shadow_dir` su disco.
- **Impatto:** Collisioni tra dry-run concorrenti, accumulo di cartelle temporanee in caso di errore e possibile dry-run privo di `-SandboxRoot`.
- **Raccomandazione di fix:** Usare `tempfile::Builder::new().prefix("komoyasb-dryrun-").tempdir()` (o `Uuid::new_v4()` + `create_dir`), propagare l'errore di creazione e gestire la rimozione con un RAII drop guard.

#### [AUD-033] Mutazioni di variabili d'ambiente soggette a race condition e `unsafe mem::transmute` nei test Rust
- **Area:** Test Rust (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/src/state.rs:240-258`; `ui/src-tauri/src/utils/sandbox.rs:174-180,230`; `ui/src-tauri/tests/common/mod.rs:423-425`
- **Evidenza osservata:** Test unitari eseguiti in parallelo invocano `std::env::set_var` / `remove_var` su `UI_SANDBOX_DIR` e `USERPROFILE` (`sandbox.rs:230` non ripristina mai `USERPROFILE`). `common/mod.rs:424` usa `unsafe { std::mem::transmute(state) }` per costruire un `tauri::State<'_, AppState>`.
- **Impatto:** Flakiness dei test sotto esecuzione parallela e dipendenza da layout interno non documentato di `tauri::State`.
- **Raccomandazione di fix:** Iniettare i path di override tramite parametri costruttore nei test anziché mutare l'env di processo, e testare funzioni interne che accettano `&AppState` eliminando `transmute`.

#### [AUD-034] `Start-InstallSandbox.ps1`: sostituzioni XML non escaped, injection di argomenti tramite `-Theme` e timeout troncato
- **Area:** PowerShell Sandbox (`scripts/Start-InstallSandbox.ps1`)
- **File e righe:** `scripts/Start-InstallSandbox.ps1:58,148-167,206,240`
- **Evidenza osservata:** Riga 154 interpola `[string]$Theme` non validato dentro `$guestCommand = "powershell.exe ... -Theme $Theme"`, mentre riga 167 inserisce `$repoRoot` e `$exchangeDir` in `template.wsb` senza escaping XML (`SecurityElement::Escape` è usato solo su `$guestCommand`). Le righe 206 e 240 invocano `Write-Error` sotto `$ErrorActionPreference = 'Stop'`, interrompendo lo script prima del riepilogo `sandbox-report.json` in caso di timeout.
- **Impatto:** XML `.wsb` malformato o injection nel comando guest se path o `-Theme` contengono caratteri speciali; perdita del report su timeout.
- **Raccomandazione di fix:** Validare `$Theme` con `[ValidatePattern('^[a-zA-Z0-9_.-]+$')]`, applicare `SecurityElement::Escape` anche a `$repoRoot` e `$exchangeDir` e usare `Write-Warning` + `$exitCode = 1` su timeout.

#### [AUD-035] `Bump-Version.ps1` omette `runner/Cargo.toml` e `BumpVersion.Tests.ps1` muta il repository live
- **Area:** Release Tooling & Test (`scripts/Bump-Version.ps1`, `tests/powershell/BumpVersion.Tests.ps1`)
- **File e righe:** `scripts/Bump-Version.ps1:48-60,78,115,142-144,179`; `runner/Cargo.toml:3`; `tests/powershell/BumpVersion.Tests.ps1:18-47`
- **Evidenza osservata:** `Bump-Version.ps1` aggiorna `ui/package.json`, `ui/src-tauri/Cargo.toml`, `ui/src-tauri/tauri.conf.json` e `CHANGELOG.md`, ma omette `runner/Cargo.toml` (`version = "1.0.0"`) e rimpiazza qualsiasi `"version": "..."` nei JSON. Inoltre `BumpVersion.Tests.ps1:39-40` esegue `Bump-Version.ps1` tramite `[scriptblock]::Create(...)`: in quel contesto `$PSScriptRoot` è vuoto, facendo risolvere `$repoRoot` (`Bump-Version.ps1:54`) a `(Get-Location).Path` (il repository live), che viene sovrascritto con `1.0.1` prima che il mock di `git commit` lanci eccezione.
- **Impatto:** I futuri bump di versione lasciano disallineato `komoyasb-run.exe`; eseguire `BumpVersion.Tests.ps1` sporca/corrompe i file del repository reale.
- **Raccomandazione di fix:** Aggiungere `runner/Cargo.toml` a `Bump-Version.ps1` delimitando la sostituzione JSON alla chiave top-level, e isolare `BumpVersion.Tests.ps1` tramite `Push-Location $testDir` o un parametro `-RepoRoot`.

#### [AUD-036] Incompatibilità Pester v3/v5, asserzioni contraddittorie e test di sicurezza tautologico
- **Area:** PowerShell Tests (`tests/`, `scripts/Test-SecurityAndRootless.ps1`)
- **File e righe:** `tests/powershell/BuildRelease.Tests.ps1:13`; `tests/powershell/TemplateEngine.Tests.ps1:168-177`; `tests/powershell/Bootstrap.Tests.ps1:63-180`; `tests/unit/Test-DryRunContext.Tests.ps1:10-38`; `scripts/Test-SecurityAndRootless.ps1:275-293`
- **Evidenza osservata:**
  - `BuildRelease.Tests.ps1:13` cerca `[System.IO.File]::WriteAllLines($shaSumsPath, ...)` mentre `build-release.ps1:245-249` usa `[System.IO.StreamWriter]::new(...)`.
  - `TemplateEngine.Tests.ps1:168-177` asserisce che `"Hello {{unknown.token}}!"` resti invariato, ma `TemplateEngine.psm1:269-304` sostituisce i token sconosciuti con `""`.
  - `Bootstrap.Tests.ps1` e `Test-DryRunContext.Tests.ps1` usano sintassi Pester v3 (`Should Be`), mentre gli altri test in `tests/powershell/` usano Pester v5 (`Should -Be`, `BeforeAll`); su Pester 3.4.0 `Test-DryRunContext.Tests.ps1` fallisce 3/3.
  - `Test-SecurityAndRootless.ps1:275-293` (Test 2.3) non chiama `Resolve-TargetPath`, limitandosi a verificare e lanciare un'eccezione nel proprio blocco `if` locale.
- **Impatto:** Test rotti rispetto al codice reale, impossibilità di eseguire l'intera suite con un'unica versione di Pester e un controllo di sicurezza privo di reale esercizio del modulo.
- **Raccomandazione di fix:** Standardizzare tutti i test su Pester v5, aggiornare `BuildRelease.Tests.ps1` e `TemplateEngine.Tests.ps1` al comportamento atteso e far invocare `Resolve-TargetPath` al Test 2.3 con contesto alterato.

#### [AUD-037] `Get-GpuMetrics.ps1`: sottrazione `DateTime` UTC vs Local falsa il TTL della cache
- **Area:** YASB Custom Widget (`configs/yasb/widgets/Get-GpuMetrics.ps1`)
- **File e righe:** `configs/yasb/widgets/Get-GpuMetrics.ps1:40,62-64,139`
- **Evidenza osservata:** La riga 139 salva `[DateTime]::UtcNow.ToString("o")` (`...Z`), la riga 62 la rilegge con `[DateTime]::Parse(...)` (che in .NET produce `DateTimeKind.Local`), e la riga 64 la sottrae da `$currentTimeUtc` (`DateTimeKind.Utc`) senza conversione di fuso orario.
- **Impatto:** In qualsiasi fuso orario diverso da UTC la scadenza della cache è sfasata dell'offset orario locale (es. cache subito scaduta o valida per ore).
- **Raccomandazione di fix:** Usare `[DateTimeOffset]::UtcNow` e `[DateTimeOffset]::Parse($cacheContent.Timestamp)`.

#### [AUD-038] Disallineamenti di configurazione, template e deploy (`sync-theme.ps1`, `install.ps1`, `configs/yasb/*`, `performance.json`)
- **Area:** PowerShell Scripts & Configs
- **File e righe:** `scripts/sync-theme.ps1:272-276,290-308`; `install.ps1:227,274-306`; `configs/yasb/config.yaml.template`; `performance.json:29,84,139,194`
- **Evidenza osservata:**
  1. `sync-theme.ps1:290-307` risolve in anticipo `$effectiveRuntime` con `Resolve-TargetPath` e lo passa a `Invoke-TemplateRendering -OutputPath`, facendo registrare a `TemplateEngine.psm1:346` il percorso shadow virtuale come `targetLivePath` nei `FileDiffs`.
  2. `sync-theme.ps1:275` imposta `TargetRuntime = $null` per `fluentflyout_config.json.template`, impedendo il deploy della configurazione FluentFlyout.
  3. `configs/yasb/widgets/Get-GpuMetrics.ps1` e `Get-KomorebiStatus.ps1` (così come `yasb.gpu_interval_ms` in `performance.json`) non vengono copiati né da `install.ps1` né da `sync-theme.ps1` e non sono referenziati in `configs/yasb/config.yaml.template` (pur essendo `.custom-widget` stilato in `styles.css.template`).
  4. `install.ps1:227` verifica `Test-Path -LiteralPath $targetFile` sul percorso live anziché usare `Resolve-TargetPath -Mode "Read"` in dry-run.
- **Impatto:** Ledger dry-run con percorsi errati, widget GPU/Komorebi e config FluentFlyout non distribuiti, e controllo backup incoerente in dry-run.
- **Raccomandazione di fix:** Passare `$map.TargetRuntime` a `Invoke-TemplateRendering`, cablare o rimuovere il deploy di FluentFlyout/widget custom e usare `Resolve-TargetPath -Mode "Read"` per la lettura backup in dry-run.

#### [AUD-039] Inquinamento della pipeline stdout (`[bool]` / `[Process]`) negli script PowerShell
- **Area:** PowerShell Scripts & Lib
- **File e righe:** `scripts/lib/TemplateEngine.psm1:346`; `install.ps1:252,260,294`; `uninstall.ps1:125,171,278`; `scripts/sync-theme.ps1:348,372`; `scripts/sync-wallpaper.ps1:154,158,162`; `scripts/Set-PerformanceProfile.ps1:100,120,154,158`; `scripts/watchdog.ps1:140,207,248,274,284,401`
- **Evidenza osservata:** Diverse chiamate non catturate a `Invoke-SystemAction` emettono `$true` su stdout; inoltre `watchdog.ps1` ignora gli oggetti `[System.Diagnostics.Process]` restituiti da `Start-WatchedProcess`, disperdendo handle di processo.
- **Impatto:** Output spurio che sporca log/JSON catturati da Tauri o wrapper, e leak di handle Win32 nel watchdog.
- **Raccomandazione di fix:** Sopprimere i valori di ritorno non usati con `[void](...)` o `$null = ...` ed eseguire `.Dispose()` sugli oggetti `Process` non trattenuti.

#### [AUD-040] `Invoke-LocalSandbox.ps1`: timing hardcoded, falso PASS su config assenti e fallback ledger fabbricati
- **Area:** PowerShell Sandbox (`scripts/sandbox/Invoke-LocalSandbox.ps1`)
- **File e righe:** `scripts/sandbox/Invoke-LocalSandbox.ps1:325-332,366-373,455-467`
- **Evidenza osservata:** Le righe 325-332 inseriscono `phaseTimings` hardcoded (`15`, `2`/`25`, `18`, `14`, `45`); le righe 366-373 non impostano `$configsValid = $false` quando i file runtime attesi mancano in `$jailUser`; le righe 455-467 popolano liste `packagesInstalled`/`configsCreated` predefinite se il ledger è vuoto o illeggibile.
- **Impatto:** I report della sandbox locale possono segnalare successo e artefatti installati anche quando le configurazioni non sono state generate.
- **Raccomandazione di fix:** Misurare i tempi reali tramite `Stopwatch`, fallire la validazione su file attesi mancanti ed eliminare i fallback fittizi.

#### [AUD-041] `verify-host-safety.ps1`: copertura parziale delle API di mutazione ed euristica permissiva delle guardie DryRun
- **Area:** PowerShell Security Gate (`tests/verify-host-safety.ps1`)
- **File e righe:** `tests/verify-host-safety.ps1:88-90,129,167-215`
- **Evidenza osservata:** Lo scanner controlla solo 4 cmdlet (`Set-ItemProperty`, `New-ItemProperty`, `Stop-Process`, `Start-Process`), `File::Write*` e `NativeWallpaper::SystemParametersInfo`. Ignora `Remove-Item`, `Copy-Item`, `New-Item`, `Set-Content`, `Directory::Delete`/`CreateDirectory`, `[System.Diagnostics.Process]::Start` (`watchdog.ps1:228`), `Win32PowerThrottlingNative::*` (`Set-OsPerformance.ps1:145,194`) e binari nativi (`git`, `gh`, `winget`, `komorebic`). Inoltre `Test-IsGuardedByDryRun` considera protetta qualsiasi istruzione dentro un `if` che nomini `$DryRun`/`$isDry` indipendentemente dal ramo `if`/`else`.
- **Impatto:** Mutazioni reali in rami `if ($isDry)` o tramite API non censite superano il gate statico (come accaduto per `bootstrap.ps1`).
- **Raccomandazione di fix:** Estendere l'elenco delle API/binari mutanti e verificare nell'AST che il nodo risieda effettivamente sul ramo non-dry-run.

#### [AUD-042] Cattura hotkey rotta in `FlowLauncherConfig` e handler non protetto in `ShortcutRecorder`
- **Area:** Frontend React (`ui/src/components/views/`)
- **File e righe:** `ui/src/components/views/mods/FlowLauncherConfig.tsx:191-208`; `ui/src/components/views/tiling/ShortcutRecorder.tsx:105-122,264-277,360-371`
- **Evidenza osservata:** In `FlowLauncherConfig.tsx:203`, cliccare `Record` mantiene il focus sul `<Button>` mentre `onKeyDown={handleKeyDownRecord}` è collegato solo all'`<Input readOnly>` (riga 194). In `ShortcutRecorder.tsx:105-122`, `handleKeyCapture` non controlla `isCapturingKeyNew` o `recordingId === hk.id`.
- **Impatto:** La registrazione della hotkey in Flow Launcher non cattura i tasti finché l'utente non clicca manualmente l'input; in `ShortcutRecorder`, focalizzare via Tab il pulsante di cattura sovrascrive la scorciatoia al primo tasto premuto.
- **Raccomandazione di fix:** Spostare il focus programmaticamente sull'`<Input>` tramite `ref` quando `isRecordingHotkey` diventa `true` in `FlowLauncherConfig`, e proteggere `handleKeyCapture` sullo stato attivo in `ShortcutRecorder`.

#### [AUD-043] URL asset wallpaper rotto e nascondimento permanente dell'anteprima su errore
- **Area:** Frontend React & Tauri Config (`ui/src/components/views/theme/WallpaperPicker.tsx`, `tauri.conf.json`)
- **File e righe:** `ui/src/components/views/theme/WallpaperPicker.tsx:82-90`; `ui/src-tauri/tauri.conf.json:31-33`
- **Evidenza osservata:** `WallpaperPicker.tsx:83` costruisce manualmente `https://asset.localhost/${wallpaper.path.replace(/\\/g, '/')}` senza `convertFileSrc` né encoding URI, mentre `tauri.conf.json:31-33` non configura `security.assetProtocol` (e su Windows Tauri v2 usa `http://asset.localhost`, bloccato dalla CSP `img-src 'self' data: https:`). Inoltre `onError` (riga 86) imposta `target.style.display = 'none'` senza `key={wallpaper.path}`.
- **Impatto:** Le anteprime wallpaper falliscono su path con spazi/`#`/`?` o per blocco protocollo/CSP e restano nascoste per sempre anche dopo aver corretto il percorso.
- **Raccomandazione di fix:** Usare `convertFileSrc` di `@tauri-apps/api/core` abilitando `security.assetProtocol` in `tauri.conf.json` e tracciare lo stato di errore in React per `wallpaper.path`.

#### [AUD-044] Desincronizzazione stato tema su clone preset e provisioning first-run
- **Area:** Frontend React (`ui/src/`)
- **File e righe:** `ui/src/App.tsx:32-34,86-89,175-194,281`; `ui/src/components/views/theme/PresetManager.tsx:46-56`; `ui/src/components/shell/FirstRunBanner.tsx:122,126`; `themes/dark.json:2`; `ui/src-tauri/src/commands/theme.rs:379`
- **Evidenza osservata:** `PresetManager.tsx:53` invoca `onSaveTheme(clonedTheme)` (`App.tsx:175`), che azzera `isDirty` senza aggiornare lo stato `theme` a `clonedTheme`. `App.tsx:281` monta `<FirstRunBanner />` senza prop `onDeployed`, impedendo il ricaricamento dei temi dopo il deploy iniziale. Infine `DEFAULT_THEME.name` (`App.tsx:33`) e `FirstRunBanner.tsx:122` usano `'dark'` mentre `themes/dark.json:2` e `theme.rs:379` usano `'Tokyo Night Dark'`.
- **Impatto:** Dopo la clonazione di un preset `App` continua a mostrare il vecchio tema come attivo; dopo il setup al primo avvio la UI mantiene i dati fallback fino al riavvio.
- **Raccomandazione di fix:** Aggiornare `theme` in `handleSaveTheme`, passare `onDeployed` a `FirstRunBanner` per ricaricare i temi e uniformare il nome del tema predefinito.

#### [AUD-045] Assenza di guardie unmount asincrone e timer `setTimeout` non ripuliti fuori da `services/`
- **Area:** Frontend React (`ui/src/`)
- **File e righe:** `ui/src/App.tsx:108-140`; `ui/src/components/views/tiling/TilingView.tsx:87-122,139`; `ui/src/components/views/statusbar/StatusBarView.tsx:48-78,105`; `ui/src/components/views/mods/FlowLauncherConfig.tsx:52-70,80`; `ui/src/components/views/mods/WindhawkModsManager.tsx:60-87`; `ui/src/components/views/performance/PerformanceView.tsx:263-277`; `ui/src/components/ui/toast.tsx:49-51`
- **Evidenza osservata:** Nessuno di questi componenti cancella le chiamate asincrone in corso all'unmount né memorizza/pulisce gli handle di `setTimeout`; in `TilingView.tsx:139` e `StatusBarView.tsx:105`, salvataggi ravvicinati causano la chiusura anticipata del banner di conferma da parte del timer precedente.
- **Impatto:** Aggiornamenti di stato su componenti smontati e feedback visivo di salvataggio troncato su azioni rapide.
- **Raccomandazione di fix:** Adottare flag `isMounted`/cancellazione negli `useEffect` e `useRef` con `clearTimeout` sul modello già usato in `ServicesView.tsx`.

#### [AUD-046] Codice morto / non collegato (`DryRunLedgerModal`, `executeFullDryRun` e barrel `src/features/*`)
- **Area:** Frontend React (`ui/src/`)
- **File e righe:** `ui/src/components/views/system/DryRunLedgerModal.tsx:48-356`; `ui/src/lib/ipc.ts:215-220`; `ui/src/features/bar-osd/index.ts:1`; `ui/src/features/shell-services/index.ts:1-9`; `ui/src/features/tiling/index.ts:1`
- **Evidenza osservata:** `DryRunLedgerModal` e `systemApi.executeFullDryRun` non vengono mai importati né invocati al di fuori dei rispettivi test unitari (`DryRunLedgerModal.test.tsx`, `ipc.test.ts`). Analogamente i moduli barrel `src/features/*/index.ts` non sono importati da `App.tsx` né da alcuna vista.
- **Impatto:** La funzionalità UI del ledger SHA-256 dry-run completo è irraggiungibile per l'utente finale; i barrel inutilizzati aggiungono superficie morta da mantenere.
- **Raccomandazione di fix:** Collegare `DryRunLedgerModal` e `executeFullDryRun` in `ServicesView` / `SyncApplyPanel` (o rimuoverli se deprecati) e fare pulizia dei barrel in `src/features/*`.

#### [AUD-047] Lacune di strictness TypeScript e cast non sicuri su errori `unknown`
- **Area:** Frontend TypeScript (`ui/`)
- **File e righe:** `ui/tsconfig.json:19-20`; `ui/src/components/ui/select.tsx:24`; `ui/src/components/ui/tabs.tsx:44,86`; `ui/src/App.tsx:170,191,210,240`; `ui/src/components/shell/FirstRunBanner.tsx:130`; `ui/src/components/views/performance/PerformanceView.tsx:330,350`
- **Evidenza osservata:** `tsconfig.json:19-20` imposta `"noUnusedLocals": false, "noUnusedParameters": false`, mascherando import inutilizzati in almeno 9 file (`EarTrumpetSettings.tsx:4,6,7,9-11`, `DryRunLedgerModal.tsx:12,13,15,17`, `StatusBarView.tsx:9`, `YasbCssEditor.tsx:3,5,7,8`, `FluentFlyoutEditor.tsx:3,12`, `ServicesView.tsx:16`, `WindhawkModsManager.tsx:9,12`, `ModSourceViewer.tsx:4`, `PerformanceView.tsx:12,15`). `SelectProps.onChange` usa `any`, `Tabs` ricorre a `@ts-expect-error`, e i `catch` eseguono cast diretti `(err as Error).message`.
- **Impatto:** Accumulo di import morti, perdita di type safety in `Select` e potenziale `undefined` nei messaggi di errore se viene lanciata una stringa (come tipico dei rejection IPC Tauri).
- **Raccomandazione di fix:** Abilitare `noUnusedLocals` e `noUnusedParameters`, rimuovere gli import superflui, tipizzare `SelectProps` in modo generico, sostituire il prop cloning in `Tabs` con React Context e introdurre un helper `extractErrorMessage(err: unknown)`.

#### [AUD-048] Deficit di accessibilità in modali, tab, toast ed elementi `<div>` cliccabili
- **Area:** Frontend Accessibilità (`ui/src/components/`)
- **File e righe:** `ui/src/components/ui/dialog.tsx:41-70`; `ui/src/components/shell/FirstRunBanner.tsx:170-206`; `ui/src/components/ui/tabs.tsx:75-167`; `ui/src/components/ui/toast.tsx:61-97`; `ui/src/components/views/tiling/WorkspaceListEditor.tsx:158-166`; `ui/src/components/views/statusbar/YasbWidgetOrganizer.tsx:299-307`; `ui/src/components/views/performance/PresetCards.tsx:136-146`; `ui/src/components/views/statusbar/YasbCssEditor.tsx:149-153`
- **Evidenza osservata:** `Dialog` e la modale di `FirstRunBanner` mancano di `role="dialog"`, `aria-modal="true"`, `aria-labelledby`, chiusura con `Escape` e gestione del focus. `Tabs` non espone `role="tablist"`/`"tab"`/`"tabpanel"` né `aria-selected`. `ToastProvider` manca di `aria-live="polite"`. I pulsanti icona di chiusura (`FirstRunBanner.tsx:170,200`, `toast.tsx:89`) non hanno `aria-label`. Card e pillole interattive usano `<div onClick>` senza supporto da tastiera.
- **Impatto:** Utenti con tastiera o screen reader non possono navigare le tab, chiudere modali con `Escape` o interagire con i selettori card/pill.
- **Raccomandazione di fix:** Aggiungere ruoli e attributi WAI-ARIA, gestione `Escape`, `aria-label` sui bottoni icona e sostituire i `<div>` cliccabili con `<button>`.

#### [AUD-049] GitHub Actions non pinnate a SHA e installazione Pester senza pinning né verifica publisher
- **Area:** CI/CD Security (`.github/workflows/`)
- **File e righe:** `.github/workflows/ci.yml:22,27,60,63,68,91,94,99,125,128,133,163,179`; `.github/workflows/release.yml:13,21,24,29,36,57`
- **Evidenza osservata:** Tutte le action esterne utilizzano tag mobili (`actions/checkout@v4`, `pnpm/action-setup@v4`, `actions/setup-node@v4`, `actions/cache@v4`, `dtolnay/rust-toolchain@stable`, `softprops/action-gh-release@v2` con `contents: write` in `release.yml:13`). In `ci.yml:27`, `Install-Module -Name Pester -MinimumVersion 5.5.0 -Force -SkipPublisherCheck -Scope CurrentUser` disattiva la verifica del certificato publisher e non fissa la versione esatta.
- **Impatto:** Esposizione supply-chain in caso di compromissione dei tag upstream o di pacchetti PowerShell Gallery, particolarmente critica in `release.yml` dove il token ha permessi di scrittura sulle release.
- **Raccomandazione di fix:** Pinnare ogni `uses:` al commit SHA a 40 caratteri (con commento di versione) e installare Pester con `-RequiredVersion` rimuovendo `-SkipPublisherCheck`.

#### [AUD-050] Path cache Rust rotto in CI e `runner/` escluso da Dependabot
- **Area:** CI/CD & Dependency Management (`.github/`)
- **File e righe:** `.github/workflows/ci.yml:106-107,141`; `.github/dependabot.yml:1-18`
- **Evidenza osservata:** `ci.yml:106` mette in cache `ui/src-tauri/target/`, directory vuota sotto il workspace Cargo alla radice (che compila in `target/`), e le chiavi alle righe 107 e 141 fanno hash su `Cargo.toml` invece che su `Cargo.lock` (peraltro assente). Inoltre `.github/dependabot.yml:14-18` monitora l'ecosistema `cargo` solo in `/ui/src-tauri`, escludendo `/runner`.
- **Impatto:** Cache CI di `rust-tauri-quality` sempre mancata e aggiornamenti/CVE delle dipendenze di `runner/` non segnalati da Dependabot.
- **Raccomandazione di fix:** Mettere in cache la directory root `target/` usando `hashFiles('**/Cargo.lock')` e aggiungere `/runner` (o `/`) in `.github/dependabot.yml`.

#### [AUD-051] Stato runtime `themes/.current_perf` tracciato in Git e glob `themes/` non filtrati
- **Area:** Repository Hygiene & Build Packaging
- **File e righe:** `themes/.current_perf:1`; `.gitignore:14-24`; `runner/src/assets.rs:14`; `ui/src-tauri/tauri.conf.json:47`; `scripts/Set-PerformanceProfile.ps1:127`
- **Evidenza osservata:** `themes/.current_perf` (`balanced`) è tracciato in Git, a differenza di `themes/.current_theme` ignorato in `.gitignore:21`; cambiare profilo con `Set-PerformanceProfile.ps1:127` sporca il working tree. Inoltre sul disco persistono `coverage.xml` (non tracciato) e `coverage/`, e `.gitignore` non copre `themes/.current_perf`, `*.sha256` o `SHA256SUMS.txt`. Infine `assets.rs:14` (`include_dir!("$CARGO_MANIFEST_DIR/../themes")`) e `tauri.conf.json:47` (`"../../themes/**/*"`) includono ciecamente tutto `themes/`, rischiando di impacchettare `.current_theme` o `.backups/` locali.
- **Impatto:** Working tree sporco durante l'uso locale e possibile inclusione di stato utente o backup nei binari/installer compilati da checkout sporchi.
- **Raccomandazione di fix:** Rimuovere `themes/.current_perf` dall'indice Git (`git rm --cached`), aggiungerlo con `*.sha256` e `SHA256SUMS.txt` a `.gitignore`, eliminare lo stale `coverage.xml` locale e restringere i glob di `assets.rs` e `tauri.conf.json` ai soli file JSON/schema previsti.

#### [AUD-052] `CHANGELOG.md`: affermazioni di sicurezza non implementate e omissione di `komoyasb-run.exe` / Windows Sandbox
- **Area:** Documentazione (`CHANGELOG.md`)
- **File e righe:** `CHANGELOG.md:8-10,37,40`; `.github/workflows/release.yml:42-66`; `bootstrap.ps1:110-168`
- **Evidenza osservata:** `CHANGELOG.md:37` dichiara che `release.yml` produce `"signed NSIS installers"`, ma `release.yml` non esegue alcuna firma Authenticode. La riga 40 attribuisce a `bootstrap.ps1` una `"SHA-256 integrity verification"` automatica, che invece non esiste su `git clone` e viene saltata su ZIP senza `-ExpectedSha256` né `.sha256`. Infine, né `[1.0.0]` né `[Unreleased]` citano `runner/` (`komoyasb-run.exe`) o `Start-InstallSandbox.ps1` / `Test-SandboxIsolation.ps1` introdotti dal commit `2e384c0`.
- **Impatto:** Informazioni fuorvianti sulle garanzie di firma e integrità del software rilasciato e changelog incompleto rispetto alle funzionalità presenti.
- **Raccomandazione di fix:** Rimuovere l'indicazione di firma (o implementare la firma Authenticode), chiarire che la verifica SHA-256 di bootstrap richiede `-ExpectedSha256` e documentare runner e sandbox.

#### [AUD-053] `SECURITY.md`: email `.local` non instradabile e conteggio asserzioni incoerente con `Invoke-AllTests.ps1`
- **Area:** Documentazione & Security Policy (`SECURITY.md`)
- **File e righe:** `SECURITY.md:25,78`; `.github/pull_request_template.md:29`; `scripts/Invoke-AllTests.ps1:366-367`; `scripts/Test-SecurityAndRootless.ps1`
- **Evidenza osservata:** `SECURITY.md:25` indica come contatto `security@komoyasb.local` (dominio mDNS RFC 6762 non instradabile su Internet). Inoltre `SECURITY.md:78`, `.github/pull_request_template.md:29`, `docs/RELEASE_CICD_ARCHITECTURE.md:502` e `docs/RELEASE_CHECKLIST.md:22` riportano 18 asserzioni di sicurezza (verificate: 18 chiamate `Assert-SecurityRule -Name` in `Test-SecurityAndRootless.ps1`), mentre `Invoke-AllTests.ps1:366-367` stampa `"PASS (9/9 rules)"` hardcoded.
- **Impatto:** I segnalatori esterni non possono contattare l'indirizzo email indicato e i report dei test mostrano numeri discordanti.
- **Raccomandazione di fix:** Sostituire `security@komoyasb.local` con un recapito reale o indirizzare esclusivamente verso GitHub Private Vulnerability Reporting, e far parsare a `Invoke-AllTests.ps1` il conteggio effettivo da `Test-SecurityAndRootless.ps1`.

#### [AUD-054] `docs/ARCHITECTURE.md` e `docs/AUDIT_ARCHITECTURE.md` obsoleti con layout `src/*` inesistente e path locali hardcoded
- **Area:** Documentazione (`docs/`)
- **File e righe:** `docs/ARCHITECTURE.md:6,19,34-76,103,247-252`; `docs/AUDIT_ARCHITECTURE.md:19,61-64,105-154`; `docs/BOOTSTRAP_HOTFIX_ARCHITECTURE.md:246`
- **Evidenza osservata:** `docs/ARCHITECTURE.md:6` riporta ancora `Draft / Phase 1 Review` e alle righe 34-76 descrive una struttura fittizia `src/tiling/`, `src/statusbar/`, `src/core/`, `src/launcher_shell/`, `src/media_osd/` omettendo `configs/`, `scripts/`, `runner/`, `ui/` e `tests/`. Sia `docs/ARCHITECTURE.md:103` sia `docs/BOOTSTRAP_HOTFIX_ARCHITECTURE.md:246` contengono path locali dello sviluppatore (`C:\Users\gyove\Projects\komoyasb\...`). Anche `docs/AUDIT_ARCHITECTURE.md` cita path inesistenti (`src/core/`, `configs/shell/windhawk_mods/`, `configs/shell/apply-windhawk-mods.ps1`, `configs/polish/sync-wallpaper.ps1`, `configs/yasb/custom_widgets/*`).
- **Impatto:** `README.md:381` rimanda a `docs/ARCHITECTURE.md` come documento architetturale principale, disorientando i nuovi contributori.
- **Raccomandazione di fix:** Riscrivere `docs/ARCHITECTURE.md` allineandolo alla struttura reale (`configs/`, `scripts/`, `themes/`, `runner/`, `ui/`, `tests/`, `docs/`) con path relativi, e contrassegnare i vecchi documenti di design dello swarm come archiviati/storici.

---

### Severità Bassa

#### [AUD-055] Errori silenziosi nei path di lettura/scoperta e gestione di `UI_SANDBOX_DIR=""`
- **Area:** Rust (`ui/src-tauri/`, `runner/`)
- **File e righe:** `ui/src-tauri/src/commands/theme.rs:165-188`; `ui/src-tauri/src/commands/system.rs:901-968,1122`; `ui/src-tauri/src/commands/statusbar.rs:536-546`; `runner/src/main.rs:73,97-128`; `runner/src/config.rs:129-131`
- **Evidenza osservata:** `get_themes` e `get_backups` scartano silenziosamente errori di `read_dir`/parsing; `get_eartrumpet_config` usa `unwrap_or_default()` e ripiega su `"Light"` quando `"Theme"` non è `"System"`/`"Dark"` (mentre in assenza del file restituisce `"System"`). In `runner/src/main.rs:73` e `config.rs:129`, `UI_SANDBOX_DIR=""` attiva `dry_run = true` con `PathBuf::from("")`, e `main.rs:97` salta `sync_all_templates` durante `--start --dry-run`.
- **Impatto:** Problemi di lettura o file corrotti passano inosservati; una variabile d'ambiente vuota attiva impropriamente il dry-run su path vuoto.
- **Raccomandazione di fix:** Esporre warning di I/O o parsing, filtrare `!s.trim().is_empty()` su `UI_SANDBOX_DIR` in `runner` ed eseguire `sync_all_templates` anche in `--start --dry-run`.

#### [AUD-056] Collisione di slug e sovrascrittura silenziosa in `save_theme`
- **Area:** Backend Tauri (`ui/src-tauri/src/commands/theme.rs`)
- **File e righe:** `ui/src-tauri/src/commands/theme.rs:213-235,339-342`
- **Evidenza osservata:** Nomi di temi diversi come `"Nord!"` e `"Nord?"` normalizzano entrambi a `"nord.json"`, e nomi privi di caratteri alfanumerici ripiegano tutti su `"custom-theme.json"`, sovrascrivendo i file esistenti senza controllo.
- **Impatto:** Perdita accidentale di temi personalizzati con slug equivalente.
- **Raccomandazione di fix:** Verificare se il file di destinazione esiste già per un `theme.name` diverso e restituire un errore di conflitto o disambiguare il nome file.

#### [AUD-057] Dipendenze, feature e codice morto inutilizzati nei crate Rust
- **Area:** Rust Workspace (`runner/`, `ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/Cargo.toml:17,21,23,30`; `runner/Cargo.toml:20,34`; `runner/src/render.rs:272-273`; `runner/src/cli.rs:48-50`; `runner/src/config.rs:25,29,35,38,165`; `ui/src-tauri/src/utils/process.rs:179`
- **Evidenza osservata:** In `ui/src-tauri/Cargo.toml`, `tauri-plugin-shell`, `notify` e la feature `Win32_System_Registry` di `windows` sono inutilizzati (e `tokio` usa `features = ["full"]`). In `runner/Cargo.toml`, `serde_yaml` è usato solo in `runner/tests/test_render.rs` (va in `[dev-dependencies]`) e `Win32_UI_WindowsAndMessaging` è inutilizzato. Sono inoltre morti: il `Vec` ordinato `keys` in `render.rs:272-273`, `CliOptions.{ui, register_startup, unregister_startup}` (`cli.rs:48-50`), `RunnerError::{Cli, Process, ThemeNotFound, Win32}` e `ThemeMap` (`config.rs`), e `run_command_binary` (`process.rs:179`, usato solo nei test).
- **Impatto:** Tempi di compilazione più lunghi, superficie di dipendenze superflua e warning del compilatore.
- **Raccomandazione di fix:** Rimuovere dipendenze/feature/codice morto e spostare `serde_yaml` in `[dev-dependencies]` in `runner/Cargo.toml`.

#### [AUD-058] Duplicazione di codice tra `runner/` e `ui/src-tauri/`
- **Area:** Architettura Rust (`runner/`, `ui/src-tauri/`)
- **File e righe:** `runner/src/render.rs:376-448` vs `ui/src-tauri/src/utils/atomic_write.rs:49-186`; `runner/src/privilege.rs:25-63` vs `ui/src-tauri/src/commands/system.rs:49-105`; `runner/src/render.rs:501` vs `runner/src/services.rs:64` vs `ui/src-tauri/src/commands/system.rs:319`
- **Evidenza osservata:** La scrittura atomica tramite `MoveFileExW` con backoff e il controllo privilegi `TokenElevation` sono duplicati nei due crate (`system.rs:49-100` usa persino `extern "system"` grezzo anziché il crate `windows` già in `Cargo.toml`), ed esistono tre struct ledger tra loro incompatibili.
- **Impatto:** Bugfix o hardening (come `ERROR_LOCK_VIOLATION`) applicati a un crate non arrivano all'altro.
- **Raccomandazione di fix:** Estrarre un crate libreria condiviso nel workspace (`komoyasb-core`) per scritture atomiche, controllo privilegi, validazione path e schemi ledger.

#### [AUD-059] `Set-OsPerformance.ps1`: crash in StrictMode su profilo `custom` parziale
- **Area:** PowerShell Scripts (`scripts/Set-OsPerformance.ps1`)
- **File e righe:** `scripts/Set-OsPerformance.ps1:301-306`
- **Evidenza osservata:** Legge `$osConfig.komorebi_priority`, `yasb_priority`, `background_eco_qos` e `disable_windows_animations` direttamente sotto `Set-StrictMode -Version Latest` senza controllare `.PSObject.Properties[...]`.
- **Impatto:** Eccezione runtime se un profilo `custom` omette anche una sola chiave opzionale.
- **Raccomandazione di fix:** Proteggere ogni lookup tramite `.PSObject.Properties` con fallback ai valori di `balanced`.

#### [AUD-060] `Environment.psm1`: `ConvertTo-JsonSafe` muta l'oggetto input e `Get-InstalledWingetPackages` sovra-matcha versioni
- **Area:** PowerShell Lib (`scripts/lib/Environment.psm1`)
- **File e righe:** `scripts/lib/Environment.psm1:110-113,504-526`
- **Evidenza osservata:** Le righe 504-512 mutano in-place `$InputObject["Backups"]` / `$InputObject.Backups` e la regex alle righe 520-526 gestisce solo due livelli di graffe; le righe 110-113 aggiungono numeri di versione puntati (es. `0.1.28`) nell'HashSet degli ID pacchetto Winget.
- **Impatto:** Effetti collaterali sugli oggetti del chiamante e possibili falsi positivi nella verifica dei pacchetti installati.
- **Raccomandazione di fix:** Non mutare l'oggetto passato dal chiamante e limitare il parsing Winget alla colonna ID.

#### [AUD-061] `TemplateEngine.psm1`: istanze `SHA256` non disposte ed escaping JSON incompleto
- **Area:** PowerShell Lib (`scripts/lib/TemplateEngine.psm1`)
- **File e righe:** `scripts/lib/TemplateEngine.psm1:307-314,328,362`
- **Evidenza osservata:** Le istanze `SHA256::Create()` create alle righe 328 e 362 non vengono liberate con `.Dispose()`, e l'escaping per `.json` sostituisce solo `\` e `"`, tralasciando `\r`, `\n`, `\t`.
- **Impatto:** Leak di handle crittografici su run prolungati e possibile JSON invalido se i valori dei token contengono newline o tab.
- **Raccomandazione di fix:** Usare `try/finally` con `.Dispose()` (o richiamare `Get-Sha256Hash`) ed eseguire escaping completo dei caratteri di controllo JSON.

#### [AUD-062] `Get-KomorebiStatus.ps1`: controllo indice negativo mancante ed `exit 0` in-process
- **Area:** YASB Custom Widget (`configs/yasb/widgets/Get-KomorebiStatus.ps1`)
- **File e righe:** `configs/yasb/widgets/Get-KomorebiStatus.ps1:38,47-56,74`
- **Evidenza osservata:** Verifica `< @($elements).Count` senza `-ge 0` (in PowerShell indici negativi indicizzano dalla coda dell'array); alle righe 38 e 74 usa `exit 0`, terminando l'eventuale shell chiamante se invocato in-process.
- **Impatto:** Comportamento imprevisto con indici negativi da `komorebic state` e chiusura della shell in invocazioni dot-sourced/in-process.
- **Raccomandazione di fix:** Aggiungere `-ge 0` ai controlli di indice e sostituire `exit 0` con `return`.

#### [AUD-063] `Set-PerformanceProfile.ps1`: exit code `komorebic` ignorato e inoltro `-DryRun:$DryRun` invece di `$isDry`
- **Area:** PowerShell Scripts (`scripts/Set-PerformanceProfile.ps1`)
- **File e righe:** `scripts/Set-PerformanceProfile.ps1:149,167-168`
- **Evidenza osservata:** Registra `"Reloaded komorebi configuration."` anche quando `komorebic reload-configuration` esce con codice non zero, e alle righe 167-168 inoltra `-DryRun:$DryRun` anziché `-DryRun:$isDry`, perdendo eventuali contesti shadow ereditati dall'ambiente.
- **Impatto:** Falso successo di reload e perdita della propagazione dry-run quando attivata tramite `UI_SANDBOX_DIR` / `DryRunContext`.
- **Raccomandazione di fix:** Verificare `$LASTEXITCODE -eq 0` e passare `-DryRun:$isDry`.

#### [AUD-064] `watchdog.ps1` e `build-release.ps1`: mismatch docstring, switch `-Portable` morto, crash `ParseInput` e `StreamWriter` non protetti
- **Area:** PowerShell Scripts (`scripts/watchdog.ps1`, `build-release.ps1`)
- **File e righe:** `scripts/watchdog.ps1:5,384-405`; `build-release.ps1:38,69,207-249`
- **Evidenza osservata:** `watchdog.ps1:5` documenta un backoff esponenziale, ma il loop di monitoraggio usa un `$PollIntervalSeconds` fisso. `build-release.ps1:38` dichiara `[switch]$Portable` mai usato, `ParseInput` alla riga 69 lancia eccezione su file `.ps1` da 0 byte, e gli oggetti `StreamWriter` (righe 207, 227, 245) non sono chiusi in `try/finally`.
- **Impatto:** Comportamento di monitoraggio diverso dalla documentazione, parametro CLI inerte e possibili handle file aperti in caso di errore durante il build release.
- **Raccomandazione di fix:** Implementare il backoff o aggiornare il commento in `watchdog.ps1`; rimuovere o implementare `-Portable`, usare `ParseFile` e proteggere ogni `StreamWriter` con `try/finally`.

#### [AUD-065] Fallback IPC silenziosi in caricamento, palette hardcoded in `StatusBar`, promise clipboard e chiamate duplicate
- **Area:** Frontend React (`ui/src/`)
- **File e righe:** `ui/src/components/views/tiling/TilingView.tsx:92-104`; `ui/src/components/views/performance/PerformanceView.tsx:270-272`; `ui/src/components/views/mods/WindhawkModsManager.tsx:68-71`; `ui/src/components/views/services/ServicesView.tsx:95-97`; `ui/src/components/views/statusbar/*.tsx`; `ui/src/components/views/statusbar/YasbCssEditor.tsx:59`; `ui/src/components/views/services/SyncApplyPanel.tsx:57`; `ui/src/components/views/tiling/ShortcutRecorder.tsx:130`; `ui/src/App.tsx:118`; `ui/src/components/shell/FirstRunBanner.tsx:63`
- **Evidenza osservata:** Gli errori di caricamento iniziale in `TilingView`, `PerformanceView`, `WindhawkModsManager` e `ServicesView` sono catturati senza banner di errore UI (mostrando dati fallback silenziosamente). Le viste in `statusbar/*.tsx` usano classi colore hardcoded (`zinc-*`/`blue-*`/`indigo-*`) invece delle variabili `--color-*`. `YasbCssEditor.tsx:59` e `SyncApplyPanel.tsx:57` invocano `navigator.clipboard.writeText(...)` senza `.catch()`. `ShortcutRecorder.tsx:130` usa `.substr()` deprecato. `App.tsx:118` e `FirstRunBanner.tsx:63` invocano entrambi `getPrivilegeStatus()`.
- **Impatto:** Errori di caricamento invisibili all'utente, incoerenze visive di tema nella vista StatusBar e rejection non gestite sugli appunti.
- **Raccomandazione di fix:** Mostrare banner di avviso sui fallback, migrare `StatusBar` ai token semantici CSS, gestire errori clipboard, sostituire `.substr` con `.slice` e passare `isRootless` come prop a `FirstRunBanner`.

#### [AUD-066] Qualità della suite di test frontend (`as any` nei mock e scope unitario isolato)
- **Area:** Frontend Tests (`ui/src/`)
- **File e righe:** `ui/src/App.test.tsx:142-178`; `ui/src/components/views/performance/PerformanceView.test.tsx:25-46`; `ui/src/components/views/statusbar/StatusBarView.test.tsx:52,160-162`; `ui/src/components/views/tiling/KomorebiGeometryEditor.test.tsx:13`; `ui/src/test/setup.ts:4-22`
- **Evidenza osservata:** Un uso esteso di `as any` nei payload mockati aggira il controllo di tipo TypeScript rispetto a `ipc.ts` (ad esempio `KomorebiGeometryEditor.test.tsx:13` usa `'Rounded'` invece del valore `'rounded'` effettivamente presente in `configs/komorebi/komorebi.json:16`), nascondendo i reali disallineamenti di schema.
- **Impatto:** Tutti i 382 test passano pur in presenza di bug di contratto tra configurazioni reali, Rust e React.
- **Raccomandazione di fix:** Tipizzare rigorosamente tutte le fixture con i tipi di `src/types/ipc.ts` e aggiungere test di contratto contro i file reali in `configs/*` e `themes/*.json`.

#### [AUD-067] Drift documentale minore tra guide, checklist e specifiche architetturali
- **Area:** Documentazione (`CONTRIBUTING.md`, `docs/`)
- **File e righe:** `CONTRIBUTING.md:158,163`; `docs/RELEASE_CHECKLIST.md:47,53,100,105`; `docs/SINGLE_EXE_RUNNER_ARCHITECTURE.md:57,138,394-400`; `docs/TESTING_COVERAGE_ARCHITECTURE.md:19-43,504-543`; `docs/SANDBOX_ARCHITECTURE.md:344`; `docs/RELEASE_CICD_ARCHITECTURE.md:38,56,302,322,511`
- **Evidenza osservata:**
  - `CONTRIBUTING.md:163` e `docs/RELEASE_CHECKLIST.md:100` omettono i job CI `rust-runner-quality` (`ci.yml:120`) e `sandbox-isolation-gate` (`ci.yml:174`).
  - `docs/RELEASE_CHECKLIST.md:47,105` omette `runner/Cargo.toml` dal bump di versione e non cita `komoyasb-run.exe` / `*.sha256` tra gli artefatti di release (e indica `dist/Komoyasb-Control-Center-Setup.exe` invece del nome NSIS versionato generato da Tauri).
  - `docs/SINGLE_EXE_RUNNER_ARCHITECTURE.md:57` cita un `runner/build.rs` inesistente, alla riga 138 mostra `include_str!("../performance.json")` (mentre `runner/src/assets.rs:17` usa `$CARGO_MANIFEST_DIR/../performance.json`) e alle righe 394-400 usa `-p komoyasb-run` invece di `--manifest-path runner/Cargo.toml`.
  - `docs/TESTING_COVERAGE_ARCHITECTURE.md:504` conta `36 commands` (in realtà `ui/src-tauri/src/lib.rs:29-78` ne registra 37, includendo `get_privilege_status` alla riga 77) e omette `runner/tests/*.rs`.
  - `docs/SANDBOX_ARCHITECTURE.md:344` chiama il job CI `sandbox-installation-safety` invece di `sandbox-isolation-gate`.
- **Impatto:** Attrito operativo durante rilasci e onboarding.
- **Raccomandazione di fix:** Riallineare nomi dei job CI, elenco artefatti di release, conteggio comandi IPC e riferimenti al crate `runner/`.

---

### Severità Informativa

#### [AUD-068] Stub `ShouldProcess` vuoti e `whkdrc.template` identico a `whkdrc`
- **Area:** PowerShell & Configs
- **File e righe:** `scripts/sync-theme.ps1:43-45`; `scripts/Set-PerformanceProfile.ps1:38-40`; `scripts/Set-OsPerformance.ps1:37`; `configs/komorebi/whkdrc.template`
- **Evidenza osservata:** Tre script contengono blocchi vuoti `if ($PSCmdlet.ShouldProcess(...)) {}`; inoltre `configs/komorebi/whkdrc.template` non contiene alcun segnaposto `{{...}}` ed è identico byte-per-byte (SHA-256) a `configs/komorebi/whkdrc`.
- **Impatto:** Rumore nel codice e ridondanza di manutenzione tra due file identici.
- **Raccomandazione di fix:** Rimuovere gli stub `ShouldProcess` vuoti e trasformare `whkdrc.template` in un vero template o eliminare la copia ridondante.

#### [AUD-069] Note su capability Tauri, CSP e hook NSIS
- **Area:** Tauri Configuration (`ui/src-tauri/`)
- **File e righe:** `ui/src-tauri/capabilities/default.json:5-8`; `ui/src-tauri/tauri.conf.json:32`; `ui/src-tauri/nsis/hooks.nsh:7-12`
- **Evidenza osservata:** `capabilities/default.json` concede correttamente il set minimo `core:default` alla sola finestra `main`; `tauri.conf.json:32` consente `'unsafe-inline'` per gli stili e `https:` per le immagini nella CSP; `nsis/hooks.nsh:7-12` definisce gli hook installer NSIS.
- **Impatto:** Configurazione capability già ben ristretta; `'unsafe-inline'` in `style-src` è tipico per inline style dinamici ma migliorabile nel lungo periodo.
- **Raccomandazione di fix:** Mantenere ristretta `capabilities/default.json`; valutare un eventuale restringimento di `img-src` contestualmente alla correzione di `assetProtocol` (`AUD-043`).

---

## 5. Debito Tecnico, Igiene del Repository & Drift Documentale

- **Duplicazioni cross-crate e logica dispersa:** I crate `runner` e `ui/src-tauri` duplicano scrittura atomica (`MoveFileExW`), controllo elevazione (`TokenElevation` con FFI grezzo in `system.rs`) e strutture `DryRunLedger` incompatibili (`AUD-058`). Anche il wrapper `Invoke-AllTests.ps1` e la CI applicano criteri differenti su copertura e crate testati (`AUD-022`).
- **Artefatti, lockfile e stato locale:** Mancano del tutto `Cargo.lock` (`AUD-023`), mentre in `ui/` coesistono `pnpm-lock.yaml` e un `package-lock.json` fermo alla v0.1.0 (`AUD-016`). Il file di stato runtime `themes/.current_perf` è tracciato in Git (`AUD-051`) e i glob di `assets.rs` / `tauri.conf.json` possono includere file locali da `themes/`. Sul disco era presente anche `coverage.xml` stantio (ignorato in `.gitignore`).
- **Drift tra documentazione e codice reale:** `README.md` (`AUD-024`), `CHANGELOG.md` (`AUD-052`), `SECURITY.md` (`AUD-053`), `docs/ARCHITECTURE.md` / `docs/AUDIT_ARCHITECTURE.md` (`AUD-054`) e diverse checklist (`AUD-067`) descrivono path inesistenti (`src/*`, `windhawk-mods`), scorciatoie errate (`Alt + T`, `Alt + Shift + Q`), garanzie di firma/checksum non presenti e comandi standalone (`--ui`) non soddisfatti dall'implementazione attuale.

---

## 6. Programmazione e Piano di Esecuzione dei Fix

Questo piano traduce tutti i **69 finding verificati** (`AUD-001`–`AUD-069`) in **51 task atomici** (`FIX-RS-*`, `FIX-PS-*`, `FIX-UI-*`, `FIX-CI-*`, `FIX-HYG-*`, `FIX-DOC-*`) distribuiti su **5 Wave sequenziali (`W0`–`W4`)**. La partizione garantisce **zero collisioni di file all'interno di ciascuna Wave o sub-wave parallela** e definisce gate di uscita oggettivi prima del passaggio alla Wave successiva.

---

### 6.1 Strategia a Wave (W0–W4) e Dipendenze

```text
[W0: Sblocco Compilazione, Lockfile & Isolamento Dry-Run Critico]
  ├── Rust: FIX-RS-01, FIX-RS-02 ──▶ FIX-RS-03 (Cargo.lock)
  ├── UI:   FIX-UI-01 (ESLint, rimozione package-lock.json, tauri.conf.json:8-10)
  ├── CI:   FIX-CI-01 (.gitignore, dopo FIX-UI-01 & FIX-RS-03)
  └── PS:   FIX-PS-01, FIX-PS-02, FIX-PS-03
        │
        ▼ (Gate W0: cargo check/test --workspace --locked, pnpm lint/tsc/test/build, PS host-safety)
[W1: Sicurezza Critica, Validazione Input, Sandbox & Integrità Test]
  ├── W1a (parallelo): FIX-RS-04, FIX-RS-05, FIX-RS-07, FIX-UI-02, FIX-UI-03, FIX-CI-02, FIX-PS-05, FIX-PS-06, FIX-PS-07, FIX-PS-08
  └── W1b (dopo W1a):  FIX-RS-06 (dopo RS-04/05), FIX-PS-04 (dopo PS-06)
        │
        ▼ (Gate W1: suite sicurezza Rust & PS, Test-SecurityAndRootless, verify-host-safety, Invoke-AllTests onesto)
[W2: Bug Funzionali UI/Windhawk/Servizi/CI & Unificazione Path Runtime]
  ├── W2a (parallelo): FIX-UI-04, FIX-UI-05, FIX-UI-06, FIX-PS-09, FIX-PS-11, FIX-PS-12, FIX-RS-08, FIX-RS-09, FIX-CI-03
  ├── W2b (parallelo): FIX-PS-10 (dopo PS-09), FIX-PS-13 (dopo PS-11), FIX-RS-10 (dopo RS-09), FIX-RS-11 (dopo RS-06/09), FIX-CI-04 (dopo CI-03)
  └── W2c (dopo W2b):  FIX-RS-12 (unificazione data_root su state.rs + tutti i commands/*.rs)
        │
        ▼ (Gate W2: test integrazione Tauri, Test-FullDryRun, Test-SandboxIsolation, ci.yml/release.yml validi)
[W3: Refactoring, Hardening, Accessibilità & Qualità dei Test]
  ├── Rust (seriale): W3a FIX-RS-13 ──▶ W3b FIX-RS-14 ──▶ W3c FIX-RS-15
  ├── PS   (seriale): W3a (FIX-PS-14, FIX-PS-15) ──▶ W3b (FIX-PS-16, FIX-PS-17) ──▶ W3c FIX-PS-18
  └── UI   (seriale): W3a FIX-UI-07 ──▶ W3b (FIX-UI-08a, FIX-UI-08b, FIX-UI-08c) ──▶ W3c FIX-UI-09
        │
        ▼ (Gate W3: cargo clippy -- -D warnings, cargo test --workspace --locked, Pester v5 >=90%, tsconfig strict + vite build)
[W4: Documentazione & Igiene Finale]
  └── Parallelo: FIX-HYG-01, FIX-DOC-01, FIX-DOC-02
        │
        ▼ (Gate W4: working tree pulito, git ls-files themes/ verificato, audit link/shortcut/path a 0 mismatch)
```

| Wave | Obiettivo | Task inclusi | Gate di Uscita (Criterio di Passaggio) |
| :--- | :--- | :--- | :--- |
| **W0** | Sblocco compilazione Rust, unificazione lockfile, ESLint e guardie dry-run/boundary critiche | `FIX-RS-01`..`03`, `FIX-UI-01`, `FIX-CI-01`, `FIX-PS-01`..`03` | `cargo test --workspace --locked` verde; `pnpm run lint && npx tsc --noEmit && pnpm run test && npx vite build` verdi; `ui/package-lock.json` assente; `Cargo.lock` committato; `bootstrap.ps1 -DryRun` e `uninstall.ps1` / `DryRunContext.psm1` protetti. |
| **W1** | Chiusura falle di sicurezza, sanitizzazione IPC/Sandbox, integrità suite QA e alignment `build-release.ps1` | `FIX-RS-04`..`07`, `FIX-UI-02`..`03`, `FIX-CI-02`, `FIX-PS-04`..`08` | `verify-host-safety.ps1` e `Test-SecurityAndRootless.ps1` (18/18) verdi; `Invoke-AllTests.ps1` privo di falsi `PASS`; `BumpVersion.Tests.ps1` isolato dal repo live; `build-release.ps1 -Strict` allineato a `pnpm` e `target/` root; tutti i test sicurezza Rust/UI verdi. |
| **W2** | Risoluzione bug funzionali UI, Windhawk, servizi Rust/PS, unificazione path runtime e hardening workflow CI/CD | `FIX-UI-04`..`06`, `FIX-PS-09`..`13`, `FIX-RS-08`..`12`, `FIX-CI-03`..`04` | Tutte le viste UI modificate + `assetProtocol` testate verdi; mod `.wh.cpp` compilabili/hookati; `Test-FullDryRun.ps1` e `Test-SandboxIsolation.ps1` verdi senza fallback fittizi; `AppState::data_root` unificato; `ci.yml` e `release.yml` con SHA pinning e coverage gate. |
| **W3** | Estrazione crate `komoyasb-core`, pulizia dead code, refactoring PS/UI, accessibilità WAI-ARIA e test strict | `FIX-RS-13`..`15`, `FIX-PS-14`..`18`, `FIX-UI-07`, `FIX-UI-08a/b/c`, `FIX-UI-09` | `cargo clippy --workspace --all-targets -- -D warnings` e `cargo test --workspace --locked` verdi; suite Pester v5 verde senza output spurio; `noUnusedLocals`/`noUnusedParameters` attivi in `ui/tsconfig.json`, zero `as any` nei test UI e `contracts.test.ts` verde. |
| **W4** | Rimozione stato tracciato dal repo, restringimento asset bundle e riallineamento completo della documentazione | `FIX-HYG-01`, `FIX-DOC-01`, `FIX-DOC-02` | `git ls-files themes/` limita i tracciati ai 4 JSON/schema; `assets.rs` e `tauri.conf.json:47` non embeddano file locali; `README.md`, `CHANGELOG.md`, `SECURITY.md`, `CONTRIBUTING.md` e `docs/*.md` allineati al codice reale con zero path personali o comandi obsoleti. |

---

### 6.2 Matrice di Copertura Completa (`AUD-001`–`AUD-069`)

| AUD ID | Severità | Area | Task Assegnati | Wave | Note di Riconciliazione |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `AUD-001` | Critica | Rust Runner | `FIX-RS-01` | W0 | Firme `main.rs`, `cli.rs`, `config.rs`, `test_dryrun.rs` |
| `AUD-002` | Critica | Tauri Test | `FIX-RS-02` | W0 | 3° argomento `no_admin` in `system_commands.rs:147` |
| `AUD-003` | Critica | Rust Runner | `FIX-RS-01` | W0 | UTF-8 slicing in `render.rs` |
| `AUD-004` | Alta | Tauri Sandbox | `FIX-RS-04` | W1a | Controllo `ParentDir` prima di `starts_with` e strip `\\?\` |
| `AUD-005` | Alta | Tauri Security | `FIX-RS-05`, `FIX-RS-06` | W1a, W1b | `allowed_roots`/antenati (`RS-05`), `restore_backup` (`RS-06`) |
| `AUD-006` | Alta | Tauri IPC | `FIX-RS-05`, `FIX-RS-06` | W1a, W1b | `validator.rs` (`RS-05`), IPC/`is_sandboxed` (`RS-06`) |
| `AUD-007` | Alta | Rust Runner | `FIX-RS-07` | W1a | Quoting HKCU Run e idempotenza `RegDeleteValueW` |
| `AUD-008` | Alta | Rust Runner | `FIX-RS-01` | W0 | Rimozione doppio prefisso in `assets.rs:extract_dir` |
| `AUD-009` | Alta | PowerShell | `FIX-PS-01` | W0 | Guardia `-DryRun` in `bootstrap.ps1` |
| `AUD-010` | Alta | PS & Docs | `FIX-PS-01`, `FIX-DOC-01` | W0, W4 | Fail-closed SHA-256 (`PS-01`), rimozione `irm \| iex` (`DOC-01`) |
| `AUD-011` | Alta | PowerShell | `FIX-PS-02` | W0 | Boundary separator e allowlist `manifest.json` in `uninstall.ps1` |
| `AUD-012` | Alta | PowerShell Lib | `FIX-PS-03` | W0 | Separatore finale nei 3 check di `DryRunContext.psm1` |
| `AUD-013` | Alta | Windhawk C++ | `FIX-PS-09` | W2a | Chiavi `LoadSettings` e hook/uninit nei 3 `.wh.cpp` |
| `AUD-014` | Alta | PowerShell | `FIX-PS-10` | W2b | `apply-windhawk-mods.ps1` DWM settings, quoting CLI, `Unload` |
| `AUD-015` | Alta | Frontend & CI | `FIX-UI-01`, `FIX-CI-03` | W0, W2a | ESLint + `tauri.conf.json:8-10` (`UI-01`), step lint CI (`CI-03`) |
| `AUD-016` | Alta | Build & Lockfile | `FIX-UI-01`, `FIX-CI-01`, `FIX-CI-02` | W0, W1a | Delete `package-lock.json` (`UI-01`), `.gitignore` (`CI-01`), `build-release.ps1` (`CI-02`) |
| `AUD-017` | Alta | Schema IPC | `FIX-UI-03`, `FIX-RS-10` | W1a, W2b | `<select>` e tipi UI (`UI-03`), normalizzazione Rust (`RS-10`) |
| `AUD-018` | Alta | Frontend React | `FIX-UI-04` | W2a | Desync `editingIndex` su delete in `ShortcutRecorder`/`FloatRulesTable` |
| `AUD-019` | Alta | Frontend React | `FIX-UI-04` | W2a | Race async e merge `SYSTEM_RESERVED` in `ShortcutRecorder` |
| `AUD-020` | Alta | Frontend React | `FIX-UI-05` | W2a | Draft JSON editor, `yasbCss !== null`, barra dinamica YASB |
| `AUD-021` | Alta | CI/CD Release | `FIX-CI-02`, `FIX-CI-04` | W1a, W2b | Path `target/` + `-Strict` (`CI-02`), gate CI in `release.yml` (`CI-04`) |
| `AUD-022` | Alta | QA & CI | `FIX-PS-04`, `FIX-CI-03` | W1b, W2a | Conteggi reali `Invoke-AllTests.ps1` (`PS-04`), JaCoCo in `ci.yml` (`CI-03`) |
| `AUD-023` | Alta | Rust Workspace | `FIX-RS-03`, `FIX-CI-01`, `FIX-CI-03`, `FIX-RS-14` | W0, W2a, W3b | Gen `Cargo.lock` (`RS-03`), `.gitignore` (`CI-01`), cache (`CI-03`), refresh (`RS-14`) |
| `AUD-024` | Alta | Runner & Docs | `FIX-RS-08`, `FIX-DOC-01` | W2a, W4 | Fallback NSIS `--ui` (`RS-08`), fix shortcut/path `README.md` (`DOC-01`) |
| `AUD-025` | Media | Rust Runner | `FIX-RS-07` | W1a | Blocco UNC/assoluti in `guard_traversal`, `sanitize_ledger_path`, `wallpaper.path` |
| `AUD-026` | Media | Backend Tauri | `FIX-RS-09`, `FIX-RS-11` | W2a, W2b | `spawn_blocking` + `CREATE_NO_WINDOW` (`RS-09`), callers + timeout (`RS-11`) |
| `AUD-027` | Media | Rust Runner | `FIX-RS-08` | W2a | Parser CSV `tasklist`, `CREATE_NO_WINDOW`, mapping `flow` in `services.rs` |
| `AUD-028` | Media | Backend Tauri | `FIX-RS-11` | W2b | Stato reale `get_windhawk_mods`, read-only `get_performance_config`, errori `set_performance_profile` |
| `AUD-029` | Media | UI & Tauri | `FIX-UI-02`, `FIX-RS-09`, `FIX-RS-10` | W1a, W2a, W2b | `validation.ts`/`ipc.ts` (`UI-02`), `validator.rs` (`RS-09`), `tiling.rs` (`RS-10`); max 64 char |
| `AUD-030` | Media | Rust Runner | `FIX-RS-08` | W2a | Escaping JSON completo, check `}}`, `ERROR_LOCK_VIOLATION` in `render.rs` |
| `AUD-031` | Media | Architettura | `FIX-RS-12` | W2c | Unificazione `AppState::data_root` e `check_deployment_status` |
| `AUD-032` | Media | Backend Tauri | `FIX-RS-04`, `FIX-RS-06` | W1a, W1b | CSPRNG + `TempShadowGuard` (`RS-04`), adozione RAII in `system.rs`/`performance.rs` (`RS-06`) |
| `AUD-033` | Media | Test Rust | `FIX-RS-15` | W3c | Rimozione `env::set_var` e `unsafe mem::transmute` nei test |
| `AUD-034` | Media | PS Sandbox | `FIX-PS-08` | W1a | Escaping XML, `[ValidatePattern]` su `-Theme`, warning su timeout |
| `AUD-035` | Media | Release Tooling | `FIX-PS-07` | W1a | Aggiunta `runner/Cargo.toml` e isolamento `BumpVersion.Tests.ps1` |
| `AUD-036` | Media | Test PowerShell | `FIX-PS-06` | W1a | Migrazione Pester v5, fix asserzioni rotte, esercizio reale `Test 2.3` |
| `AUD-037` | Media | YASB Widget | `FIX-PS-12` | W2a | `DateTimeOffset` UTC in `Get-GpuMetrics.ps1` |
| `AUD-038` | Media | PS & Configs | `FIX-PS-11` | W2a | `sync-theme.ps1` path diff, FluentFlyout/widget deploy, backup read in DryRun |
| `AUD-039` | Media | PowerShell | `FIX-PS-14` | W3a | Soppressione output `[bool]` e `.Dispose()` sui processi in `watchdog.ps1` |
| `AUD-040` | Media | PS Sandbox | `FIX-PS-13` | W2b | Timing reali `Stopwatch`, fallimento su config mancanti, rimozione fallback ledger |
| `AUD-041` | Media | PS Security Gate | `FIX-PS-05` | W1a | Espansione API mutanti e analisi AST branch-aware in `verify-host-safety.ps1` |
| `AUD-042` | Media | Frontend React | `FIX-UI-04` | W2a | Focus programmatico hotkey `FlowLauncherConfig` e guardie `ShortcutRecorder` |
| `AUD-043` | Media | UI & Tauri Config | `FIX-UI-06` | W2a | `convertFileSrc` + state error in `WallpaperPicker`, `assetProtocol` + CSP in `tauri.conf.json:31-33` |
| `AUD-044` | Media | Frontend React | `FIX-UI-06` | W2a | Sync tema su clone preset, `onDeployed` su `FirstRunBanner`, nome `'Tokyo Night Dark'` |
| `AUD-045` | Media | Frontend React | `FIX-UI-07`, `FIX-UI-08a/b/c` | W3a, W3b | Guardie unmount asincrone e cleanup `setTimeout` |
| `AUD-046` | Media | Frontend React | `FIX-UI-08a`, `FIX-UI-08c` | W3b | Rimozione barrel `src/features/*` (`08a`), cablaggio `DryRunLedgerModal` (`08c`) |
| `AUD-047` | Media | Frontend TS | `FIX-UI-07`, `FIX-UI-08a/b/c`, `FIX-UI-09` | W3a, W3b, W3c | `SelectProps` generico/`TabsContext`/`extractErrorMessage`, pulizia import, flag `tsconfig.json` |
| `AUD-048` | Media | Accessibilità UI | `FIX-UI-07`, `FIX-UI-08a`, `FIX-UI-08b` | W3a, W3b | Ruoli WAI-ARIA, `Escape`/focus trap, `aria-live`, sostituzione `<div onClick>` |
| `AUD-049` | Media | CI/CD Security | `FIX-CI-03`, `FIX-CI-04` | W2a, W2b | Pinning SHA-40 su tutte le action e `-RequiredVersion` Pester senza `-SkipPublisherCheck` |
| `AUD-050` | Media | CI/CD & Deps | `FIX-CI-03`, `FIX-CI-04` | W2a, W2b | Cache `target/` root (`CI-03`), Dependabot `/runner` (`CI-04`) |
| `AUD-051` | Media | Repo Hygiene | `FIX-CI-01`, `FIX-RS-08`, `FIX-HYG-01` | W0, W2a, W4 | `.gitignore` (`CI-01`), filtro `assets.rs` (`RS-08`), untrack `.current_perf` + `tauri.conf.json:47` + embed espliciti (`HYG-01`) |
| `AUD-052` | Media | Documentazione | `FIX-DOC-01` | W4 | Rimozione claim firma NSIS e aggiunta runner/sandbox in `CHANGELOG.md` |
| `AUD-053` | Media | Docs & QA | `FIX-PS-04`, `FIX-DOC-01` | W1b, W4 | Conteggio dinamico `18/18` in `Invoke-AllTests.ps1` (`PS-04`), fix contatto `SECURITY.md` (`DOC-01`) |
| `AUD-054` | Media | Documentazione | `FIX-DOC-02` | W4 | Riscrittura `docs/ARCHITECTURE.md`, banner storico, scrub path `C:\Users\gyove` |
| `AUD-055` | Bassa | Rust | `FIX-RS-08`, `FIX-RS-10`, `FIX-RS-11` | W2a, W2b | `UI_SANDBOX_DIR=""` e start dry-run (`RS-08`), `eartrumpet` (`RS-10`), `read_dir` (`RS-11`) |
| `AUD-056` | Bassa | Backend Tauri | `FIX-RS-11` | W2b | Protezione collisione slug in `save_theme` |
| `AUD-057` | Bassa | Rust Workspace | `FIX-RS-14` | W3b | Rimozione dipendenze/feature/codice morto in `Cargo.toml` e crate Rust |
| `AUD-058` | Bassa | Architettura Rust | `FIX-RS-13` | W3a | Estrazione crate condiviso `crates/komoyasb-core` |
| `AUD-059` | Bassa | PowerShell | `FIX-PS-16` | W3b | Lookup sicuro `.PSObject.Properties` in `Set-OsPerformance.ps1` |
| `AUD-060` | Bassa | PowerShell Lib | `FIX-PS-15` | W3a | `ConvertTo-JsonSafe` immutabile e parsing ID Winget in `Environment.psm1` |
| `AUD-061` | Bassa | PowerShell Lib | `FIX-PS-14` | W3a | `.Dispose()` su `SHA256` ed escaping controllo JSON in `TemplateEngine.psm1` |
| `AUD-062` | Bassa | YASB Widget | `FIX-PS-12` | W2a | Check `-ge 0` e `return` al posto di `exit 0` in `Get-KomorebiStatus.ps1` |
| `AUD-063` | Bassa | PowerShell | `FIX-PS-16` | W3b | Check `$LASTEXITCODE` e inoltro `-DryRun:$isDry` in `Set-PerformanceProfile.ps1` |
| `AUD-064` | Bassa | PS & Build | `FIX-PS-17` | W3b | Backoff `watchdog.ps1`, rimozione `-Portable`, `ParseFile` e `try/finally StreamWriter` in `build-release.ps1` |
| `AUD-065` | Bassa | Frontend React | `FIX-UI-08a`, `FIX-UI-08b`, `FIX-UI-08c` | W3b | Banner fallback IPC, token `--color-*` StatusBar, `.catch()` clipboard, `.slice()`, dedup `getPrivilegeStatus` |
| `AUD-066` | Bassa | Frontend Tests | `FIX-UI-09` | W3c | Rimozione `as any` in 10 test, mock `convertFileSrc`, nuovo `contracts.test.ts` |
| `AUD-067` | Bassa | Documentazione | `FIX-PS-07`, `FIX-DOC-02` | W1a, W4 | Sync `Bump-Version.ps1` (`PS-07`), riallineamento `CONTRIBUTING.md` e `docs/*.md` (`DOC-02`) |
| `AUD-068` | Info | PS & Configs | `FIX-PS-18` | W3c | Rimozione stub `ShouldProcess` vuoti e differenziazione `whkdrc.template` con `{{variant}}` |
| `AUD-069` | Info | Tauri Config | `FIX-UI-06` | W2a | Conservazione `capabilities/default.json` e `nsis/hooks.nsh`; restrizione CSP `img-src` in `tauri.conf.json` |

---

### 6.3 Specifiche Dettagliate dei Task (`FIX-*`)

#### Wave W0 — Sblocco Compilazione, Lockfile & Isolamento Dry-Run Critico

##### `FIX-RS-01` — Ripristino compilazione `runner`, sicurezza UTF-8 ed estrazione asset
- **Finding coperti:** `AUD-001`, `AUD-003`, `AUD-008`
- **File di proprietà esclusiva (W0):** `runner/src/main.rs`, `runner/src/cli.rs`, `runner/src/config.rs`, `runner/src/render.rs`, `runner/src/assets.rs`, `runner/tests/test_dryrun.rs`, `runner/tests/test_assets.rs`, `runner/tests/test_render.rs`
- **Dipendenze:** Nessuna.
- **Intervento tecnico:**
  1. `AUD-001`: In `runner/src/main.rs:99,187`, calcolare `let state_root = effective_state_root(sandbox.as_deref())?;` e passarlo ad `assets::extract_embedded_defaults` al posto dell'inesistente `paths.state_root`. Alle righe `102-106,189-193`, chiamare `RuntimeConfig::load(opts.theme.as_deref(), opts.profile.as_deref(), sandbox.as_deref())?`. Alle righe `198,203`, aggiornare i match su `SyncStatus::DryRunWrite` e `SyncStatus::Unchanged`. In `runner/src/cli.rs:188`, passare `raw` (`String`) a `RunnerError::PathTraversal(raw)`. In `runner/src/config.rs:320`, correggere il macro path in `include_str!(concat!(env!("CARGO_MANIFEST_DIR"), "/../performance.json"))`. In `runner/tests/test_dryrun.rs:55-58`, aggiornare l'asserzione da `"generated_at"` a `"timestamp"`.
  2. `AUD-003`: In `runner/src/render.rs`, riscrivere `replace_tokens` tramite `str::find("{{")` e slice UTF-8 verbatim (`&remaining[..start]`) eliminando `bytes[i] as char`; in `validate_no_leftover_tokens`, usare `rendered[start..].chars().take(64).collect::<String>()`; in `parse_hex_color`, richiedere `hex.len() == 6 && hex.is_ascii()`. Aggiungere test per token Unicode/Nerd Font, hex non-ASCII da 6 byte e snippet multi-byte.
  3. `AUD-008`: In `runner/src/assets.rs:61-82`, eliminare la doppia concatenazione di percorso in `extract_dir` (usando direttamente il prefisso radice `"configs"` / `"themes"` con `file.path()`, oppure `file.path().file_name()` sul `subpath` accumulato). Aggiungere in `runner/tests/test_assets.rs` l'asserzione `!tmp.path().join("configs/komorebi/komorebi").exists()`.
- **Criteri di accettazione / Verifica:** `cargo check --manifest-path runner/Cargo.toml --all-targets && cargo test --manifest-path runner/Cargo.toml`.

##### `FIX-RS-02` — Ripristino compilazione test di integrazione `system_commands.rs`
- **Finding coperti:** `AUD-002`
- **File di proprietà esclusiva (W0):** `ui/src-tauri/tests/system_commands.rs`
- **Dipendenze:** Nessuna.
- **Intervento tecnico:** Aggiornare la chiamata in `ui/src-tauri/tests/system_commands.rs:147` da `apply_sync_theme(state, true).await` a `apply_sync_theme(state, true, None).await` e aggiungere il test `test_apply_sync_theme_dry_run_no_admin` per `Some(true)`.
- **Criteri di accettazione / Verifica:** `cargo check --manifest-path ui/src-tauri/Cargo.toml --all-targets && cargo test --manifest-path ui/src-tauri/Cargo.toml --test system_commands`.

##### `FIX-RS-03` — Generazione `Cargo.lock` root del workspace
- **Finding coperti:** `AUD-023` (generazione iniziale)
- **File di proprietà esclusiva (W0b):** `Cargo.lock` (nuovo)
- **Dipendenze:** `FIX-RS-01`, `FIX-RS-02`.
- **Intervento tecnico:** Eseguire `cargo generate-lockfile` alla radice del workspace (coprendo `runner` e `ui/src-tauri`) e tracciare `Cargo.lock` in Git.
- **Criteri di accettazione / Verifica:** `cargo check --workspace --all-targets --locked && cargo test --workspace --locked`.

##### `FIX-UI-01` — Configurazione ESLint, rimozione `package-lock.json` e allineamento Tauri/Vite (`pnpm` + porta `1420`)
- **Finding coperti:** `AUD-015` (UI + `tauri.conf.json`), `AUD-016` (rimozione `package-lock.json` + `tauri.conf.json`)
- **File di proprietà esclusiva (W0):** `ui/package.json`, `ui/eslint.config.js` (nuovo), `ui/pnpm-lock.yaml`, `ui/package-lock.json` (eliminazione), `ui/src-tauri/tauri.conf.json` (righe 8–10: blocco `build`)
- **Dipendenze:** Nessuna.
- **Intervento tecnico:**
  1. Rimuovere `ui/package-lock.json` dal disco e dall'indice Git.
  2. Installare `eslint`, `@eslint/js`, `typescript-eslint`, `eslint-plugin-react-hooks`, `eslint-plugin-react-refresh` e `globals` in `ui/package.json` tramite `pnpm add -D`, e creare la configurazione flat `ui/eslint.config.js` per `src/**/*.{ts,tsx}` (ignorando `dist`, `src-tauri`, `coverage`).
  3. Aggiornare `ui/src-tauri/tauri.conf.json:8-10`: impostare `"devUrl": "http://localhost:1420"` (allineato a `ui/vite.config.ts:15`), `"beforeDevCommand": "pnpm run dev"` e `"beforeBuildCommand": "pnpm run build"`.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test && npx vite build` (tutti exit `0`); `Test-Path ui/package-lock.json` pari a `$false`.

##### `FIX-CI-01` — Hardening `.gitignore` per lockfile JS e artefatti locali
- **Finding coperti:** `AUD-016` (`.gitignore`), `AUD-023` (verifica non-esclusione `Cargo.lock`), `AUD-051` (`.gitignore`)
- **File di proprietà esclusiva (W0b):** `.gitignore`
- **Dipendenze:** Coordinato dopo `FIX-UI-01` e `FIX-RS-03`.
- **Intervento tecnico:** Aggiungere a `.gitignore` (righe 20–24) le regole `package-lock.json`, `themes/.current_perf`, `*.sha256` e `SHA256SUMS.txt`, verificando che `Cargo.lock` rimanga tracciabile (`git check-ignore Cargo.lock` non deve matchare).
- **Criteri di accettazione / Verifica:** `git check-ignore ui/package-lock.json themes/.current_perf SHA256SUMS.txt` positivo; `git check-ignore Cargo.lock` negativo.

##### `FIX-PS-01` — Guardia `-DryRun` e verifica SHA-256 fail-closed in `bootstrap.ps1`
- **Finding coperti:** `AUD-009`, `AUD-010` (parte `bootstrap.ps1`)
- **File di proprietà esclusiva (W0):** `bootstrap.ps1`, `tests/powershell/Bootstrap.Tests.ps1` (e sola verifica di compatibilità su `scripts/Test-FullDryRun.ps1:977-1007`)
- **Dipendenze:** Nessuna.
- **Intervento tecnico:**
  1. Dichiarare `[switch]$DryRun` e `[switch]$AllowUnverifiedDownload` nel blocco `param(...)` di `bootstrap.ps1`, rilevando anche `-DryRun`/`-WhatIf` presenti in `$ForwardArgs`.
  2. Proteggere tutto il blocco di acquisizione (`110-242`): se `$DryRun` è `$true`, saltare `git pull`, `Remove-Item -Recurse`, `git clone`, `Invoke-WebRequest`, espansione ZIP e `Copy-Item`, registrando `[DRYRUN] Would ...`.
  3. Nel ramo ZIP (`148-168`), validare `-ExpectedSha256` con regex `^[a-fA-F0-9]{64}$`; se `$checksumToVerify` è vuoto dopo la ricerca `.sha256`, lanciare errore terminante salvo esplicito `-AllowUnverifiedDownload`.
  4. Inoltrare `-DryRun` (e `-NoAdmin` in rootless) a `install.ps1` (`263-269`), oppure uscire `0` con log `[DRYRUN]` se `$InstallDir` non esiste ancora.
  5. Aggiornare `Bootstrap.Tests.ps1` per verificare l'assenza di `git pull`/`git clone`/`Remove-Item` in `-DryRun` e il fallimento fail-closed senza `-ExpectedSha256`.
- **Criteri di accettazione / Verifica:** `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/verify-host-safety.ps1` (exit `0`); `Invoke-Pester -Path tests/powershell/Bootstrap.Tests.ps1 -Output Detailed` (sotto Pester 5.5+ dopo `FIX-PS-06`).

##### `FIX-PS-02` — Confine di directory e allowlist `manifest.json` in `uninstall.ps1`
- **Finding coperti:** `AUD-011`
- **File di proprietà esclusiva (W0):** `uninstall.ps1`, `tests/powershell/Uninstall.Tests.ps1`
- **Dipendenze:** Nessuna.
- **Intervento tecnico:**
  1. Introdurre `Test-PathWithinRoot([string]$Path, [string]$Root)` in `uninstall.ps1` basato su `[System.IO.Path]::GetFullPath(...)` normalizzato con `[System.IO.Path]::DirectorySeparatorChar` finale (più controllo di uguaglianza esatta) per bloccare directory sorelle (`C:\Users\alice_evil`).
  2. Sostituire il check `$canonicalSelected.StartsWith(...)` (`219-220`) con `Test-PathWithinRoot`.
  3. Nel ciclo `manifest.json` (`255-298`), verificare che `$backupFile` risieda dentro `$selectedBackupDir` e che `$origPath` canonicalizzato appartenga a una allowlist esplicita (`$userProfile\.config\komorebi`, `$userProfile\.config\yasb`, `$userProfile\.config\whkdrc`, `$appData\FlowLauncher`, `$workspaceRoot\themes`), ignorando con `Write-Warning` eventuali voci fuori perimetro.
  4. Sostituire i path hardcoded `C:\Users\gyove` in `Uninstall.Tests.ps1:46,85` con `$env:USERPROFILE` e aggiungere test negativi per `-BackupDir` sorella e `Original` fuori allowlist.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/Uninstall.Tests.ps1 -Output Detailed`.

##### `FIX-PS-03` — Boundary separator nei controlli di prefisso di `DryRunContext.psm1`
- **Finding coperti:** `AUD-012`
- **File di proprietà esclusiva (W0):** `scripts/lib/DryRunContext.psm1`, `tests/powershell/DryRunContext.Tests.ps1`, `tests/unit/Test-DryRunContext.Tests.ps1`
- **Dipendenze:** Nessuna.
- **Intervento tecnico:**
  1. Aggiungere in `DryRunContext.psm1` l'helper `Test-NormalizedPrefixMatch([string]$FullPath, [string]$PrefixRoot)` con controllo di uguaglianza esatta o `StartsWith` su prefisso terminato da `DirectorySeparatorChar` (case-insensitive).
  2. Applicarlo ai tre controlli alle righe `221` (pass-through `shadowRoot`), `241` (`$pathPrefixMap`) e `264` (`EnforceZeroMutation`).
  3. Aggiungere casi di regressione su path sorelle (`${WorkspaceRoot}-sibling`, `${ShadowRoot}-evil`) in `DryRunContext.Tests.ps1`.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/DryRunContext.Tests.ps1 -Output Detailed`; `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Test-SecurityAndRootless.ps1`.

---

#### Wave W1 — Sicurezza Critica, Validazione Input, Sandbox, Test Integrity & Packaging

*(Partizionata in **W1a** parallela e **W1b** (`FIX-RS-06`, `FIX-PS-04`) dipendente da W1a, senza sovrapposizioni di file.)*

##### `FIX-RS-04` — Sanitizzazione `..` / `\\?\` in `SandboxContext` e `TempShadowGuard` CSPRNG *(W1a)*
- **Finding coperti:** `AUD-004`, `AUD-032` (helper sandbox)
- **File di proprietà esclusiva (W1a):** `ui/src-tauri/src/utils/sandbox.rs`
- **Dipendenze:** W0 (`FIX-RS-02`, `FIX-RS-03`).
- **Intervento tecnico:**
  1. `AUD-004`: In `SandboxContext::remap_path`, rimuovere `\\?\` e `\\?\UNC\` da `original_path`, `sandbox_root`, `live_working_dir` e `USERPROFILE` prima dei confronti; verificare e rifiutare/normalizzare `Component::ParentDir` **prima** del pass-through `starts_with(sandbox_root)` e applicare confronti di prefisso case-insensitive con confine di directory.
  2. `AUD-032`: Sostituire i nomi basati su timestamp in `create_temp_shadow_root` con `Uuid::new_v4()` + `fs::create_dir` (creazione atomica non riusabile) ed esporre `TempShadowGuard` con `Drop` cleanup, `.keep()` e `create_temp_shadow_guard()`. Aggiungere unit test per `..\\..`, prefissi sorelli, prefissi UNC verbatim e cleanup RAII.
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path ui/src-tauri/Cargo.toml --lib utils::sandbox`.

##### `FIX-RS-05` — Restrizione `allowed_roots`, canonicalizzazione antenati e validazione nomi/servizi *(W1a)*
- **Finding coperti:** `AUD-005` (`validator.rs`), `AUD-006` (`validator.rs`)
- **File di proprietà esclusiva (W1a):** `ui/src-tauri/src/utils/validator.rs`, `ui/src-tauri/src/utils/mod.rs`
- **Dipendenze:** W0.
- **Intervento tecnico:**
  1. `AUD-005`: Restringere `get_default_allowed_roots` alle sole directory applicative (`repo_root`, `%USERPROFILE%\.config` / sottocartelle gestite, `%APPDATA%\komoyasb`, `%APPDATA%\FlowLauncher`, `%APPDATA%\FluentFlyout`, `%LOCALAPPDATA%\komoyasb`, `UI_SANDBOX_DIR` non vuota). In `validate_safe_path`, imporre fail-closed se `fs::canonicalize` fallisce e, per path non ancora esistenti, risalire al primo antenato esistente, canonicalizzarlo e riappendere i segmenti mancanti.
  2. `AUD-006`: In `validate_safe_name`, rifiutare nomi che iniziano con `'-'` o `'.'` (bloccando flag injection come `"-Force"` o `"."`). Aggiungere `ALLOWED_SERVICES = &["komorebi", "whkd", "yasb", "watchdog", "all"]` e `validate_service_name` riesportata in `utils/mod.rs`.
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path ui/src-tauri/Cargo.toml --lib utils::validator`.

##### `FIX-RS-07` — Quoting HKCU Run, idempotenza startup e blocco path UNC/assoluti in `runner` *(W1a)*
- **Finding coperti:** `AUD-007`, `AUD-025`
- **File di proprietà esclusiva (W1a):** `runner/src/privilege.rs`, `runner/src/cli.rs`, `runner/src/config.rs`, `runner/src/render.rs`, `runner/tests/test_lifecycle.rs`
- **Dipendenze:** `FIX-RS-01`.
- **Intervento tecnico:**
  1. `AUD-007`: In `runner/src/privilege.rs`, racchiudere `path_str` tra virgolette (`format!("\"{path_str}\"")`) in `register_hkcu_startup` e trattare `ERROR_FILE_NOT_FOUND` (`0x80070002`) su `RegDeleteValueW` come `Ok(())`.
  2. `AUD-025`: In `runner/src/config.rs` (`guard_traversal`), rifiutare `ParentDir`, `Prefix::UNC`, `Prefix::VerbatimUNC`, `Prefix::DeviceNS` e `\0`; in `load_theme_json`, sostituire `.unwrap_or("")` con errore UTF-8. In `runner/src/cli.rs` (`sanitize_ledger_path`), respingere `ParentDir`, `RootDir`, `Prefix(_)` e `\0` (aggiornando `runner/tests/test_lifecycle.rs:58` da `C:\temp\ledger.json` a `output/ledger.json`). In `runner/src/render.rs` (`expand_wallpaper_tokens`), validare `wallpaper.path` con `guard_traversal`.
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path runner/Cargo.toml`.

##### `FIX-UI-02` — Allineamento `validation.ts` e guardie pre-IPC in `ipc.ts` *(W1a)*
- **Finding coperti:** `AUD-029` (lato UI `validation.ts` / `ipc.ts`)
- **File di proprietà esclusiva (W1a):** `ui/src/lib/validation.ts`, `ui/src/lib/validation.test.ts`, `ui/src/lib/ipc.ts`, `ui/src/lib/ipc.test.ts`
- **Dipendenze:** `FIX-UI-01`.
- **Intervento tecnico:**
  1. Allineare `validateThemeName` in `ui/src/lib/validation.ts` alla regola canonica condivisa con Rust (`FIX-RS-09`): **max 64 caratteri**, charset `[a-zA-Z0-9_ .-]`, consentendo `.` interno (es. `dark_theme.v1`) ma vietando `.` o `-` iniziali, `.` finale, `..`, `/`, `\` e `\0`.
  2. Aggiornare `validatePath` (`validation.ts:84`) per bloccare `\x7f` (`[\x00-\x1f\x7f]`).
  3. Aggiungere `validateHotkeyBinding` / `assertValidHotkeyBindings` (blocco `\r`, `\n`, `\0` su tutti i campi) e le allowlist `assertValidServiceName`, `assertValidWindhawkModId`, `assertValidProfileTier`, `assertValidEarTrumpetTheme`.
  4. Applicare tali guardie in `ui/src/lib/ipc.ts` prima di `invoke` in `saveHotkeys`, `validateHotkeys`, `setEarTrumpetConfig`, `setWindhawkModState`, `serviceAction` e `setPerformanceProfile`, espandendo `validation.test.ts` e `ipc.test.ts`.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test -- src/lib/validation.test.ts src/lib/ipc.test.ts`.

##### `FIX-UI-03` — Allineamento contratti IPC e `<select>` UI *(W1a)*
- **Finding coperti:** `AUD-017` (lato UI)
- **File di proprietà esclusiva (W1a):** `ui/src/types/ipc.ts`, `ui/src/components/views/tiling/KomorebiGeometryEditor.tsx`, `ui/src/components/views/tiling/KomorebiGeometryEditor.test.tsx`, `ui/src/components/views/statusbar/FluentFlyoutEditor.tsx`, `ui/src/components/views/statusbar/FluentFlyoutEditor.test.tsx`, `ui/src/components/views/mods/FlowLauncherConfig.tsx`, `ui/src/components/views/mods/FlowLauncherConfig.test.tsx`
- **Dipendenze:** `FIX-UI-01`.
- **Intervento tecnico:**
  1. In `ui/src/types/ipc.ts`: allineare `KomorebiConfig.border_style` a `'rounded' | 'square'` (normalizzato lowercase in lettura), `YasbBlurEffect.round_corners_type` a `'normal' | 'small' | 'none'`, `FluentFlyoutAppearance.Backdrop` a `'MicaAlt' | 'Mica' | 'Acrylic' | 'None'` e `FlowSettings.SearchWindowEffect` a `'Mica' | 'Acrylic' | 'Blur' | 'None'`.
  2. Aggiornare `BORDER_STYLE_OPTIONS` in `KomorebiGeometryEditor.tsx` (`'rounded'` / `'square'` coerenti con `configs/komorebi/komorebi.json:16`), l'opzione `'None'` in `FluentFlyoutEditor.tsx:219-226` e aggiungere `'Blur'` in `FlowLauncherConfig.tsx:30-34`, aggiornando i rispettivi test.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test`.

##### `FIX-CI-02` — Allineamento packaging `build-release.ps1` (`pnpm`, `target/` root, `-Strict`) *(W1a)*
- **Finding coperti:** `AUD-016` (`build-release.ps1`), `AUD-021` (`build-release.ps1`)
- **File di proprietà esclusiva (W1a):** `build-release.ps1` (righe 83, 101–125, 147, 199–214)
- **Dipendenze:** `FIX-CI-01`, `FIX-UI-01`, `FIX-RS-03`.
- **Intervento tecnico:**
  1. Sostituire `& npm run build` (`83`) e `& npx tauri build --bundles nsis` (`147`) con `pnpm run build` e `pnpm exec tauri build --bundles nsis` (verificando `Get-Command pnpm`).
  2. Eseguire `& cargo test --workspace --locked --quiet` (`101-125`) dalla root del repository per coprire entrambi i crate.
  3. Risolvere il percorso bundle NSIS primariamente in `<repo_root>\target\release\bundle\nsis` (`199-214`, con fallback opzionale al vecchio path) e far fallire con `throw` in modalità `-Strict` se mancano il `.exe` NSIS o `komoyasb-run.exe`.
- **Criteri di accettazione / Verifica:** Parse AST su `build-release.ps1` exit `0`; su runner/host con Cargo, `build-release.ps1 -Strict` genera `dist/komoyasb-run.exe`, `dist/*-setup.exe`, `*.sha256` e `SHA256SUMS.txt`.

##### `FIX-PS-05` — Estensione API mutanti e guardie branch-aware in `verify-host-safety.ps1` *(W1a)*
- **Finding coperti:** `AUD-041`
- **File di proprietà esclusiva (W1a):** `tests/verify-host-safety.ps1`
- **Dipendenze:** `FIX-PS-01`.
- **Intervento tecnico:**
  1. Mantenere esplicitamente fuori perimetro i soli test/harness/widget read-only/build (`tests\`, `scripts\Test-*.ps1`, `scripts\Invoke-AllTests.ps1`, `scripts\Start-InstallSandbox.ps1`, `scripts\sandbox\`, `build-release.ps1`, `configs\yasb\widgets\`), scansionando tutti gli script operativi e librerie.
  2. Estendere la lista alle API mancanti: `Remove-Item`, `Copy-Item`, `New-Item`, `Set-Content`, `Directory::CreateDirectory`/`Delete`, `[System.Diagnostics.Process]::Start`, `Win32PowerThrottlingNative::*`, e CLI mutanti (`git` pull/clone/add/commit/tag, `winget` install/uninstall, `komorebic` start/stop/reload-configuration).
  3. Rendere `Test-IsGuardedByDryRun` consapevole del ramo AST (`$clause.Item2` su `-not $DryRun` oppure `ElseClause`/dopo early-return su `$DryRun` positivo, o path risolti tramite `Resolve-TargetPath`).
- **Criteri di accettazione / Verifica:** `powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/verify-host-safety.ps1` exit `0` sul repo e exit `1` su fixture non protetta `if ($isDry) { Remove-Item ... }`.

##### `FIX-PS-06` — Standardizzazione Pester v5, fix asserzioni e test reale in `Test-SecurityAndRootless.ps1` *(W1a)*
- **Finding coperti:** `AUD-036`
- **File di proprietà esclusiva (W1a):** `tests/unit/Test-DryRunContext.Tests.ps1`, `tests/powershell/Bootstrap.Tests.ps1`, `tests/powershell/BuildRelease.Tests.ps1`, `tests/powershell/TemplateEngine.Tests.ps1`, `scripts/Test-SecurityAndRootless.ps1`
- **Dipendenze:** `FIX-PS-01`, `FIX-PS-03`.
- **Intervento tecnico:**
  1. Convertire tutte le asserzioni Pester v3 (`Should Be`, `Should Not Throw`, ecc.) in sintassi Pester v5 (`Should -Be`, `Should -Not -Throw`, `BeforeAll`) in `Test-DryRunContext.Tests.ps1` e `Bootstrap.Tests.ps1`.
  2. Allineare `BuildRelease.Tests.ps1:13` all'implementazione `StreamWriter` di `build-release.ps1` (sincronizzato poi con `FIX-PS-17`) e `TemplateEngine.Tests.ps1:168-177` al comportamento reale di sostituzione token sconosciuti (`"Hello !"`).
  3. Sostituire il `Test 2.3` tautologico in `Test-SecurityAndRootless.ps1:273-294` con un'invocazione reale di `Resolve-TargetPath -Mode "Write"` su un contesto `EnforceZeroMutation = $true` temporaneamente alterato fuori `$ctx.ShadowRoot`, verificando il lancio di `[System.Security.SecurityException]`.
- **Criteri di accettazione / Verifica:** `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Test-SecurityAndRootless.ps1` (18/18 PASS); `Invoke-Pester -Path tests/powershell,tests/unit -Output Detailed` (Pester 5.5+).

##### `FIX-PS-07` — Aggiunta `runner/Cargo.toml` in `Bump-Version.ps1` e isolamento `BumpVersion.Tests.ps1` *(W1a)*
- **Finding coperti:** `AUD-035`, `AUD-067` (allineamento `Bump-Version.ps1`)
- **File di proprietà esclusiva (W1a):** `scripts/Bump-Version.ps1`, `tests/powershell/BumpVersion.Tests.ps1`
- **Dipendenze:** W0.
- **Intervento tecnico:**
  1. Aggiungere il parametro opzionale `[string]$RepoRoot = ""` in `Bump-Version.ps1` (evitando risoluzioni fallaci quando `$PSScriptRoot` è vuoto in `[scriptblock]::Create`).
  2. Aggiungere `runner/Cargo.toml` tramite helper condiviso `Update-CargoPackageVersion` e delimitare la sostituzione JSON in `ui/package.json` e `tauri.conf.json` alla sola proprietà top-level `"version"`.
  3. In `BumpVersion.Tests.ps1`, creare `runner/Cargo.toml` nella directory temporanea `$testDir` e invocare lo script con `-RepoRoot $testDir` (sotto `Push-Location`/`Pop-Location`).
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/BumpVersion.Tests.ps1 -Output Detailed`; `git status --short` invariato dopo l'esecuzione.

##### `FIX-PS-08` — Hardening XML, validazione `-Theme` e gestione timeout in `Start-InstallSandbox.ps1` *(W1a)*
- **Finding coperti:** `AUD-034`
- **File di proprietà esclusiva (W1a):** `scripts/Start-InstallSandbox.ps1`
- **Dipendenze:** W0.
- **Intervento tecnico:** Applicare `[ValidatePattern('^[a-zA-Z0-9_.-]+$')]` su `$Theme`, quotare `-Theme "$Theme"` in `$guestArgs`, applicare `[System.Security.SecurityElement]::Escape(...)` anche a `$repoRoot` e `$exchangeDir` prima dell'inserimento in `template.wsb`, e sostituire `Write-Error` ai timeout (`206,240`) con `Write-Warning` + `$exitCode = 1` per preservare la generazione del report.
- **Criteri di accettazione / Verifica:** AST check e test negativo con `-Theme "dark;calc.exe"` (deve fallire la validazione parametri).

##### `FIX-RS-06` — Enforcement validazione IPC, confine `restore_backup` e RAII `TempShadowGuard` *(W1b)*
- **Finding coperti:** `AUD-005` (`restore_backup`), `AUD-006` (IPC/sandbox/dryrun), `AUD-032` (adozione RAII)
- **File di proprietà esclusiva (W1b):** `ui/src-tauri/src/commands/system.rs`, `ui/src-tauri/src/commands/performance.rs`, `ui/src-tauri/tests/system_commands.rs`, `ui/src-tauri/tests/perf_commands.rs`
- **Dipendenze:** `FIX-RS-04`, `FIX-RS-05`.
- **Intervento tecnico:**
  1. `restore_backup` (`system.rs`): confinare strettamente `backup_source_path` dentro `target_snapshot_dir` tramite `validate_safe_path(&backup_source_path, &[target_snapshot_dir.clone()])?`; bloccare `Component::Prefix` UNC / `ParentDir` in `orig_path_str` e validare la destinazione contro gli `allowed_roots` ristretti.
  2. `run_install_provisioning` e `execute_full_dryrun` (`system.rs`): validare `theme` via `validate_safe_name`; sostituire `create_temp_shadow_root().ok()` con `SandboxContext::create_temp_shadow_guard()?` (propagando gli errori e garantendo cleanup via `Drop` su tutti i ritorni anticipati); rigettare path non UTF-8.
  3. `service_action` (`system.rs`), `apply_sync_theme` (`system.rs`) e `set_performance_profile` (`performance.rs`): chiamare `validate_service_name` / `validate_safe_name`, passare sempre `state.sandbox.is_sandboxed` a `run_powershell_script` e garantire sempre un `-SandboxRoot` valido tramite `TempShadowGuard` in modalità dry-run. Aggiungere test di sicurezza dedicati in `system_commands.rs`.
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path ui/src-tauri/Cargo.toml --test system_commands --test perf_commands`.

##### `FIX-PS-04` — Rimozione falsi `PASS` e conteggi dinamici in `Invoke-AllTests.ps1` *(W1b)*
- **Finding coperti:** `AUD-022` (`Invoke-AllTests.ps1`), `AUD-053` (conteggio regole `18/18`)
- **File di proprietà esclusiva (W1b):** `scripts/Invoke-AllTests.ps1`
- **Dipendenze:** `FIX-PS-06` (e per esecuzione Rust completa, W0 `FIX-RS-01`/`02`).
- **Intervento tecnico:**
  1. Eliminare tutti i valori `PASS` fabbricati: restituire `ERROR (Missing Pester v5+)` / `SKIPPED (No Cargo)` con `MetThreshold = $false` quando i tool mancano; eseguire i test Cargo sull'intero workspace (`cargo test --workspace --all-features`) includendo `runner/`; verificare `$feRan -and ($feExitCode -eq 0)` in Vitest senza leggere `coverage-summary.json` stantii.
  2. Parsare dinamicamente i conteggi reali di `Test-SecurityAndRootless.ps1` (mostrando `18/18` invece di `"9/9"` hardcoded) e gli stage di `Test-FullDryRun.ps1`, fallendo il gate complessivo se un dominio attivo è `ERROR` o `SKIPPED` non richiesto.
- **Criteri di accettazione / Verifica:** `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Invoke-AllTests.ps1 -SkipRust` riporta conteggi reali Frontend/E2E e stato onesto su PS.

---

#### Wave W2 — Bug Funzionali UI/Windhawk/Servizi/CI & Unificazione Percorsi Runtime

*(Partizionata in **W2a** parallela, **W2b** parallela e **W2c** (`FIX-RS-12`), con ownership esclusiva dei file in ciascuna sub-wave.)*

##### `FIX-UI-04` — Fix desync `editingIndex`, race `validateHotkeys` e focus capture hotkey *(W2a)*
- **Finding coperti:** `AUD-018`, `AUD-019`, `AUD-042`
- **File di proprietà esclusiva (W2a):** `ui/src/components/views/tiling/ShortcutRecorder.tsx`, `ShortcutRecorder.test.tsx`, `FloatRulesTable.tsx`, `FloatRulesTable.test.tsx`, `ui/src/components/views/mods/FlowLauncherConfig.tsx`, `FlowLauncherConfig.test.tsx`
- **Dipendenze:** `FIX-UI-03`.
- **Intervento tecnico:**
  1. `ShortcutRecorder.tsx`: passare da `editingIndex` posizionale a `editingId: string | null` (`AUD-018`); aggiungere `isCancelled` cleanup nell'`useEffect` asincrono e fare merge dei risultati `backendConflicts` con i `SYSTEM_RESERVED` lato client (`AUD-019`); proteggere `handleKeyCapture(e, isNew)` verificando `isCapturingKeyNew` / `recordingId !== null` (`AUD-042`).
  2. `FloatRulesTable.tsx`: in `handleDeleteRule(idx)`, resettare su `editingIndex === idx` e decrementare `editingIndex` di `1` quando `idx < editingIndex` (`AUD-018`).
  3. `FlowLauncherConfig.tsx`: spostare programmaticamente il focus su `hotkeyInputRef.current?.focus()` all'attivazione di `isRecordingHotkey` (`AUD-042`). Aggiornare le 3 suite di test.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test -- src/components/views/tiling/ src/components/views/mods/FlowLauncherConfig.test.tsx`.

##### `FIX-UI-05` — Fix editor JSON, salvataggio CSS vuoto e barra YASB dinamica in `StatusBar` *(W2a)*
- **Finding coperti:** `AUD-020`
- **File di proprietà esclusiva (W2a):** `ui/src/components/views/statusbar/WidgetConfigForm.tsx`, `WidgetConfigForm.test.tsx`, `StatusBarView.tsx`, `StatusBarView.test.tsx`, `YasbWidgetOrganizer.tsx`, `YasbWidgetOrganizer.test.tsx`
- **Dipendenze:** W1.
- **Intervento tecnico:**
  1. `WidgetConfigForm.tsx`: mantenere stato locale `rawOptionsDraft` + `jsonParseError` inline senza resettare il testo durante la digitazione di JSON intermedio.
  2. `StatusBarView.tsx`: inizializzare `yasbCss` a `null` e salvare sempre quando `yasbCss !== null` (includendo stringhe vuote `""`).
  3. `YasbWidgetOrganizer.tsx`: ricavare i nomi barra da `Object.keys(config?.bars ?? {})` (fallback `barNames[0] ?? 'main-bar'`) aggiungendo un selettore barra se presenti più barre. Aggiornare i test relativi.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test -- src/components/views/statusbar/`.

##### `FIX-UI-06` — `convertFileSrc` / `assetProtocol` scoped e sincronizzazione stato clone/first-run *(W2a)*
- **Finding coperti:** `AUD-043`, `AUD-044`, `AUD-069` (CSP/`assetProtocol` conservando `capabilities/default.json` e `nsis/hooks.nsh`)
- **File di proprietà esclusiva (W2a):** `ui/src/components/views/theme/WallpaperPicker.tsx`, `WallpaperPicker.test.tsx`, `ui/src-tauri/tauri.conf.json` (righe 31–33: `app.security`), `ui/src/App.tsx`, `App.test.tsx`, `ui/src/components/views/theme/PresetManager.tsx`, `PresetManager.test.tsx`, `ui/src/components/shell/FirstRunBanner.tsx`, `FirstRunBanner.test.tsx`
- **Dipendenze:** `FIX-UI-01` (W0 su `tauri.conf.json:8-10`).
- **Intervento tecnico:**
  1. `AUD-043` / `AUD-069`: In `WallpaperPicker.tsx`, sostituire la costruzione manuale URL con `convertFileSrc(wallpaper.path)` e tracciare `failedImagePath` in state React (con `key={wallpaper.path}`). In `ui/src-tauri/tauri.conf.json:31-33`, abilitare `app.security.assetProtocol` con scope ristretto `["$PICTURE/**", "$DOWNLOAD/**", "$APPDATA/komoyasb/**", "$LOCALAPPDATA/komoyasb/**", "$RESOURCE/**"]` (evitando l'esposizione ampia di `$HOME/**`) e restringere la CSP `img-src` a `'self' asset: http://asset.localhost https://asset.localhost data:`. Mantenere invariati `capabilities/default.json` e `nsis/hooks.nsh`.
  2. `AUD-044`: In `App.tsx`, chiamare `setTheme(targetThemeToSave)` dopo il salvataggio in `handleSaveTheme`, passare `onDeployed={refreshThemes}` a `<FirstRunBanner />` e uniformare i fallback di nome tema a `'Tokyo Night Dark'` / `'Tokyo Night Light'` (coerenti con `themes/dark.json:2` e `FirstRunBanner.tsx:122`). Aggiornare i test correlati.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test`.

##### `FIX-PS-09` — Riparazione mod C++ Windhawk (`taskbar-autohide`, `notification-styling`, `dwm-mica-effects`) *(W2a)*
- **Finding coperti:** `AUD-013`
- **File di proprietà esclusiva (W2a):** `configs/shell/windhawk/taskbar-autohide.wh.cpp`, `configs/shell/windhawk/notification-styling.wh.cpp`, `configs/shell/windhawk/dwm-mica-effects.wh.cpp`
- **Dipendenze:** W1.
- **Intervento tecnico:**
  1. `taskbar-autohide.wh.cpp`: correggere le chiavi in `LoadSettings()` da `hideCompletely`/`suppressUnhideOnHover` a `hide_completely`/`suppress_unhide_on_hover`, rimuovere `g_hPrimaryTaskbar` inutilizzata e agganciare `SetWinEventHook` / hook su `Shell_TrayWnd` per `suppressUnhideOnHover` con cleanup in `Wh_ModUninit()`.
  2. `notification-styling.wh.cpp`: agganciare `EVENT_OBJECT_SHOW`/`CREATE` per invocare `StyleNotificationWindow(hwnd)` e applicare `g_settings.opacity` via `WS_EX_LAYERED`, ripulendo l'hook in `Wh_ModUninit()`.
  3. `dwm-mica-effects.wh.cpp`: registrare hook su nuove finestre top-level e ripristinare gli attributi DWM (`DWMWA_SYSTEMBACKDROP_TYPE = 0`, `DWMWCP_DEFAULT = 0`) in `Wh_ModUninit()`.
- **Criteri di accettazione / Verifica:** Ispezione statica allineamento chiavi/hook e `scripts/apply-windhawk-mods.ps1 -Action Compile` (su ambiente con Windhawk CLI).

##### `FIX-PS-11` — Allineamento deploy template, wiring FluentFlyout/widget YASB e letture backup DryRun *(W2a)*
- **Finding coperti:** `AUD-038`
- **File di proprietà esclusiva (W2a):** `scripts/sync-theme.ps1`, `install.ps1`, `uninstall.ps1`, `configs/yasb/config.yaml.template`, `tests/powershell/SyncTheme.Tests.ps1`, `tests/powershell/Install.Tests.ps1`
- **Dipendenze:** `FIX-PS-02` (`uninstall.ps1`).
- **Intervento tecnico:**
  1. In `scripts/sync-theme.ps1:306`, passare `$map.TargetRuntime` (e non `$effectiveRuntime`) a `Invoke-TemplateRendering -OutputPath` così `FileDiffs` registra i path live reali; alle righe `271-276`, risolvere dinamicamente l'eventuale pacchetto MSIX `*FluentFlyout*` per `TargetRuntime`.
  2. Distribuire `Get-GpuMetrics.ps1` e `Get-KomorebiStatus.ps1` in `install.ps1` (rimuovendoli in `uninstall.ps1`) e referenziare/collegare `{{perf.yasb.gpu_interval_ms}}` e i widget custom in `configs/yasb/config.yaml.template`.
  3. In `install.ps1:227`, usare `Resolve-TargetPath -Path $targetFile -Mode "Read"` quando `Test-IsDryRun` è attivo prima di verificare l'esistenza del file per i backup.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/SyncTheme.Tests.ps1,tests/powershell/Install.Tests.ps1 -Output Detailed`; `scripts/Test-FullDryRun.ps1`.

##### `FIX-PS-12` — Fix widget YASB (`Get-GpuMetrics.ps1` UTC TTL, `Get-KomorebiStatus.ps1` indice negativo e `return`) *(W2a)*
- **Finding coperti:** `AUD-037`, `AUD-062`
- **File di proprietà esclusiva (W2a):** `configs/yasb/widgets/Get-GpuMetrics.ps1`, `configs/yasb/widgets/Get-KomorebiStatus.ps1`, `tests/powershell/Widgets.Tests.ps1`
- **Dipendenze:** W1.
- **Intervento tecnico:** Sostituire `[DateTime]::UtcNow`/`[DateTime]::Parse` con `[DateTimeOffset]::UtcNow` e `[DateTimeOffset]::Parse(..., RoundtripKind)` in `Get-GpuMetrics.ps1`; aggiungere il controllo `-ge 0` sugli indici `focused` e sostituire `exit 0` con `return` in `Get-KomorebiStatus.ps1`; aggiungere i test di regressione in `Widgets.Tests.ps1`.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/Widgets.Tests.ps1 -Output Detailed`.

##### `FIX-RS-08` — Fix `services.rs` CSV/`CREATE_NO_WINDOW`/`flow`, `render.rs` JSON/`}}`/lock, `--ui` NSIS e filtro `assets.rs` *(W2a)*
- **Finding coperti:** `AUD-027`, `AUD-030`, `AUD-055` (runner), `AUD-024` (`--ui` fallback), `AUD-051` (filtro `assets.rs`)
- **File di proprietà esclusiva (W2a):** `runner/src/services.rs`, `runner/src/render.rs`, `runner/src/main.rs`, `runner/src/config.rs`, `runner/src/assets.rs`, `runner/tests/test_render.rs`, `runner/tests/test_lifecycle.rs`
- **Dipendenze:** `FIX-RS-07`.
- **Intervento tecnico:**
  1. `AUD-027` (`services.rs`): parsare `tasklist /FO CSV` con parser quote-aware (`parse_csv_line`), aggiungere `.creation_flags(0x0800_0000)` (`CREATE_NO_WINDOW`) su tutti i `Command`, condividere la mappa nomi servizi tra `start` e `stop` (`"flow"|"flow-launcher"` -> `"Flow.Launcher"`), e rendere case-insensitive `is_process_running` / `process_pid_by_name`.
  2. `AUD-030` (`render.rs`): usare `serde_json::to_string(s)` in `escape_json_value`, rilevare `}}` orfani in `validate_no_leftover_tokens` e gestire sia `ERROR_SHARING_VIOLATION` (32) sia `ERROR_LOCK_VIOLATION` (33) da `res.err()` in `move_file_atomic`.
  3. `AUD-055` / `AUD-024` / `AUD-051`: filtrare `UI_SANDBOX_DIR` non vuote (`!s.trim().is_empty()`), eseguire `sync_all_templates` anche in `--start --dry-run`, aggiungere il fallback `%LOCALAPPDATA%\Programs\Komoyasb Control Center\komoyasb-control-center.exe` per `--ui` in `main.rs:251-262` e filtrare marker/backup in `assets.rs:extract_dir`.
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path runner/Cargo.toml`.

##### `FIX-RS-09` — Sottoprocessi async con `CREATE_NO_WINDOW` in `process.rs` e `.shell`/regole canoniche in `validator.rs` *(W2a)*
- **Finding coperti:** `AUD-026` (`process.rs`), `AUD-029` (`validator.rs`)
- **File di proprietà esclusiva (W2a):** `ui/src-tauri/src/utils/process.rs`, `ui/src-tauri/src/utils/validator.rs`, `ui/src-tauri/src/utils/mod.rs`
- **Dipendenze:** `FIX-RS-05`.
- **Intervento tecnico:**
  1. `AUD-026` (`process.rs`): impostare `.creation_flags(0x0800_0000)` su Windows, eseguire `.join()` sui thread `stdout`/`stderr` anche nei rami timeout/errore ed esporre `run_powershell_script_async` basata su `tokio::task::spawn_blocking`.
  2. `AUD-029` (`validator.rs`): consentire direttive `.shell ...` in `validate_whkdrc_syntax` e allineare `validate_safe_name` alla regola condivisa con `FIX-UI-02` (**max 64 caratteri**, charset `[a-zA-Z0-9_ .-]`, consentito `.` interno come `dark_theme.v1`, vietato `.` finale oltre a `.`/`-` iniziali, `..`, `/`, `\`, `\0`).
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path ui/src-tauri/Cargo.toml --lib utils`.

##### `FIX-CI-03` — Hardening `.github/workflows/ci.yml` (SHA pinning, Pester >=90% coverage, ESLint, cache `target/` root) *(W2a)*
- **Finding coperti:** `AUD-015` (`ci.yml`), `AUD-022` (`ci.yml`), `AUD-023` (`ci.yml`), `AUD-049` (`ci.yml`), `AUD-050` (`ci.yml`)
- **File di proprietà esclusiva (W2a):** `.github/workflows/ci.yml`
- **Dipendenze:** `FIX-CI-01`, `FIX-CI-02`, `FIX-UI-01`, `FIX-PS-06`, `FIX-RS-03`.
- **Intervento tecnico:**
  1. Pinnare ogni `uses:` al commit SHA a 40 caratteri (`# vX.Y.Z`) e sostituire `Install-Module Pester ... -SkipPublisherCheck` con `-RequiredVersion 5.6.1` senza `-SkipPublisherCheck` (`AUD-049`).
  2. Abilitare `CodeCoverage` (`CoveragePercentTarget = 90`, fail se `< 90`) in Pester (`AUD-022`), aggiungere `pnpm run lint` in `frontend-quality` (`AUD-015`), mettere in cache `<root>/target/` con chiave su `hashFiles('Cargo.lock')` + `--locked` (`AUD-050`, `AUD-023`) ed esporre il trigger `workflow_call:` per il gating di `release.yml`.
- **Criteri di accettazione / Verifica:** Validazione sintattica YAML di `ci.yml`; zero `uses:` su tag mobili o `-SkipPublisherCheck`.

##### `FIX-PS-10` — `apply-windhawk-mods.ps1`: aggiornamento DWM su hash match, quoting CLI e `Unload` sicuro *(W2b)*
- **Finding coperti:** `AUD-014`
- **File di proprietà esclusiva (W2b):** `scripts/apply-windhawk-mods.ps1`, `tests/powershell/ApplyWindhawkMods.Tests.ps1`
- **Dipendenze:** `FIX-PS-09`.
- **Intervento tecnico:** Separare la copia sorgente dal caricamento/configurazione così da applicare sempre il blocco `dwm-mica-effects` `mod settings set` al cambio profilo; sostituire `Start-Process -ArgumentList` (`267`) con `& $CliPath @Arguments` controllando i valori di ritorno `[bool]`; in `Set-NativeTaskbarAutoHide` / `Unload`, riavviare `explorer.exe` solo se `StuckRects3` è stato modificato e disattivare il fallback nativo solo se effettivamente attivo.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/ApplyWindhawkMods.Tests.ps1 -Output Detailed`.

##### `FIX-PS-13` — `Invoke-LocalSandbox.ps1`: timing reali, fallimento su config assenti e rimozione fallback ledger *(W2b)*
- **Finding coperti:** `AUD-040`
- **File di proprietà esclusiva (W2b):** `scripts/sandbox/Invoke-LocalSandbox.ps1`
- **Dipendenze:** `FIX-PS-11`.
- **Intervento tecnico:** Sostituire `phaseTimings` hardcoded con misurazioni `[System.Diagnostics.Stopwatch]`; impostare `$configsValid = $false` se mancano file runtime attesi in `$jailUser` (eliminando il fallback verso `workspace\configs`); rimuovere gli array `packagesInstalled`/`configsCreated` fabbricati segnalando errore se il ledger è vuoto o mancante.
- **Criteri di accettazione / Verifica:** `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/Test-SandboxIsolation.ps1`.

##### `FIX-RS-10` — Preservazione `.shell` / blocco line-injection in `tiling.rs` e allineamento schemi `statusbar.rs` *(W2b)*
- **Finding coperti:** `AUD-029` (`tiling.rs`), `AUD-017` (Rust), `AUD-055` (`statusbar.rs`)
- **File di proprietà esclusiva (W2b):** `ui/src-tauri/src/commands/tiling.rs`, `ui/src-tauri/src/commands/statusbar.rs`, `ui/src-tauri/tests/tiling_commands.rs`, `ui/src-tauri/tests/statusbar_commands.rs`
- **Dipendenze:** `FIX-RS-09`.
- **Intervento tecnico:** Rifiutare `\r`, `\n`, `\0` nei campi di `HotkeyBinding` in `save_hotkeys` preservando le direttive `.shell ...` esistenti (`AUD-029`); normalizzare `border_style` case-insensitive e allineare commenti/valori `FluentFlyoutAppearance.theme` e `YasbBlurEffect.round_corners_type` (`AUD-017`); propagare errori I/O in `get_eartrumpet_config` uniformando il default a `"System"` (`AUD-055`).
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path ui/src-tauri/Cargo.toml --test tiling_commands --test statusbar_commands`.

##### `FIX-RS-11` — Comandi async, stato reale Windhawk, errori `performance`/`theme` e collisione slug *(W2b)*
- **Finding coperti:** `AUD-026` (callers), `AUD-028`, `AUD-055` (`theme.rs`/`system.rs`), `AUD-056`
- **File di proprietà esclusiva (W2b):** `ui/src-tauri/src/commands/mods.rs`, `ui/src-tauri/src/commands/performance.rs`, `ui/src-tauri/src/commands/theme.rs`, `ui/src-tauri/src/commands/system.rs`, `ui/src-tauri/tests/mods_commands.rs`, `ui/src-tauri/tests/perf_commands.rs`, `ui/src-tauri/tests/theme_commands.rs`, `ui/src-tauri/tests/system_commands.rs`
- **Dipendenze:** `FIX-RS-06`, `FIX-RS-09`.
- **Intervento tecnico:** Migrare `mods.rs`, `performance.rs` e `system.rs` (incluso `execute_full_dryrun` con `PROVISIONING_TIMEOUT`) a `run_powershell_script_async`; parsare lo stato reale dei mod in `get_windhawk_mods` invece di restituire `true` fittizio; rimuovere la scrittura su disco in `get_performance_config` e propagare gli errori in `set_performance_profile`, `get_themes` e `get_backups`; bloccare sovrascritture silenziose da collisione slug in `save_theme` (`AUD-056`).
- **Criteri di accettazione / Verifica:** `cargo test --manifest-path ui/src-tauri/Cargo.toml --test mods_commands --test perf_commands --test theme_commands --test system_commands`.

##### `FIX-CI-04` — Gating CI e SHA pinning in `release.yml` + aggiunta `/runner` in `dependabot.yml` *(W2b)*
- **Finding coperti:** `AUD-021` (`release.yml`), `AUD-049` (`release.yml`), `AUD-050` (`dependabot.yml`)
- **File di proprietà esclusiva (W2b):** `.github/workflows/release.yml`, `.github/dependabot.yml`
- **Dipendenze:** `FIX-CI-02`, `FIX-CI-03`.
- **Intervento tecnico:** Aggiungere il job `ci-gate` (`uses: ./.github/workflows/ci.yml`) con `needs: [ci-gate]` sul job `release`, restringere `permissions` a livello workflow (`contents: read`) e `contents: write` solo su `release`, pinnare tutte le `uses:` a SHA-40, fallire esplicitamente se mancano `.exe` in `dist/`, e aggiungere l'ecosistema `cargo` su `directory: "/runner"` in `.github/dependabot.yml`.
- **Criteri di accettazione / Verifica:** Validazione YAML su entrambi i file e controllo assenza tag mobili in `release.yml`.

##### `FIX-RS-12` — Unificazione percorsi scrivibili `AppState::data_root` e `check_deployment_status` *(W2c)*
- **Finding coperti:** `AUD-031`
- **File di proprietà esclusiva (W2c):** `ui/src-tauri/src/state.rs`, `ui/src-tauri/src/commands/{tiling,statusbar,mods,theme,performance,system}.rs`, `ui/src-tauri/tests/common/mod.rs`
- **Dipendenze:** `FIX-RS-08`, `FIX-RS-10`, `FIX-RS-11`.
- **Intervento tecnico:** Introdurre `data_root: PathBuf` e `resolve_data_path()` in `AppState` (`UI_SANDBOX_DIR` -> sandbox; checkout dev con `.git` -> `repo_root`; bundle installato -> `%APPDATA%\komoyasb` inizializzato da `resource_dir`, allineato a `runner::config::effective_state_root`), migrare tutti i path scrivibili in `commands/*.rs`, e aggiornare `check_deployment_status` controllando sia `.config` sia `data_root/configs` più la verifica reale in `PATH` di `missing_tools`.
- **Criteri di accettazione / Verifica:** `cargo test --workspace --locked`.

---

#### Wave W3 — Refactoring, Hardening, Accessibilità & Qualità dei Test

*(I tre binari Rust, PowerShell e UI non condividono file e possono procedere in parallelo fra domini, rispettando ciascuno la propria sequenza interna `W3a -> W3b -> W3c`.)*

##### `FIX-RS-13` — Estrazione crate condiviso `komoyasb-core` *(Rust W3a)*
- **Finding coperti:** `AUD-058`
- **File di proprietà esclusiva (W3a):** `Cargo.toml`, `crates/komoyasb-core/{Cargo.toml,src/lib.rs,src/atomic_write.rs,src/privilege.rs,src/path_guard.rs,src/ledger.rs}`, `runner/Cargo.toml`, `runner/src/{render,privilege,config,services}.rs`, `ui/src-tauri/Cargo.toml`, `ui/src-tauri/src/utils/{atomic_write,validator}.rs`, `ui/src-tauri/src/commands/system.rs`
- **Dipendenze:** W2 (`FIX-RS-08`..`12`).
- **Intervento tecnico:** Creare il membro workspace `komoyasb-core` centralizzando `atomic_write_bytes`/`str` (`MoveFileExW` con retry 32/33 + rename POSIX), `is_elevated()` tramite crate `windows` (eliminando il blocco `extern "system"` grezzo da `system.rs:49-105`), helper `strip_unc_prefix`/`guard_traversal` e tipi/trait ledger condivisi tra `runner` e `ui/src-tauri`.
- **Criteri di accettazione / Verifica:** `cargo test --workspace`.

##### `FIX-RS-14` — Pulizia dipendenze, feature e dead code Rust + refresh `Cargo.lock` *(Rust W3b)*
- **Finding coperti:** `AUD-057`, `AUD-023` (refresh)
- **File di proprietà esclusiva (W3b):** `ui/src-tauri/Cargo.toml`, `runner/Cargo.toml`, `runner/src/{render,cli,config}.rs`, `ui/src-tauri/src/utils/process.rs`, `Cargo.lock`
- **Dipendenze:** `FIX-RS-13`.
- **Intervento tecnico:** Rimuovere `tauri-plugin-shell`, `notify`, `Win32_System_Registry` e ridurre `tokio` a `["rt-multi-thread","macros","time","sync"]` in `ui/src-tauri/Cargo.toml`; spostare `serde_yaml` in `[dev-dependencies]` e rimuovere `Win32_UI_WindowsAndMessaging` in `runner/Cargo.toml`; eliminare dead code in `render.rs`, `cli.rs` (aggiornando i relativi test), `config.rs` e `process.rs:179`; aggiornare `Cargo.lock`.
- **Criteri di accettazione / Verifica:** `cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace --locked`.

##### `FIX-RS-15` — Rimozione `std::env::set_var` e `unsafe mem::transmute` nei test Rust *(Rust W3c)*
- **Finding coperti:** `AUD-033`
- **File di proprietà esclusiva (W3c):** `ui/src-tauri/src/state.rs`, `ui/src-tauri/src/utils/sandbox.rs`, `ui/src-tauri/src/commands/{theme,tiling,statusbar,mods,performance,system}.rs`, `ui/src-tauri/tests/{common/mod,theme_commands,tiling_commands,statusbar_commands,mods_commands,perf_commands,system_commands}.rs`
- **Dipendenze:** `FIX-RS-14`.
- **Intervento tecnico:** Sostituire le mutazioni d'ambiente in `state.rs` e `sandbox.rs` con costruttori iniettati (`new_with_env` / `new_with_overrides`); estrarre funzioni `pub async fn *_impl(state: &AppState, ...)` per tutti i comandi Tauri in `commands/*.rs` aggiornando i test di integrazione a invocarle direttamente e rimuovendo `unsafe { std::mem::transmute(state) }` da `tests/common/mod.rs:423-425`.
- **Criteri di accettazione / Verifica:** `cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace --locked`.

##### `FIX-PS-14` — Soppressione stdout `[bool]`/`.Dispose()` ed escaping JSON + `SHA256` in `TemplateEngine.psm1` *(PS W3a)*
- **Finding coperti:** `AUD-039`, `AUD-061`
- **File di proprietà esclusiva (W3a):** `scripts/lib/TemplateEngine.psm1`, `install.ps1`, `uninstall.ps1`, `scripts/sync-theme.ps1`, `scripts/sync-wallpaper.ps1`, `scripts/Set-PerformanceProfile.ps1`, `scripts/watchdog.ps1`, `tests/powershell/TemplateEngine.Tests.ps1`
- **Dipendenze:** `FIX-PS-02`, `FIX-PS-11`.
- **Intervento tecnico:** Avvolgere in `[void](...)` tutte le chiamate scartate a `Invoke-SystemAction` nei 7 file, chiamare `.Dispose()` sui `[Process]` di `watchdog.ps1`, espandere l'escaping `.json` in `TemplateEngine.psm1` (`\r`, `\n`, `\t`, `\b`, `\f`, `< 0x20`) e liberare ogni `SHA256::Create()` in `try/finally`.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/TemplateEngine.Tests.ps1,tests/powershell/Watchdog.Tests.ps1 -Output Detailed`; zero righe `True` spurie in `sync-theme.ps1 -DryRun`.

##### `FIX-PS-15` — Immutabilità `ConvertTo-JsonSafe` e parsing Winget ID in `Environment.psm1` *(PS W3a)*
- **Finding coperti:** `AUD-060`
- **File di proprietà esclusiva (W3a):** `scripts/lib/Environment.psm1`, `tests/powershell/Environment.Tests.ps1`
- **Dipendenze:** W2.
- **Intervento tecnico:** Evitare la mutazione in-place di `$InputObject` costruendo una copia `[ordered]@{}`/`[pscustomobject]` in `ConvertTo-JsonSafe`; limitare `Get-InstalledWingetPackages` alla colonna ID escludendo i token di sola versione (`^\d+(\.\d+)+$`).
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/Environment.Tests.ps1 -Output Detailed`.

##### `FIX-PS-16` — Sicurezza profilo `custom` parziale in `Set-OsPerformance.ps1` e propagation/exit-code in `Set-PerformanceProfile.ps1` *(PS W3b)*
- **Finding coperti:** `AUD-059`, `AUD-063`
- **File di proprietà esclusiva (W3b):** `scripts/Set-OsPerformance.ps1`, `scripts/Set-PerformanceProfile.ps1`, `tests/powershell/SetOsPerformance.Tests.ps1`, `tests/powershell/SetPerformanceProfile.Tests.ps1`
- **Dipendenze:** `FIX-PS-14`.
- **Intervento tecnico:** Proteggere tutti gli accessi alle proprietà di `$osConfig` con `.PSObject.Properties[...]` e fallback a `balanced` in `Set-OsPerformance.ps1:301-306`; in `Set-PerformanceProfile.ps1`, passare `-DryRun:$isDry` (`149`) e verificare `$LASTEXITCODE -eq 0` dopo `komorebic reload-configuration` (`167-168`).
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/SetOsPerformance.Tests.ps1,tests/powershell/SetPerformanceProfile.Tests.ps1 -Output Detailed`.

##### `FIX-PS-17` — Backoff `watchdog.ps1` e hardening `build-release.ps1` (`-Portable`, `ParseFile`, `StreamWriter`) *(PS W3b)*
- **Finding coperti:** `AUD-064`
- **File di proprietà esclusiva (W3b):** `scripts/watchdog.ps1` (`5, 384-405`), `build-release.ps1` (`17-18, 38, 69, 207-249`), `tests/powershell/BuildRelease.Tests.ps1`
- **Dipendenze:** `FIX-PS-14` (`watchdog.ps1`), `FIX-CI-02` (`build-release.ps1`), `FIX-PS-06` (`BuildRelease.Tests.ps1`).
- **Intervento tecnico:** Implementare backoff esponenziale limitato (es. cap 30s) nel loop `Monitor` di `watchdog.ps1`; rimuovere il parametro morto `[switch]$Portable`, sostituire `ParseInput` con `Parser::ParseFile` (`69`) e proteggere ogni `StreamWriter` in `try/finally` in `build-release.ps1`, mantenendo allineata la regex di `BuildRelease.Tests.ps1`.
- **Criteri di accettazione / Verifica:** `Invoke-Pester -Path tests/powershell/BuildRelease.Tests.ps1,tests/powershell/Watchdog.Tests.ps1 -Output Detailed`.

##### `FIX-PS-18` — Rimozione stub `ShouldProcess` vuoti e differenziazione `whkdrc.template` *(PS W3c)*
- **Finding coperti:** `AUD-068`
- **File di proprietà esclusiva (W3c):** `scripts/sync-theme.ps1` (`43-45`), `scripts/Set-PerformanceProfile.ps1` (`38-40`), `scripts/Set-OsPerformance.ps1` (`37`), `configs/komorebi/whkdrc.template`, `configs/komorebi/whkdrc`
- **Dipendenze:** `FIX-PS-14`, `FIX-PS-16`.
- **Intervento tecnico:** Rimuovere i blocchi no-op `if ($PSCmdlet.ShouldProcess(...)) {}` conservando `SupportsShouldProcess = $true`; aggiungere `# Theme Variant: {{variant}}` in `whkdrc.template` (mantenendo il file richiesto da `runner/tests/test_assets.rs` e `test_render.rs`) e ri-renderizzare `configs/komorebi/whkdrc` (`# Theme Variant: dark`).
- **Criteri di accettazione / Verifica:** SHA-256 distinto tra `whkdrc.template` e `whkdrc`; `Invoke-Pester -Path tests/powershell/SyncTheme.Tests.ps1`; `scripts/Test-FullDryRun.ps1`.

##### `FIX-UI-07` — Primitivi UI: helper errori, tipi generici, Context `Tabs`, `aria-live` e cleanup timer `Toast` *(UI W3a)*
- **Finding coperti:** `AUD-045` (`toast.tsx`), `AUD-047` (`utils.ts`, `select.tsx`, `tabs.tsx`), `AUD-048` (`dialog.tsx`, `tabs.tsx`, `toast.tsx`)
- **File di proprietà esclusiva (W3a):** `ui/src/lib/utils.ts`, `utils.test.ts`, `ui/src/components/ui/select.tsx`, `select.test.tsx`, `tabs.tsx`, `tabs.test.tsx`, `dialog.tsx`, `dialog.test.tsx`, `toast.tsx`, `toast.test.tsx`
- **Dipendenze:** W2.
- **Intervento tecnico:** Aggiungere `extractErrorMessage(err: unknown, fallback)` in `utils.ts`; rendere generica `SelectProps<T extends string>`; sostituire `@ts-expect-error` e `cloneElement` in `tabs.tsx` con `TabsContext` + ruoli WAI-ARIA e frecce tastiera; aggiungere `role="dialog"`, `aria-modal`, `Escape` e gestione focus in `dialog.tsx`; gestire `Map` di timer con cleanup on-unmount e `aria-live="polite"` / `aria-label` in `toast.tsx`.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test -- src/lib/utils.test.ts src/components/ui/`.

##### `FIX-UI-08a` — Hardening viste Shell/Tiling/Performance, eliminazione barrel morti e accessibilità *(UI W3b)*
- **Finding coperti:** `AUD-045`, `AUD-046` (barrel `src/features/*`), `AUD-047`, `AUD-048`, `AUD-065`
- **File di proprietà esclusiva (W3b):** `ui/src/App.tsx`, `ui/src/components/shell/FirstRunBanner.tsx`, `ui/src/components/views/tiling/{TilingView,WorkspaceListEditor,ShortcutRecorder}.tsx`, `ui/src/components/views/performance/{PerformanceView,PresetCards}.tsx`, eliminazione `ui/src/features/{bar-osd,shell-services,tiling}/index.ts` (+ relativi `.test.ts`)
- **Dipendenze:** `FIX-UI-07`.
- **Intervento tecnico:** Guardie unmount/timer su `App.tsx`, `TilingView.tsx`, `PerformanceView.tsx`; eliminazione barrel morti `src/features/*`; uso di `extractErrorMessage` e rimozione import inutilizzati; WAI-ARIA + `Escape` in `FirstRunBanner.tsx` e `<button type="button">` al posto dei `<div onClick>` in `WorkspaceListEditor.tsx` e `PresetCards.tsx`; banner warning sui fallback IPC, `.slice(2, 6)` in `ShortcutRecorder.tsx:130` e passaggio prop `isRootless` da `App.tsx` a `FirstRunBanner.tsx` eliminando la doppia chiamata `getPrivilegeStatus()`.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test`.

##### `FIX-UI-08b` — Hardening viste `StatusBar`, token semantici `--color-*` e accessibilità *(UI W3b)*
- **Finding coperti:** `AUD-045`, `AUD-047`, `AUD-048`, `AUD-065`
- **File di proprietà esclusiva (W3b):** `ui/src/components/views/statusbar/{StatusBarView,YasbWidgetOrganizer,YasbCssEditor,WidgetConfigForm,FluentFlyoutEditor,EarTrumpetSettings}.tsx`
- **Dipendenze:** `FIX-UI-07`.
- **Intervento tecnico:** Guardie unmount/timer in `StatusBarView.tsx` e `YasbCssEditor.tsx`; rimozione import inutilizzati; conversione `<div onClick>` in `<button type="button">` (senza bottoni annidati) in `YasbWidgetOrganizer.tsx` e `YasbCssEditor.tsx`; migrazione classi hardcoded `zinc-*`/`blue-*`/`indigo-*`/`pink-*`/`teal-*` ai token semantici `--color-*` e gestione `.catch()` su `navigator.clipboard.writeText`.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test -- src/components/views/statusbar/`.

##### `FIX-UI-08c` — Hardening viste Mods/Services e cablaggio `DryRunLedgerModal` *(UI W3b)*
- **Finding coperti:** `AUD-045`, `AUD-046` (`DryRunLedgerModal`), `AUD-047`, `AUD-065`
- **File di proprietà esclusiva (W3b):** `ui/src/components/views/mods/{WindhawkModsManager,FlowLauncherConfig,ModSourceViewer}.tsx`, `ui/src/components/views/services/{ServicesView,SyncApplyPanel}.tsx`, `ui/src/components/views/system/DryRunLedgerModal.tsx`
- **Dipendenze:** `FIX-UI-07`.
- **Intervento tecnico:** Guardie unmount/timer in `WindhawkModsManager.tsx`, `FlowLauncherConfig.tsx` e `SyncApplyPanel.tsx`; cablaggio `systemApi.executeFullDryRun()` + `<DryRunLedgerModal />` in `SyncApplyPanel.tsx`/`ServicesView.tsx`; rimozione import inutilizzati; banner fallback su errore caricamento IPC e `.catch()` su clipboard.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test -- src/components/views/mods/ src/components/views/services/ src/components/views/system/`.

##### `FIX-UI-09` — Attivazione `noUnusedLocals`/`noUnusedParameters`, tipizzazione fixture e test di contratto *(UI W3c)*
- **Finding coperti:** `AUD-047` (`tsconfig.json`), `AUD-066`
- **File di proprietà esclusiva (W3c):** `ui/tsconfig.json`, `ui/src/test/setup.ts`, `ui/src/App.test.tsx`, `ui/src/components/views/performance/PerformanceView.test.tsx`, `ui/src/components/views/statusbar/StatusBarView.test.tsx`, `ui/src/components/views/mods/WindhawkModsManager.test.tsx`, `ui/src/components/shell/FirstRunBanner.test.tsx`, `ui/src/components/views/services/{ServiceCard,SyncApplyPanel}.test.tsx`, `ui/src/components/views/system/DryRunLedgerModal.test.tsx`, `ui/src/components/views/theme/PresetManager.test.tsx`, `ui/src/components/views/tiling/KomorebiGeometryEditor.test.tsx`, `ui/src/lib/contracts.test.ts` (nuovo)
- **Dipendenze:** `FIX-UI-08a`, `FIX-UI-08b`, `FIX-UI-08c`.
- **Intervento tecnico:** Abilitare `"noUnusedLocals": true` e `"noUnusedParameters": true` in `ui/tsconfig.json:19-20`; mockare `convertFileSrc` in `ui/src/test/setup.ts`; sostituire tutti i cast `as any` nei 10 file di test con factory tipizzate su `src/types/ipc.ts`; aggiungere `ui/src/lib/contracts.test.ts` per verificare da disco la coerenza di `configs/komorebi/komorebi.json`, `configs/polish/fluentflyout_config.json`, `configs/shell/flow_settings.json`, `themes/dark.json` e `themes/light.json` contro `src/types/ipc.ts` e le costanti UI.
- **Criteri di accettazione / Verifica:** In `ui/`: `pnpm run lint && npx tsc --noEmit && pnpm run test && npx vite build`.

---

#### Wave W4 — Documentazione & Igiene Finale

##### `FIX-HYG-01` — Untracking `themes/.current_perf`, pulizia artefatti e bundling esplicito dei temi
- **Finding coperti:** `AUD-051` (parte finale)
- **File di proprietà esclusiva (W4):** `runner/src/assets.rs`, `runner/tests/test_assets.rs`, `ui/src-tauri/tauri.conf.json` (riga 47: `bundle.resources`), indice Git (`themes/.current_perf`), directory locale (`coverage.xml`, `coverage/`)
- **Dipendenze:** `FIX-CI-01`, `FIX-RS-08`, `FIX-UI-06`, `FIX-RS-15`.
- **Intervento tecnico:**
  1. Eseguire `git rm --cached themes/.current_perf` e rimuovere gli artefatti locali non tracciati `coverage.xml` e `coverage/`.
  2. Restringere `ui/src-tauri/tauri.conf.json:47` da `"../../themes/**/*"` ai 4 file espliciti `["../../themes/dark.json", "../../themes/light.json", "../../themes/theme.schema.json", "../../themes/performance.schema.json"]`.
  3. In `runner/src/assets.rs` e `runner/tests/test_assets.rs` (aggiornati congiuntamente), sostituire `include_dir!("$CARGO_MANIFEST_DIR/../themes")` con un elenco statico esplicito dei 4 file JSON/schema preservando un wrapper compatibile per `get_embedded_file` e le asserzioni di `test_assets.rs:141-170`, aggiungendo un test che escluda `.current_theme` e `.current_perf`.
- **Criteri di accettazione / Verifica:** `git ls-files themes/` elenca solo i 4 file attesi; `cargo test --manifest-path runner/Cargo.toml --locked -- test_assets`; `git status --short` resta pulito dopo cambi profilo/tema locali.

##### `FIX-DOC-01` — Riallineamento `README.md`, `CHANGELOG.md` e `SECURITY.md`
- **Finding coperti:** `AUD-024`, `AUD-010` (`README.md`), `AUD-052`, `AUD-053` (`SECURITY.md`)
- **File di proprietà esclusiva (W4):** `README.md`, `CHANGELOG.md`, `SECURITY.md`
- **Dipendenze:** `FIX-PS-01`, `FIX-PS-04`, `FIX-RS-08`, `FIX-CI-02`..`04`.
- **Intervento tecnico:**
  1. `README.md`: sostituire `irm ... | iex` con download-ispezione-verifica (`-ExpectedSha256`); documentare il comportamento reale di `--ui` (binario adiacente o installazione NSIS); correggere il diagramma (`configs/shell/windhawk/`, `komoyasb-run.exe`, `performance.json`) e la tabella keybinding rispetto a `whkdrc` (`Alt + F` toggle-float, `Alt + Q`, `Alt + P`, `Alt + Ctrl + R`).
  2. `CHANGELOG.md`: rimuovere l'affermazione `"signed NSIS installers"` sostituendola con `SHA256SUMS.txt`, precisare i requisiti `-ExpectedSha256` di `bootstrap.ps1` e documentare `runner/` (`komoyasb-run.exe`) e Windows Sandbox.
  3. `SECURITY.md`: rimuovere `security@komoyasb.local` indirizzando esclusivamente a GitHub Private Vulnerability Reporting, mantenendo allineato il conteggio di `18` asserzioni con `Test-SecurityAndRootless.ps1` / `Invoke-AllTests.ps1`.
- **Criteri di accettazione / Verifica:** `rg "irm .*iex|windhawk-mods|security@komoyasb\.local|signed NSIS|Alt \+ T|Alt \+ Shift \+ Q" README.md CHANGELOG.md SECURITY.md` restituisce 0 match.

##### `FIX-DOC-02` — Riallineamento `CONTRIBUTING.md`, `docs/ARCHITECTURE.md` e documenti operativi `docs/`
- **Finding coperti:** `AUD-054`, `AUD-067` (`docs/` e `CONTRIBUTING.md`)
- **File di proprietà esclusiva (W4):** `CONTRIBUTING.md`, `docs/ARCHITECTURE.md`, `docs/AUDIT_ARCHITECTURE.md`, `docs/BOOTSTRAP_HOTFIX_ARCHITECTURE.md`, `docs/RELEASE_CHECKLIST.md`, `docs/RELEASE_CICD_ARCHITECTURE.md`, `docs/SINGLE_EXE_RUNNER_ARCHITECTURE.md`, `docs/TESTING_COVERAGE_ARCHITECTURE.md`, `docs/SANDBOX_ARCHITECTURE.md`
- **Dipendenze:** W0–W3 completate (`FIX-RS-13`, `FIX-PS-07`, `FIX-CI-03`, `FIX-CI-04`).
- **Intervento tecnico:** Riscrivere `docs/ARCHITECTURE.md` sul layout reale (`configs/`, `scripts/`, `themes/`, `runner/`, `crates/komoyasb-core/`, `ui/`, `tests/`, `docs/`); apporre banner `[ARCHIVED / HISTORICAL SWARM SPEC]` e rimuovere i path personali `C:\Users\gyove\...` in `ARCHITECTURE.md`, `AUDIT_ARCHITECTURE.md` e `BOOTSTRAP_HOTFIX_ARCHITECTURE.md`; aggiornare l'elenco completo dei 6 job CI in `CONTRIBUTING.md` e `RELEASE_CHECKLIST.md`; includere `runner/Cargo.toml`, `komoyasb-run.exe`, `*.sha256` e `SHA256SUMS.txt` nelle checklist di release; rimuovere il riferimento a `runner/build.rs` e aggiornare i path in `SINGLE_EXE_RUNNER_ARCHITECTURE.md`; correggere `36 commands` -> `37` in `TESTING_COVERAGE_ARCHITECTURE.md`; correggere `sandbox-installation-safety` -> `sandbox-isolation-gate` in `SANDBOX_ARCHITECTURE.md`.
- **Criteri di accettazione / Verifica:** `rg "C:\\\\Users\\\\gyove|windhawk-mods|windhawk_mods|36 commands|sandbox-installation-safety|runner/build\.rs" docs/ CONTRIBUTING.md` restituisce 0 occorrenze attive e tutti i link relativi Markdown puntano a file esistenti.

---

### 6.4 Regole di Esecuzione Parallela & Ownership dei File Condivisi

Per eseguire i fix via swarm multi-agente senza conflitti di merge o sovrascritture silenziose, nessun file può essere modificato da due task nella stessa Wave/sub-wave:

| File / Directory Condivisa | W0 | W1 | W2 | W3 | W4 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`ui/src-tauri/tauri.conf.json`** | `FIX-UI-01` (righe 8–10 `build.*`) | — | `FIX-UI-06` (righe 31–33 `app.security`) | — | `FIX-HYG-01` (riga 47 `bundle.resources`) |
| **`build-release.ps1`** | — | `FIX-CI-02` (`pnpm`, `target/`, `-Strict`) | — | `FIX-PS-17` (W3b: `-Portable`, `ParseFile`, `StreamWriter`) | — |
| **`.github/workflows/ci.yml`** | — | — | `FIX-CI-03` (W2a, esclusivo) | — | — |
| **`.github/workflows/release.yml`** | — | — | `FIX-CI-04` (W2b, dopo `FIX-CI-03`) | — | — |
| **`.gitignore` / `Cargo.lock` / `ui/package-lock.json`** | `FIX-UI-01` (del `package-lock.json`), `FIX-RS-03` (gen `Cargo.lock`), `FIX-CI-01` (`.gitignore`) | — | — | `FIX-RS-14` (W3b refresh `Cargo.lock`) | — |
| **`runner/src/assets.rs` + `runner/tests/test_assets.rs`** | `FIX-RS-01` (`extract_dir`) | — | `FIX-RS-08` (filtro runtime) | — | `FIX-HYG-01` (embed espliciti + test) |
| **`ui/src-tauri/src/utils/validator.rs`** | — | `FIX-RS-05` (W1a) | `FIX-RS-09` (W2a) | `FIX-RS-13` (W3a) | — |
| **`ui/src-tauri/src/commands/*.rs` & `state.rs`** | — | `FIX-RS-06` (W1b: `system`, `performance`) | `FIX-RS-10` (W2b: `tiling`, `statusbar`), `FIX-RS-11` (W2b: `mods`, `perf`, `theme`, `system`), `FIX-RS-12` (W2c: tutti + `state.rs`) | `FIX-RS-13` (W3a: `system.rs`), `FIX-RS-15` (W3c: tutti `*_impl`) | — |
| **`configs/*`** | — | — | `FIX-PS-09` (`windhawk/*.wh.cpp`), `FIX-PS-11` (`yasb/config.yaml.template`), `FIX-PS-12` (`yasb/widgets/*.ps1`) | `FIX-PS-18` (W3c: `whkdrc.template`, `whkdrc`) | — |
| **`themes/*`** | — | — | — | — | `FIX-HYG-01` (`git rm --cached themes/.current_perf`; i JSON `dark.json`/`light.json` restano immutati) |
| **`ui/src/lib/ipc.ts` & `ui/src/types/ipc.ts`** | — | `FIX-UI-02` (`lib/ipc.ts`), `FIX-UI-03` (`types/ipc.ts`) | — | — | — |

**Regole operative per l'orchestratore:**
1. Avviare i task di una Wave/sub-wave in parallelo **solo** quando tutte le dipendenze della Wave precedente hanno superato il relativo **Gate di Uscita** (Sezione 6.1).
2. In **W1**, attendere il completamento di `FIX-RS-04`+`FIX-RS-05` prima di lanciare `FIX-RS-06`, e di `FIX-PS-06` prima di lanciare `FIX-PS-04`.
3. In **W2**, rispettare la sequenza `W2a -> W2b -> W2c` (in particolare `FIX-RS-12` in `W2c` deve partire solo dopo `FIX-RS-08`, `FIX-RS-10` e `FIX-RS-11`).
4. In **W3**, eseguire in parallelo i tre stream indipendenti (**Rust**, **PowerShell**, **UI**), serializzando internamente ciascuno stream secondo `W3a -> W3b -> W3c`.
5. In **W4**, lanciare `FIX-DOC-01` e `FIX-DOC-02` solo dopo la chiusura di W3 affinché documentazione e checklist riflettano esattamente codice, path, crate e job CI finali.
