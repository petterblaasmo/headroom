# Command line

`scripts/bundle.sh --install` links the tool into `~/.local/bin/headroom`.

## Looking

| Command | What it prints |
|---|---|
| `headroom status` | Memory, swap, processor and disk, the findings, and the biggest causes |
| `headroom status --json` | The same as one JSON snapshot |
| `headroom history [--hours N]` | The minute history the app recorded, and its slow moments (default: 1 hour) |
| `headroom heat [--days N]` | Average watts and time spent hot, day by day (default: 14) |

## Asking Claude

| Command | What it does |
|---|---|
| `headroom explain [--effort LEVEL]` | Why the Mac is slow right now and what to do |
| `headroom ask "why was it slow at two?"` | An answer from the recorded history |
| `headroom set-key` | Reads an Anthropic API key from stdin and stores it in the keychain |
| `headroom delete-key` | Removes it; Headroom then uses your Claude Code login |

```sh
pbpaste | headroom set-key
```

## Disk

| Command | What it does |
|---|---|
| `headroom disk` | Scans for finished worktrees, build output, Xcode leftovers, simulators and caches |
| `headroom disk --cached` | Prints the last scan without scanning again |
| `headroom disk --advise` | Also asks Claude what to remove |
| `headroom clean PATH\|ID…` | Shows what removing those items from the last scan would free |
| `headroom clean PATH\|ID… --yes` | Removes them |
| `headroom clean --safe [--yes]` | The same for everything the last scan marked safe |

Nothing is removed without `--yes`.

## Build gate

| Command | What it does |
|---|---|
| `headroom install-hook` | Adds the gate to Claude Code's `settings.json` |
| `headroom uninstall-hook` | Removes it |
| `headroom gate-status` | Slots, builds starting and builds waiting |
| `headroom gate-pass <project>` | Lets that project's waiting builds start now |
| `headroom gate-pass --all` | Lets every waiting build start now |
| `headroom gate` | The hook itself; Claude Code runs it |
| `headroom mcp` | An MCP server over stdio with a `machine_status` tool |

See [build-gate.md](build-gate.md).
