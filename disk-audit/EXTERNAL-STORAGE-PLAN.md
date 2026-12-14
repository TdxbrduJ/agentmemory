# External-storage framework: get the heavy stuff off the boot drive, automatically

Status: **proposal, nothing applied.** Run `mac-disk-audit.sh` first, read the ranked
summary, then pick which phases below to enable. Every step is reversible
(move back + remove the env var / symlink).

## 0. Vocabulary

| Name | What it is | Use it for |
|---|---|---|
| **Boot** | Internal Mac mini SSD (`/`, "Macintosh HD") | macOS, apps, your working repos, anything that must exist before external drives mount |
| **FAST** | The external NVMe (`/Volumes/<name>`) | Hot, latency-sensitive, regenerable data: package caches, Docker VM, model weights, DerivedData, agentmemory engine store |
| **BULK** | The 5 TB SSD (`/Volumes/<name>`) | Cold and large: Time Machine, archives, iOS backups, media libraries, snapshot exports, old project tarballs |

The audit's section 2 prints each volume's `Protocol` / `Solid State` / `Device Node`
so you can confirm which `/Volumes/...` is which. Rename them to something short
and stable (e.g. `Fast` and `Bulk`) in Finder before wiring anything to them;
every path below assumes `/Volumes/Fast` and `/Volumes/Bulk`.

### Two prerequisites on each external volume

1. **Format: APFS** (not ExFAT/HFS+). Symlinked caches and SQLite stores need
   POSIX permissions, hard links, and sparse files.
2. **"Ignore ownership on this volume" must be OFF** (Finder → Get Info on the
   volume → Sharing & Permissions). The audit prints `Owners: Enabled/Disabled`.
   With ownership ignored, Docker, npm, and the iii engine will all misbehave.

Optional but recommended for FAST: exclude it from Spotlight
(`sudo mdutil -i off /Volumes/Fast`) so the indexer isn't churning over
millions of cache files, and exclude it from Time Machine
(`tmutil addexclusion /Volumes/Fast`). Caches don't need backing up.

## 1. The three mechanisms (pick per item, in this order of preference)

1. **Env var / tool setting** — the tool natively writes elsewhere. Cleanest.
   Survives reinstalls, no symlink surprises.
2. **Settings toggle in the app** — Docker Desktop, Xcode, OrbStack all have a UI
   knob for their data location.
3. **Move + symlink** — `mv ~/X /Volumes/Fast/X && ln -s /Volumes/Fast/X ~/X`.
   Last resort for tools with no config. Works, but if the drive isn't mounted
   the tool sees a dangling link and may recreate `~/X` on the boot drive.
   Mitigate with the mount-guard LaunchAgent in section 4.

## 2. Relocation table (what moves where, and how)

### FAST (external NVMe) — hot caches and working data

