#!/bin/bash
# mac-disk-audit.sh — READ-ONLY storage + RAM audit for macOS.
#
# Deletes nothing. Moves nothing. Changes nothing. It only measures and
# writes one markdown report so you can decide what to relocate or purge.
#
# Usage:
#   bash disk-audit/mac-disk-audit.sh                 # report -> ~/Desktop/disk-audit-<stamp>.md
#   bash disk-audit/mac-disk-audit.sh /path/out.md    # custom report path
#   bash disk-audit/mac-disk-audit.sh --sudo          # also measure system areas (/Library, /private/var, other users)
#   bash disk-audit/mac-disk-audit.sh --quick         # skip the slow whole-home find() passes
#
# Tested syntax target: macOS /bin/bash 3.2 (no assoc arrays, no mapfile).

set -u

OUT=""
USE_SUDO=0
QUICK=0
for arg in "$@"; do
  case "$arg" in
    --sudo) USE_SUDO=1 ;;
    --quick) QUICK=1 ;;
    *) OUT="$arg" ;;
  esac
done
STAMP="$(date +%Y%m%d-%H%M)"
if [ -z "$OUT" ]; then
  if [ -d "$HOME/Desktop" ]; then OUT="$HOME/Desktop/disk-audit-$STAMP.md"; else OUT="$HOME/disk-audit-$STAMP.md"; fi
fi

TMPD="$(mktemp -d /tmp/disk-audit.XXXXXX)"
CAND="$TMPD/candidates.tsv"
: >"$CAND"
: >"$OUT"

SUDO=""
if [ "$USE_SUDO" = 1 ]; then
  if sudo -v 2>/dev/null; then SUDO="sudo"; else echo "sudo not available; continuing without it" >&2; fi
fi

log() { printf '[%s] %s\n' "$(date +%H:%M:%S)" "$*" >&2; }
w()   { printf '%s\n' "$*" >>"$OUT"; }
h1()  { w ""; w "# $*"; w ""; }
h2()  { w ""; w "## $*"; w ""; }
h3()  { w ""; w "### $*"; w ""; }
fence_start() { w '```'; }
fence_end()   { w '```'; }

hr() { # kilobytes -> human
  awk -v k="${1:-0}" 'BEGIN{ split("K M G T P",u," "); i=1; v=k+0; while (v>=1024 && i<5){v/=1024;i++} printf "%.1f%s", v, u[i] }'
}

run() { # title, command... (captures stdout+stderr into a fence)
  local title="$1"; shift
  w ""; w "**$title**"; w ""
  fence_start
  "$@" >>"$OUT" 2>&1 || w "(command failed or unavailable: $*)"
  fence_end
}

table_start() { w ""; w "| Size | What | Path |"; w "|---:|---|---|"; }

dush() { # label path [category]
  local label="$1" p="$2" cat="${3:-$1}"
  [ -e "$p" ] || return 0
  local kb
  kb=$($SUDO du -sk "$p" 2>/dev/null | cut -f1)
  [ -z "$kb" ] && kb=0
  printf '| %s | %s | `%s` |\n' "$(hr "$kb")" "$label" "$p" >>"$OUT"
  printf '%s\t%s\t%s\n' "$kb" "$cat" "$p" >>"$CAND"
}

du_top() { # path N [extra du flags]
  local p="$1" n="${2:-20}"
  if [ ! -d "$p" ]; then w "_(not present: \`$p\`)_"; return 0; fi
  fence_start
  $SUDO du -xk -d 1 "$p" 2>/dev/null | sort -rn | head -n "$n" | while IFS="$(printf '\t')" read -r kb path; do
    printf '%8s  %s\n' "$(hr "$kb")" "$path"
  done >>"$OUT"
  fence_end
}

find_dirs_named() { # name-pattern -> prints "kb<TAB>path" sorted desc (prunes Library, Trash, node_modules nesting)
  local name="$1"
  find "$HOME" \( -path "$HOME/Library" -o -path "$HOME/.Trash" -o -path "$HOME/.npm" -o -path "$HOME/.cache" -o -path "$HOME/.pnpm-store" -o -path "$HOME/.cargo" -o -path "$HOME/.rustup" \) -prune -o \
       -type d -name "$name" -prune -print 2>/dev/null | while IFS= read -r d; do
    kb=$(du -sk "$d" 2>/dev/null | cut -f1); printf '%s\t%s\n' "${kb:-0}" "$d"
  done | sort -rn
}

