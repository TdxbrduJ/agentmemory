# disk-audit

Tooling for auditing a Mac's storage and RAM and planning a move of heavy, regenerable
data onto external drives. Built alongside agentmemory because the agentmemory engine
store, snapshots, and image cache are among the things worth relocating.

| File | Purpose |
|---|---|
| `mac-disk-audit.sh` | **Read-only** scanner. Writes one markdown report (ranked summary first). Deletes and moves nothing. |
| `EXTERNAL-STORAGE-PLAN.md` | The relocation framework: what goes on the fast NVMe vs the 5 TB SSD, which env var / app setting / symlink moves each item, mount guard, weekly hygiene job, rollout order. |

## Run the audit (on the Mac, in Terminal)

```bash
git fetch origin claude/charming-goldberg-5sfrl4 && git checkout claude/charming-goldberg-5sfrl4
```

```bash
bash disk-audit/mac-disk-audit.sh
```

Full scan of a large home directory takes a few minutes (it `du`s everything and walks
the tree for `node_modules`, `.git`, venvs, and files over 500 MB). Options:

```bash
bash disk-audit/mac-disk-audit.sh --sudo    # also measure /Library, /private/var, other users
```

```bash
bash disk-audit/mac-disk-audit.sh --quick   # skip the slow whole-home find passes
```

The report lands at `~/Desktop/disk-audit-<stamp>.md`. Section 0 is the ranked list of
reclaim/relocate candidates; section 6 shows every agentmemory engine store on the
machine and which one the running daemon actually has open.