| Item | Mechanism | Setting |
|---|---|---|
| npm cache (`~/.npm`) | env | `npm config set cache /Volumes/Fast/cache/npm` (or `NPM_CONFIG_CACHE`) |
| pnpm store | env | `pnpm config set store-dir /Volumes/Fast/cache/pnpm` |
| yarn cache | env | `yarn config set cache-folder /Volumes/Fast/cache/yarn` |
| bun install cache | env | `BUN_INSTALL_CACHE_DIR=/Volumes/Fast/cache/bun` |
| Node versions (nvm) | env | `NVM_DIR=/Volumes/Fast/toolchains/nvm` (reinstall nvm there) |
| pip / uv / poetry caches | env | `PIP_CACHE_DIR`, `UV_CACHE_DIR`, `POETRY_CACHE_DIR` → `/Volumes/Fast/cache/{pip,uv,poetry}` |
| conda packages | env | `CONDA_PKGS_DIRS=/Volumes/Fast/cache/conda-pkgs` |
| Cargo + rustup | env | `CARGO_HOME=/Volumes/Fast/toolchains/cargo`, `RUSTUP_HOME=/Volumes/Fast/toolchains/rustup` |
| Go module + build cache | env | `GOMODCACHE=/Volumes/Fast/cache/go-mod`, `GOCACHE=/Volumes/Fast/cache/go-build` |
| Gradle / Maven | env | `GRADLE_USER_HOME=/Volumes/Fast/cache/gradle`; Maven: `<localRepository>` in `~/.m2/settings.xml` |
| Homebrew downloads | env | `HOMEBREW_CACHE=/Volumes/Fast/cache/homebrew` (the installed prefix `/opt/homebrew` stays on Boot) |
| Playwright / Puppeteer browsers | env | `PLAYWRIGHT_BROWSERS_PATH=/Volumes/Fast/cache/ms-playwright`, `PUPPETEER_CACHE_DIR=/Volumes/Fast/cache/puppeteer` |
| HuggingFace models | env | `HF_HOME=/Volumes/Fast/models/huggingface` |
| Ollama models | env | `OLLAMA_MODELS=/Volumes/Fast/models/ollama` (set via `launchctl setenv` too, the Ollama menubar app is a GUI process) |
| LM Studio models | app setting | LM Studio → My Models → change models directory |
| Docker Desktop VM disk (`Docker.raw`) | app setting | Docker Desktop → Settings → Resources → Advanced → "Disk image location" → `/Volumes/Fast/docker`. Docker moves it for you. |
| OrbStack data | app setting | OrbStack → Settings → Storage → data location |
| Xcode DerivedData | app setting | Xcode → Settings → Locations → Derived Data → Custom → `/Volumes/Fast/xcode/DerivedData` (or `defaults write com.apple.dt.Xcode IDECustomDerivedDataLocation /Volumes/Fast/xcode/DerivedData`) |
| Xcode Archives | app setting | same pane, Archives → Custom |
| iOS Simulators (`~/Library/Developer/CoreSimulator/Devices`) | symlink | no setting exists; move + symlink, with Xcode/Simulator closed |
| Android SDK + AVDs | env | `ANDROID_SDK_ROOT=/Volumes/Fast/toolchains/android-sdk`, `ANDROID_AVD_HOME=/Volumes/Fast/toolchains/avd` |
| VS Code / Cursor extensions + caches | symlink | `~/.vscode/extensions`, `~/Library/Application Support/Code/Cache*` → move + symlink (editors closed) |
| Claude Code home (`~/.claude`: transcripts, debug logs, plugins) | env | `CLAUDE_CONFIG_DIR=/Volumes/Fast/agents/claude` moves the whole dir. **Caveat:** Claude Desktop/launchd-started sessions need it via `launchctl setenv` too. Alternative: symlink only `~/.claude/projects` and `~/.claude/debug`. |
| Codex / Gemini / Cursor agent dirs | symlink | `~/.codex`, `~/.gemini`, `~/.cursor` → move + symlink |

### agentmemory specifically (this repo)

agentmemory has three independent on-disk footprints. The audit's section 6 locates each.