print_kb_list() { # reads "kb<TAB>path" from stdin, prints top N with total
  local n="${1:-30}" total=0 count=0
  local tmp="$TMPD/list.$$"; cat >"$tmp"
  total=$(awk -F'\t' '{s+=$1} END{print s+0}' "$tmp")
  count=$(wc -l <"$tmp" | tr -d ' ')
  w "Total: **$(hr "$total")** across **$count** directories. Top $n:"
  fence_start
  head -n "$n" "$tmp" | while IFS="$(printf '\t')" read -r kb path; do printf '%8s  %s\n' "$(hr "$kb")" "$path"; done >>"$OUT"
  fence_end
  printf '%s\t%s\t%s\n' "$total" "$2" "(all $count dirs)" >>"$CAND"
  rm -f "$tmp"
}

# ---------------------------------------------------------------------------
log "Writing report to $OUT"
h1 "Mac storage + memory audit — $(date)"
w "Host: \`$(hostname)\` · User: \`${USER:-$(id -un)}\` · $(sw_vers -productName 2>/dev/null) $(sw_vers -productVersion 2>/dev/null) · Model: \`$(sysctl -n hw.model 2>/dev/null)\` · Chip: \`$(sysctl -n machdep.cpu.brand_string 2>/dev/null)\`"
w ""
w "Mode: sudo=$USE_SUDO quick=$QUICK. **This report is read-only; nothing was deleted or moved.**"

# ---------------------------------------------------------------------------
log "RAM"
h1 "1. RAM (physical memory)"
w "Total RAM: **$(hr $(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1024 )))**"
run "vm_stat (page size 16K on Apple silicon, 4K on Intel)" vm_stat
run "Swap usage" sysctl vm.swapusage
run "Memory pressure" sh -c 'memory_pressure 2>/dev/null | tail -n 3'
run "Swap files on disk" ls -lh /private/var/vm
run "Top 25 processes by resident memory (RSS, MB)" sh -c "ps -axo rss=,pid=,etime=,command= | sort -rn | head -25 | awk '{printf \"%7.0f MB  pid %-6s up %-12s %s\\n\", \$1/1024, \$2, \$3, substr(\$0, index(\$0,\$4), 110)}'"
run "Top by memory per top(1), includes compressed" sh -c 'top -l 1 -o mem -n 20 -stats pid,mem,cmprs,command 2>/dev/null | tail -n 22'

