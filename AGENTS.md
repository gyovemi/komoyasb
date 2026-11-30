# AGENTS.md — Komoyasb Multi-Agent Orchestration

Questo repository (`komoyasb`) è un progetto desktop/CLI Windows multi-linguaggio per l'orchestrazione di Komorebi, YASB, Windhawk e Flow Launcher.

## 1. Stack tecnologico e confini dei moduli

- **Rust Workspace** (`Cargo.toml`, edition 2021, `resolver = "2"`):
  - **Runner CLI nativo** (`runner/`, crate `komoyasb-run`): Win32 API (`windows`), `include_dir`, `serde`/`serde_json`/`serde_yaml`.
  - **Backend Tauri v2** (`ui/src-tauri/`, crate `komoyasb-control-center`): `tauri` 2, `tokio`, `sysinfo`, `notify`, `windows`.
- **Frontend UI** (`ui/`): React 19, TypeScript 5.7, Vite 6, Tailwind CSS 3.4, `@tauri-apps/api` v2, gestito con **pnpm 9** (Node.js 20).
- **Automazione Windows** (`scripts/`, `tests/`, root `*.ps1`): PowerShell 5.1 / `pwsh` 7+, Pester v5.5+, Windows Sandbox (`.wsb`).
- **Asset condivisi** (`configs/`, `themes/`): template e JSON Schema (`theme.schema.json`, `performance.schema.json`).

### Confini consigliati per parallelizzazione
1. **Dominio Runner (`runner/`):** `runner/src/`, `runner/tests/`, `runner/Cargo.toml`.
2. **Dominio UI & Tauri (`ui/`):** `ui/src/`, `ui/src-tauri/`, `ui/package.json`, `ui/eslint.config.js` (mantenere frontend e comandi Rust Tauri nello stesso perimetro per preservare il contratto `ui/src/types/ipc.ts`).
3. **Dominio PowerShell & Sandbox (`scripts/`, `tests/`, root `*.ps1`):** `bootstrap.ps1`, `install.ps1`, `uninstall.ps1`, `scripts/`, `tests/`.

> **Coordinamento asset condivisi:** evitare modifiche concorrenti su `configs/`, `themes/` e `Cargo.lock` tra worktree diversi; assegnare eventuali modifiche a un solo task/worktree per volta.

## 2. Comandi locali di verifica (Lint, Typecheck, Test)

- **Runner Rust (`runner/`):**
  - `cargo fmt --manifest-path runner/Cargo.toml --all -- --check`
  - `cargo clippy --manifest-path runner/Cargo.toml --all-targets --all-features -- -D warnings`
  - `cargo test --manifest-path runner/Cargo.toml --all-features`
- **Backend Tauri (`ui/src-tauri/`):**
  - `cargo fmt --all -- --check` (da `ui/src-tauri`)
  - `cargo clippy --all-targets --all-features -- -D warnings` (da `ui/src-tauri`)
  - `cargo test --all-features` (da `ui/src-tauri`)
- **Frontend (`ui/`):**
  - `pnpm run lint` (ESLint)
  - `pnpm run build` (`tsc && vite build`)
  - `pnpm run test` / `pnpm run test:coverage` (Vitest + V8, soglia 90%)
- **PowerShell & Safety (root):**
  - `powershell -NoProfile -ExecutionPolicy Bypass -File .\tests\verify-host-safety.ps1`
  - `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-SecurityAndRootless.ps1`
  - `powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\Test-FullDryRun.ps1`
  - `.\scripts\Invoke-AllTests.ps1` (orchestratore unificato; supporta `-SkipPowerShell`, `-SkipRust`, `-SkipFrontend`, `-SkipE2E`)

## 3. Regola di isolamento obbligatorio (Git Worktree)

Ogni worker di implementazione (`coder`) **DEVE** operare esclusivamente nel proprio **Git worktree** su un branch dedicato (es. `git worktree add ../komoyasb-wt-<task> -b feat/<task>`), senza mai modificare direttamente il working tree principale.

## 4. Separazione rigida dei ruoli

I ruoli sono definiti in `.agents/agents/` e non devono essere mescolati:

| Ruolo | File | Responsabilità |
| :--- | :--- | :--- |
| **Orchestrator** | `.agents/agents/orchestrator.md` | Tech Lead: pianificazione, scomposizione `[PARALLEL]`/`[SEQUENTIAL]`, delega su worktree, gate di merge. |
| **Explorer** | `.agents/agents/explorer.md` | Discovery rigorosamente read-only: percorsi, numeri di riga e snippet essenziali. |
| **Coder** | `.agents/agents/coder.md` | Worker stateless: modifica solo i file target assegnati nel proprio worktree e committa. |
| **Verifier** | `.agents/agents/verifier.md` | Gatekeeper deterministico: esegue lint, typecheck e test e restituisce solo `STATUS: PASS` o `STATUS: FAIL`. |

## 5. Sicurezza e approvazione umana

I seguenti comandi sono **vietati in autonomia** e richiedono sempre **approvazione umana esplicita** prima dell'esecuzione:
- Eliminazioni ricorsive/distruttive (`rm -rf`, `Remove-Item -Recurse -Force` fuori da directory temporanee di test).
- Operazioni Git distruttive o riscrittura della storia (`git push --force`, `git reset --hard`, `git clean -fd`).
- Installazioni globali di pacchetti/tool di sistema (`npm/pnpm -g`, `winget`, `choco`, `Install-Module -Scope AllUsers`) o modifiche al registro/sistema host fuori da sandbox/dry-run.