| Footprint | Default location | How to relocate |
|---|---|---|
| **iii engine state** (`state_store.db`, `stream_store`) | `./data/` **relative to the directory you launched `agentmemory` from** (the CLI spawns the engine without changing cwd). Likely scattered across project folders. | Copy `iii-config.yaml` to `~/.agentmemory/iii-config.yaml` (the CLI prefers it over the bundled one) and set **absolute** paths: `file_path: /Volumes/Fast/agentmemory/data/state_store.db` and `/Volumes/Fast/agentmemory/data/stream_store`. Consolidate the scattered `data/` dirs first: pick the one the live engine has open (audit prints `lsof` output), export it with the REST `/agentmemory/export` endpoint, and import into the new store. |
| **Snapshots** (full periodic copies of the store, `SNAPSHOT_ENABLED=true`) | `~/.agentmemory/snapshots` | `SNAPSHOT_DIR=/Volumes/Bulk/agentmemory/snapshots` in `~/.agentmemory/.env`. These are cold backups: BULK, not FAST. Add a retention sweep (keep last N) to the weekly job in section 5. |
| **Images** (vision captures, 500 MB quota) | `~/.agentmemory/images` | Quota is already enforced (`AGENTMEMORY_IMAGE_STORE_MAX_BYTES`); path is hardcoded, so symlink `~/.agentmemory/images` → FAST if it matters. |
| **Standalone fallback store** | `~/.agentmemory/standalone.json` or `local.db` | `STANDALONE_PERSIST_PATH=/Volumes/Fast/agentmemory/standalone.json` in `.env` |
| **Docker mode** (if you ran via `docker compose`) | Docker named volume `iii-data` inside `Docker.raw` | Moving `Docker.raw` (table above) moves it. Compose already caps container logs at 30 MB (#278). |
| **Engine binary** | `~/.agentmemory/bin/iii` (~6 MB) | Leave on Boot. |

Known disk-eater to check for: iii-engine versions before the `sampling_ratio: 0.1`
fix could write a runaway `daemon.log.new` (137 GB on one user, issue #519). The audit
greps for `daemon.log*`, `iii*.log`, and `*.log.new`. If one shows up large, that's
your first delete candidate after confirming the engine is stopped.

### BULK (5 TB SSD) — cold and large

| Item | Mechanism | Setting |
|---|---|---|
| Time Machine destination | app setting | System Settings → General → Time Machine → add `/Volumes/Bulk`. Once a real destination exists, macOS thins local APFS snapshots on Boot far more aggressively. |
| iOS/iPadOS device backups (`~/Library/Application Support/MobileSync/Backup`) | symlink | Finder must be closed; move + symlink. Commonly 20–100 GB. |
| Photos library | app setting | Move the `.photoslibrary` to BULK, open it with Option held, set as System Photo Library |
| Final Cut / iMovie / Logic libraries | app setting | Each app supports choosing a library location |
| agentmemory snapshots + REST exports | env | `SNAPSHOT_DIR` as above; `agentmemory export` output to `/Volumes/Bulk/agentmemory/exports` |
| Archived projects (not touched in >6 months per audit section 7) | manual | `tar --zstd` the repo to `/Volumes/Bulk/archive/<name>-<date>.tar.zst`, delete the working copy (its `node_modules` goes with it) |
| Docker image exports, VM images, ISOs, datasets | manual | `/Volumes/Bulk/{images,vms,datasets}` |
| Downloads older than 90 days | automation | weekly job in section 5 moves them to `/Volumes/Bulk/downloads-archive/YYYY-MM/` |

## 3. One file to rule the env vars

Create `/Volumes/Fast/.env.d/external-storage.sh` (kept on FAST so it's absent
when the drive is absent, which is the point) and source it from your shell rc.

```bash
# /Volumes/Fast/.env.d/external-storage.sh — sourced by ~/.zshrc
FAST=/Volumes/Fast
export NPM_CONFIG_CACHE="$FAST/cache/npm"
export PNPM_HOME="$FAST/toolchains/pnpm"
export BUN_INSTALL_CACHE_DIR="$FAST/cache/bun"
export PIP_CACHE_DIR="$FAST/cache/pip"
export UV_CACHE_DIR="$FAST/cache/uv"
export POETRY_CACHE_DIR="$FAST/cache/poetry"
export CONDA_PKGS_DIRS="$FAST/cache/conda-pkgs"
export CARGO_HOME="$FAST/toolchains/cargo"
export RUSTUP_HOME="$FAST/toolchains/rustup"
export GOMODCACHE="$FAST/cache/go-mod"
export GOCACHE="$FAST/cache/go-build"
export GRADLE_USER_HOME="$FAST/cache/gradle"
export HOMEBREW_CACHE="$FAST/cache/homebrew"
export PLAYWRIGHT_BROWSERS_PATH="$FAST/cache/ms-playwright"
export PUPPETEER_CACHE_DIR="$FAST/cache/puppeteer"
export HF_HOME="$FAST/models/huggingface"
export OLLAMA_MODELS="$FAST/models/ollama"
# export CLAUDE_CONFIG_DIR="$FAST/agents/claude"   # opt-in, see caveat above
```

In `~/.zshrc`:

```bash
[ -f /Volumes/Fast/.env.d/external-storage.sh ] && source /Volumes/Fast/.env.d/external-storage.sh
```

GUI apps (Ollama menubar, Claude Desktop, Docker Desktop) don't read `.zshrc`.
For those, the LaunchAgent in section 4 runs `launchctl setenv` for the same
variables once the drive is mounted.

## 4. Mount guard: never let a tool silently fall back to the boot drive

A tiny LaunchAgent (`~/Library/LaunchAgents/com.local.external-storage.plist`,
`RunAtLoad` + `StartOnMount`) runs a script that:

1. Waits until `/Volumes/Fast` is mounted (polls up to 60 s).
2. Runs `launchctl setenv VAR value` for every variable in section 3 so GUI apps see them.
3. Verifies each expected symlink target exists; if the drive is missing, writes a
   one-line notice via `osascript -e 'display notification ...'` instead of letting
   `~/.npm` et al. get recreated on Boot.
4. For agentmemory: only starts the daemon (`agentmemory start`) after the
   store path in `~/.agentmemory/iii-config.yaml` is reachable.

The script and plist are small (≈40 lines); they get written in the apply phase,
not now.

## 5. Weekly hygiene job (launchd, Sundays 03:00, all read-mostly)

Runs on Boot regardless of the drives, logs to `/Volumes/Fast/logs/hygiene.log`
(falls back to `~/Library/Logs`):

- `brew cleanup --prune=30` and `brew autoremove`
- `npm cache verify` (garbage-collects the npm cache in place)
- `docker system prune -f --filter "until=720h"` (dangling images/containers older than 30 days; never volumes)
- `xcrun simctl delete unavailable`
- Move `~/Downloads/*` older than 90 days to `/Volumes/Bulk/downloads-archive/YYYY-MM/`
- agentmemory: keep the newest 14 snapshot files in `SNAPSHOT_DIR`, and call
  `POST /agentmemory/retention/evict` (already a feature) so the store itself stays lean
- `tmutil thinlocalsnapshots / 50000000000 4` (ask macOS to thin local snapshots when under 50 GB free)
- Re-run `mac-disk-audit.sh --quick` and keep the last 8 reports in `/Volumes/Bulk/disk-audits/`

Deletes that touch *your* data (Downloads archive move, snapshot pruning) are
opt-in flags in that script, off by default.

## 6. Rollout order (after you approve the audit report)

1. **Prep volumes** — rename to `Fast`/`Bulk`, confirm APFS + ownership on, Spotlight off on Fast, TM exclusion on Fast.
2. **Point Time Machine at Bulk** — biggest single win on most Macs because it releases local snapshots.
3. **Env-var tier** (section 3) — zero risk; caches simply start filling on Fast. Then delete the old boot-drive caches that the audit listed as *Regenerable*.
4. **App-setting tier** — Docker Desktop disk image, Xcode DerivedData, Ollama/LM Studio models.
5. **agentmemory consolidation** — stop daemon, export each scattered `data/` store, import into `/Volumes/Fast/agentmemory/data`, set `~/.agentmemory/iii-config.yaml` + `.env`, restart, verify with `/agentmemory/health` and a `memory_recall`.
6. **Symlink tier** — simulators, iOS backups, editor caches, agent dirs. Install the mount guard first.
7. **Archive tier** — tar stale repos to Bulk, empty trashes, clear `~/.npm/_npx` (stale agentmemory versions pile up there; README already recommends it).
8. **Install the weekly hygiene job.**

Each step has a matching "undo" (unset var / move back / remove symlink), and
none of them touch the audit report's *Review* items without you saying so.