# ---------------------------------------------------------------------------
log "Disks and volumes"
h1 "2. Disks, volumes, and external drives"
run "diskutil list" diskutil list
run "df -h (all mounted filesystems)" df -h
h2 "Volume details (identify internal NVMe vs external NVMe vs 5TB SSD)"
for v in / /Volumes/*; do
  [ -d "$v" ] || continue
  case "$v" in /Volumes/com.apple.TimeMachine*|/Volumes/Recovery) continue ;; esac
  w ""; w "**$v**"; fence_start
  diskutil info "$v" 2>/dev/null | grep -E "Device Node|Device / Media Name|Volume Name|Mounted|File System Personality|Protocol|Removable Media|Solid State|Disk Size|Container Total Space|Container Free Space|Volume Used Space|Volume Free Space|Volume Available Space|Ejectable|Internal|Encrypted" >>"$OUT" 2>&1
  fence_end
done
run "APFS containers (shows purgeable + snapshot usage)" sh -c 'diskutil apfs list 2>/dev/null | grep -E "APFS Container|Capacity In Use|Capacity Not Allocated|Name:|Capacity Consumed|Volume disk" '
run "Local Time Machine snapshots on / (these hold space hostage until thinned)" tmutil listlocalsnapshots /
run "APFS snapshots on /" diskutil apfs listSnapshots /
run "Time Machine destinations" tmutil destinationinfo
run "Time Machine latest backup" tmutil latestbackup

# ---------------------------------------------------------------------------
log "System areas"
h1 "3. System-level usage (outside your home)"
w "Run with \`--sudo\` for accurate numbers here; without it, protected dirs read as 0."
h2 "/System/Volumes/Data top level (this is 'System Data' in About This Mac)"
du_top /System/Volumes/Data 25
h2 "/Library"
du_top /Library 25
h2 "/private/var (vm = swap, folders = per-user caches, log, db)"
du_top /private/var 20
h2 "/private/var/folders (per-user temp + caches; safe-ish, regenerates)"
du_top /private/var/folders 10
h2 "/Library/Developer (CoreSimulator, Xcode toolchains)"
du_top /Library/Developer 15
h2 "/Applications (top 30 by size)"
du_top /Applications 30
h2 "/usr/local and /opt (Homebrew, manual installs)"
du_top /usr/local 15
du_top /opt 15
h2 "/Users (other accounts, shared)"
du_top /Users 10

# ---------------------------------------------------------------------------
log "Home directory"
h1 "4. Home directory overview — $HOME"
du_top "$HOME" 40
h2 "~/Library (top 35)"
du_top "$HOME/Library" 35
h2 "~/Library/Caches (top 30) — almost all regenerable"
du_top "$HOME/Library/Caches" 30
h2 "~/Library/Application Support (top 30)"
du_top "$HOME/Library/Application Support" 30
h2 "~/Library/Containers (sandboxed apps; Docker Desktop lives here)"
du_top "$HOME/Library/Containers" 25
h2 "~/Library/Group Containers"
du_top "$HOME/Library/Group Containers" 15
h2 "~/Library/Developer (Xcode DerivedData, Archives, simulators)"
du_top "$HOME/Library/Developer" 15
du_top "$HOME/Library/Developer/Xcode" 15
du_top "$HOME/Library/Developer/CoreSimulator" 10
h2 "~/Library/Logs"
du_top "$HOME/Library/Logs" 15
h2 "iCloud Drive local cache (~/Library/Mobile Documents) and CloudStorage (Dropbox/GDrive/OneDrive)"
du_top "$HOME/Library/Mobile Documents" 15
du_top "$HOME/Library/CloudStorage" 10

# ---------------------------------------------------------------------------
log "Developer toolchain caches"
h1 "5. Developer toolchain caches, package managers, model weights"
w "Every row here is either regenerable or relocatable to the external drives via an env var or settings toggle (see EXTERNAL-STORAGE-PLAN.md)."
table_start
dush "npm cache (whole)"            "$HOME/.npm"                              "npm"
dush "npm npx cache (stale agentmemory versions pile up here)" "$HOME/.npm/_npx" "npm"
dush "npm _cacache"                 "$HOME/.npm/_cacache"                     "npm"
dush "pnpm store"                   "$HOME/.pnpm-store"                       "pnpm"
dush "pnpm store (Library)"         "$HOME/Library/pnpm"                      "pnpm"
dush "pnpm store (.local)"          "$HOME/.local/share/pnpm"                 "pnpm"
dush "yarn cache"                   "$HOME/.yarn"                             "yarn"
dush "yarn cache (Library)"         "$HOME/Library/Caches/Yarn"               "yarn"
dush "bun"                          "$HOME/.bun"                              "bun"
dush "deno"                         "$HOME/.deno"                             "deno"
dush "nvm (every Node version)"     "$HOME/.nvm"                              "node-versions"
dush "fnm"                          "$HOME/Library/Application Support/fnm"   "node-versions"
dush "volta"                        "$HOME/.volta"                            "node-versions"
dush "~/.cache (generic XDG cache)" "$HOME/.cache"                            "xdg-cache"
dush "HuggingFace hub (model weights)" "$HOME/.cache/huggingface"             "models"
dush "Ollama models"                "$HOME/.ollama"                           "models"
dush "LM Studio"                    "$HOME/.lmstudio"                         "models"
dush "LM Studio (cache)"            "$HOME/.cache/lm-studio"                  "models"
dush "MLX / torch hub"              "$HOME/.cache/torch"                      "models"
dush "whisper models"               "$HOME/.cache/whisper"                    "models"
dush "Playwright browsers"          "$HOME/Library/Caches/ms-playwright"      "browsers"
dush "Puppeteer browsers"           "$HOME/.cache/puppeteer"                  "browsers"
dush "pip cache"                    "$HOME/Library/Caches/pip"                "python"
dush "pip cache (.cache)"           "$HOME/.cache/pip"                        "python"
dush "uv cache"                     "$HOME/.cache/uv"                         "python"
dush "uv cache (Library)"           "$HOME/Library/Caches/uv"                 "python"
dush "pyenv versions"               "$HOME/.pyenv"                            "python"
dush "miniconda"                    "$HOME/miniconda3"                        "python"
dush "anaconda"                     "$HOME/anaconda3"                         "python"
dush "conda pkgs"                   "$HOME/.conda"                            "python"
dush "poetry cache"                 "$HOME/Library/Caches/pypoetry"           "python"
dush "cargo (registry + git)"       "$HOME/.cargo"                            "rust"
dush "rustup toolchains"            "$HOME/.rustup"                           "rust"
dush "Go (pkg/mod cache)"           "$HOME/go"                                "go"
dush "Go build cache"               "$HOME/Library/Caches/go-build"           "go"
dush "gradle"                       "$HOME/.gradle"                           "jvm"
dush "maven"                        "$HOME/.m2"                               "jvm"
dush "Android SDK"                  "$HOME/Library/Android"                   "android"
dush "CocoaPods cache"              "$HOME/Library/Caches/CocoaPods"          "ios"
dush "CocoaPods repos"              "$HOME/.cocoapods"                        "ios"
dush "Xcode DerivedData"            "$HOME/Library/Developer/Xcode/DerivedData" "xcode"
dush "Xcode Archives"               "$HOME/Library/Developer/Xcode/Archives"  "xcode"
dush "Xcode iOS DeviceSupport"      "$HOME/Library/Developer/Xcode/iOS DeviceSupport" "xcode"
dush "CoreSimulator devices"        "$HOME/Library/Developer/CoreSimulator/Devices" "xcode"
dush "CoreSimulator caches"         "$HOME/Library/Developer/CoreSimulator/Caches" "xcode"
dush "iOS device backups"           "$HOME/Library/Application Support/MobileSync/Backup" "ios-backups"
dush "Homebrew cache"               "$HOME/Library/Caches/Homebrew"           "homebrew"
dush "Homebrew prefix (/opt/homebrew)" "/opt/homebrew"                        "homebrew"
dush "Docker Desktop data (VM disk image)" "$HOME/Library/Containers/com.docker.docker/Data" "docker"
dush "Docker config/contexts"       "$HOME/.docker"                           "docker"
dush "OrbStack"                     "$HOME/.orbstack"                         "docker"
dush "OrbStack data"                "$HOME/Library/Group Containers/HUAQ24HBR6.dev.orbstack" "docker"
dush "Colima"                       "$HOME/.colima"                           "docker"
dush "Lima"                         "$HOME/.lima"                             "docker"
dush "Podman"                       "$HOME/.local/share/containers"           "docker"
dush "minikube"                     "$HOME/.minikube"                         "docker"
dush "UTM / Parallels / VMware VMs" "$HOME/Library/Containers/com.utmapp.UTM" "vms"
dush "Parallels VMs"                "$HOME/Parallels"                         "vms"
dush "VMware VMs"                   "$HOME/Virtual Machines.localized"        "vms"
dush "VS Code"                      "$HOME/Library/Application Support/Code"  "editors"
dush "VS Code extensions"           "$HOME/.vscode"                           "editors"
dush "Cursor"                       "$HOME/Library/Application Support/Cursor" "editors"
dush "Cursor (~/.cursor)"           "$HOME/.cursor"                           "editors"
dush "Windsurf"                     "$HOME/.windsurf"                         "editors"
dush "JetBrains"                    "$HOME/Library/Caches/JetBrains"          "editors"
dush "Zed"                          "$HOME/Library/Application Support/Zed"   "editors"
dush "Chrome profile+cache"         "$HOME/Library/Application Support/Google/Chrome" "browsers"
dush "Chrome cache"                 "$HOME/Library/Caches/Google/Chrome"      "browsers"
dush "Arc"                          "$HOME/Library/Application Support/Arc"   "browsers"
dush "Firefox"                      "$HOME/Library/Application Support/Firefox" "browsers"
dush "Slack cache"                  "$HOME/Library/Application Support/Slack" "apps"
dush "Discord"                      "$HOME/Library/Application Support/discord" "apps"
dush "Spotify cache"                "$HOME/Library/Application Support/Spotify" "apps"
dush "Zoom"                         "$HOME/Library/Application Support/zoom.us" "apps"
dush "Steam"                        "$HOME/Library/Application Support/Steam" "apps"
dush "Adobe"                        "$HOME/Library/Application Support/Adobe" "apps"
dush "Final Cut / iMovie libraries (Movies)" "$HOME/Movies"                   "media"
dush "Photos libraries (Pictures)"  "$HOME/Pictures"                          "media"
dush "Music"                        "$HOME/Music"                             "media"
dush "Downloads"                    "$HOME/Downloads"                         "user-files"
dush "Desktop"                      "$HOME/Desktop"                           "user-files"
dush "Documents"                    "$HOME/Documents"                         "user-files"
dush "Trash"                        "$HOME/.Trash"                            "trash"
run "Homebrew: what 'brew cleanup' WOULD remove (dry run, nothing removed)" sh -c 'command -v brew >/dev/null && brew cleanup -n 2>/dev/null | tail -n 25 || echo "brew not installed"'
run "Homebrew installed counts" sh -c 'command -v brew >/dev/null && echo "formulae: $(brew list --formula 2>/dev/null | wc -l | tr -d " ")  casks: $(brew list --cask 2>/dev/null | wc -l | tr -d " ")" || echo "brew not installed"'
run "Docker: system df (read-only, needs daemon running)" sh -c 'command -v docker >/dev/null && docker system df 2>&1 | head -n 20 || echo "docker CLI not installed"'
run "Docker: volumes (look for iii-data = agentmemory engine state)" sh -c 'command -v docker >/dev/null && docker volume ls 2>&1 | head -n 40 || echo "docker CLI not installed"'
run "Docker.raw apparent vs actual size (sparse file)" sh -c 'f="$HOME/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw"; [ -f "$f" ] && { ls -lh "$f"; du -sh "$f"; } || echo "no Docker.raw"'
run "Xcode simulators (runtimes + devices)" sh -c 'command -v xcrun >/dev/null && { xcrun simctl list runtimes 2>/dev/null | head -n 20; echo; echo "devices: $(xcrun simctl list devices 2>/dev/null | grep -c "(")"; } || echo "no xcrun"'
run "Ollama models (if installed)" sh -c 'command -v ollama >/dev/null && ollama list 2>&1 | head -n 40 || echo "ollama not installed"'

# ---------------------------------------------------------------------------
log "AI coding agents + agentmemory"
h1 "6. AI coding agents: Claude Code, Codex, Cursor, Gemini, and agentmemory"
table_start
dush "Claude Code (~/.claude, everything)"    "$HOME/.claude"                      "claude-code"
dush "Claude Code session transcripts (~/.claude/projects)" "$HOME/.claude/projects" "claude-code"
dush "Claude Code debug logs"                 "$HOME/.claude/debug"                "claude-code"
dush "Claude Code shell snapshots"            "$HOME/.claude/shell-snapshots"      "claude-code"
dush "Claude Code todos"                      "$HOME/.claude/todos"                "claude-code"
dush "Claude Code plugins + marketplaces"     "$HOME/.claude/plugins"              "claude-code"
dush "Claude Code statsig/telemetry"          "$HOME/.claude/statsig"              "claude-code"
dush "Claude Code file-history / backups"     "$HOME/.claude/file-history"         "claude-code"
dush "~/.claude.json (settings + per-project state)" "$HOME/.claude.json"           "claude-code"
dush "Claude Desktop app data"                "$HOME/Library/Application Support/Claude" "claude-desktop"
dush "Claude Desktop cache"                   "$HOME/Library/Caches/com.anthropic.claudefordesktop" "claude-desktop"
dush "Codex CLI (~/.codex)"                   "$HOME/.codex"                       "agents"
dush "Gemini CLI (~/.gemini)"                 "$HOME/.gemini"                      "agents"
dush "Copilot CLI (~/.copilot)"               "$HOME/.copilot"                     "agents"
dush "Continue (~/.continue)"                 "$HOME/.continue"                    "agents"
dush "Factory droid (~/.factory)"             "$HOME/.factory"                     "agents"
dush "Hermes (~/.hermes)"                     "$HOME/.hermes"                      "agents"
dush "OpenClaw (~/.openclaw)"                 "$HOME/.openclaw"                    "agents"
dush "pi (~/.pi)"                             "$HOME/.pi"                          "agents"
dush "Warp (~/.warp)"                         "$HOME/.warp"                        "agents"
dush "Kiro (~/.kiro)"                         "$HOME/.kiro"                        "agents"
dush "Qwen (~/.qwen)"                         "$HOME/.qwen"                        "agents"
dush "Cline (~/.cline)"                       "$HOME/.cline"                       "agents"
dush "Antigravity"                            "$HOME/Library/Application Support/Antigravity" "agents"
dush "skills (~/.agents / ~/.skills)"         "$HOME/.agents"                      "agents"
dush "agentmemory state dir (~/.agentmemory, everything)" "$HOME/.agentmemory"     "agentmemory"
dush "agentmemory pinned engine binary"       "$HOME/.agentmemory/bin"             "agentmemory"
dush "agentmemory images (quota default 500MB)" "$HOME/.agentmemory/images"        "agentmemory"
dush "agentmemory snapshots (periodic full copies of the store)" "$HOME/.agentmemory/snapshots" "agentmemory"
dush "agentmemory backups (connect manifests)" "$HOME/.agentmemory/backups"        "agentmemory"
dush "agentmemory standalone fallback store"  "$HOME/.agentmemory/standalone.json" "agentmemory"
dush "agentmemory standalone local.db"        "$HOME/.agentmemory/local.db"        "agentmemory"
dush "agentmemory data (if engine was launched from ~/.agentmemory)" "$HOME/.agentmemory/data" "agentmemory"
dush "iii engine global dir (~/.iii)"         "$HOME/.iii"                         "agentmemory"
h2 "Claude Code transcript inventory"
run "Projects with the most transcript data (top 20)" sh -c 'd="$HOME/.claude/projects"; [ -d "$d" ] && du -sk "$d"/* 2>/dev/null | sort -rn | head -n 20 | awk -F"\t" "{printf \"%8.1f MB  %s\n\", \$1/1024, \$2}" || echo "none"'
run "Transcript counts and the 10 largest .jsonl files" sh -c 'd="$HOME/.claude/projects"; [ -d "$d" ] && { echo "jsonl files: $(find "$d" -name "*.jsonl" 2>/dev/null | wc -l | tr -d " ")"; find "$d" -name "*.jsonl" -size +20M -exec ls -lh {} \; 2>/dev/null | sort -k5 -rh | head -n 10; } || echo "none"'
h2 "agentmemory: where the engine state actually lives"
w "The iii engine stores \`./data/state_store.db\` + \`./data/stream_store\` **relative to the directory agentmemory was launched from**. If you ran \`npx @agentmemory/agentmemory\` from several project folders, there may be several independent stores. Every match below is a separate copy of your memory data (or a stale one)."
run "All engine stores, logs, and data dirs under home" sh -c 'find "$HOME" \( -path "$HOME/Library" -o -name node_modules \) -prune -o \( -name state_store.db -o -name stream_store -o -name "daemon.log*" -o -name "iii*.log" -o -name "*.log.new" \) -print 2>/dev/null | while IFS= read -r p; do printf "%10s  %s  (modified %s)\n" "$(du -sh "$p" 2>/dev/null | cut -f1)" "$p" "$(stat -f %Sm -t %Y-%m-%d "$p" 2>/dev/null)"; done'
run "agentmemory / iii processes running right now" sh -c 'ps -axo pid=,etime=,rss=,command= | grep -E "iii|agentmemory" | grep -v grep | awk "{printf \"pid %-7s up %-12s %6.0f MB  %s\n\", \$1, \$2, \$3/1024, substr(\$0, index(\$0,\$4), 140)}"; true'
run "Files the running engine has open (reveals the live store path)" sh -c 'for p in $(pgrep -f "[/]iii( |$)|agentmemory/bin/iii|iii-engine" 2>/dev/null); do echo "pid $p:"; lsof -p "$p" 2>/dev/null | grep -E "state_store|stream_store|\.log" | awk "{print \"   \" \$NF}"; done; true'
run "agentmemory health (localhost:3111)" sh -c 'curl -s -m 3 http://127.0.0.1:3111/agentmemory/health 2>&1 | head -c 600; echo'
run "agentmemory config/env present (keys only, values hidden)" sh -c 'f="$HOME/.agentmemory/.env"; [ -f "$f" ] && grep -E "^[A-Z_]+=" "$f" | cut -d= -f1 || echo "no ~/.agentmemory/.env"; ls -la "$HOME/.agentmemory" 2>/dev/null; true'
run "agentmemory snapshot files" sh -c 'ls -lh "$HOME/.agentmemory/snapshots" 2>/dev/null | tail -n 15 || true'

# ---------------------------------------------------------------------------
log "Projects and build artifacts"
h1 "7. Projects, repos, and build artifacts under home"
w "Where your code lives, how big each repo is, and when it was last touched. Build artifacts (node_modules, venv, target, dist) are 100% regenerable."
h2 "Candidate project roots"
for d in "$HOME/Developer" "$HOME/Projects" "$HOME/projects" "$HOME/code" "$HOME/Code" "$HOME/src" "$HOME/repos" "$HOME/git" "$HOME/GitHub" "$HOME/Documents/GitHub" "$HOME/Documents/Projects" "$HOME/Documents/code" "$HOME/work" "$HOME/dev" "$HOME/Sites"; do
  [ -d "$d" ] || continue
  h3 "$d"
  du_top "$d" 30
done
if [ "$QUICK" = 0 ]; then
  h2 "Git repositories (size of the whole working tree, last commit date)"
  fence_start
  find "$HOME" \( -path "$HOME/Library" -o -name node_modules -o -path "$HOME/.Trash" \) -prune -o -type d -name .git -print 2>/dev/null | while IFS= read -r g; do
    repo="${g%/.git}"
    kb=$(du -sk "$repo" 2>/dev/null | cut -f1)
    last=$(git -C "$repo" log -1 --format=%cs 2>/dev/null || echo "?")
    branch=$(git -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || echo "?")
    dirty=$(git -C "$repo" status --porcelain 2>/dev/null | wc -l | tr -d ' ')
    printf '%s\t%s\n' "${kb:-0}" "$repo  [last commit $last, branch $branch, $dirty uncommitted]"
  done | sort -rn | head -n 60 | while IFS="$(printf '\t')" read -r kb rest; do printf '%8s  %s\n' "$(hr "$kb")" "$rest"; done >>"$OUT"
  fence_end
  h2 "node_modules directories"
  find_dirs_named node_modules | print_kb_list 30 "node_modules (all)"
  h2 "Python virtualenvs (.venv / venv / env)"
  { find_dirs_named .venv; find_dirs_named venv; } | sort -rn | print_kb_list 20 "python venvs (all)"
  h2 "Rust target dirs"
  find_dirs_named target | print_kb_list 15 "rust target (all)"
  h2 "Build outputs (dist, build, .next, .turbo, out)"
  { find_dirs_named dist; find_dirs_named .next; find_dirs_named .turbo; find_dirs_named build; } | sort -rn | print_kb_list 25 "build outputs (all)"
  h2 "Local .git object stores (top 20)"
  find "$HOME" \( -path "$HOME/Library" -o -name node_modules \) -prune -o -type d -name .git -print 2>/dev/null | while IFS= read -r g; do kb=$(du -sk "$g" 2>/dev/null | cut -f1); printf '%s\t%s\n' "${kb:-0}" "$g"; done | sort -rn | print_kb_list 20 ".git stores (all)"
else
  w "_(--quick: skipped repo/node_modules/venv scans)_"
fi

# ---------------------------------------------------------------------------
log "Large files"
h1 "8. Largest individual files"
if [ "$QUICK" = 0 ]; then
  run "Files over 500 MB in home (excluding iCloud placeholders)" sh -c 'find "$HOME" -xdev -type f -size +500M -not -path "*/Library/Mobile Documents/*" 2>/dev/null | while IFS= read -r f; do printf "%s\t%s\t%s\n" "$(stat -f %z "$f")" "$(stat -f %Sm -t %Y-%m-%d "$f")" "$f"; done | sort -rn | head -n 60 | awk -F"\t" "{printf \"%8.2f GB  %s  %s\n\", \$1/1073741824, \$2, \$3}"'
  if [ -n "$SUDO" ]; then
    run "Files over 1 GB on the whole system volume (sudo)" sh -c "sudo find / -xdev -type f -size +1G 2>/dev/null | while IFS= read -r f; do printf '%s\t%s\n' \"\$(stat -f %z \"\$f\")\" \"\$f\"; done | sort -rn | head -n 40 | awk -F'\t' '{printf \"%8.2f GB  %s\n\", \$1/1073741824, \$2}'"
  fi
else
  w "_(--quick: skipped)_"
fi

# ---------------------------------------------------------------------------
log "External volumes"
h1 "9. External volumes (what is already on the NVMe / 5TB SSD)"
for v in /Volumes/*; do
  [ -d "$v" ] || continue
  case "$v" in /Volumes/com.apple.TimeMachine*|/Volumes/Recovery) continue ;; esac
  if [ "$(stat -f %d "$v" 2>/dev/null)" = "$(stat -f %d / 2>/dev/null)" ]; then continue; fi
  h2 "$v"
  run "df" df -h "$v"
  run "Format + ownership (ignore-ownership breaks symlinked caches)" sh -c "diskutil info \"$v\" | grep -E 'File System Personality|Owners|Encrypted|Protocol|Solid State|Device Node'"
  du_top "$v" 25
  dush "Trash on $v"        "$v/.Trashes"          "trash"
  dush "Spotlight index on $v" "$v/.Spotlight-V100" "spotlight"
  dush "Time Machine backups on $v" "$v/Backups.backupdb" "timemachine"
done

# ---------------------------------------------------------------------------
log "Background services"
h1 "10. What runs at login/boot (services that keep writing to disk)"
run "User LaunchAgents" sh -c 'ls -1 "$HOME/Library/LaunchAgents" 2>/dev/null'
run "System LaunchAgents (3rd party)" sh -c 'ls -1 /Library/LaunchAgents 2>/dev/null'
run "System LaunchDaemons (3rd party)" sh -c 'ls -1 /Library/LaunchDaemons 2>/dev/null'
run "Login items" sh -c 'osascript -e "tell application \"System Events\" to get the name of every login item" 2>/dev/null'
run "Spotlight indexing status per volume" sh -c 'for v in / /Volumes/*; do [ -d "$v" ] && printf "%s: " "$v" && mdutil -s "$v" 2>/dev/null | tail -n 1; done'

# ---------------------------------------------------------------------------
log "Summary"
{
  echo ""
  echo "# 0. SUMMARY — biggest reclaim/relocate candidates (ranked)"
  echo ""
  echo "Ranked by measured size. **Regenerable** = safe to delete, tool rebuilds it. **Relocatable** = move to external drive via env var/setting (see EXTERNAL-STORAGE-PLAN.md). **Review** = your data, decide manually."
  echo ""
  echo "| Size | Category | Path | Action class |"
  echo "|---:|---|---|---|"
  sort -rn "$CAND" | head -n 45 | while IFS="$(printf '\t')" read -r kb cat path; do
    case "$cat" in
      npm|pnpm|yarn|bun|deno|xdg-cache|python|rust|go|jvm|homebrew|browsers|xcode|"node_modules (all)"|"python venvs (all)"|"rust target (all)"|"build outputs (all)"|spotlight) cls="Regenerable + relocatable" ;;
      models|docker|vms|node-versions|android|ios|editors|agents|claude-code|agentmemory) cls="Relocatable" ;;
      trash) cls="Empty when ready" ;;
      ios-backups|timemachine|media|user-files|".git stores (all)"|claude-desktop|apps) cls="Review" ;;
      *) cls="Review" ;;
    esac
    printf '| %s | %s | `%s` | %s |\n' "$(hr "$kb")" "$cat" "$path" "$cls"
  done
  echo ""
  echo "Totals by category:"
  echo ""
  echo "| Size | Category |"
  echo "|---:|---|"
  awk -F'\t' '$3 !~ /^\(all/ {s[$2]+=$1} END{for (k in s) printf "%s\t%s\n", s[k], k}' "$CAND" | sort -rn | head -n 25 | while IFS="$(printf '\t')" read -r kb cat; do printf '| %s | %s |\n' "$(hr "$kb")" "$cat"; done
  echo ""
  echo "---"
  cat "$OUT"
} >"$TMPD/final.md"
mv "$TMPD/final.md" "$OUT"
rm -rf "$TMPD"
log "Done. Report: $OUT"
echo "$OUT"
