# headroom

Menu bar app that explains why your Mac is slow, with AI, and keeps coding agents from swamping it.

- **Slowdowns** are noticed as they start: when memory runs short for a minute, Claude says why in one sentence and a notification offers the fix (pause a build, quit an app).
- **The top of the menu** says what Headroom is doing: whose work it paused to make room, or, while the Mac keeps up, how long it was slow today and what Headroom did about it (builds queued, pauses, disk freed). The bar under it shows who holds the memory, and the menu is tinted green while the Mac keeps up and warm while it is short of memory.
- **Makes room.** When memory runs short while several agents work, it pauses the heaviest one's builds and test browsers, lets them carry on when there is room, and tells you afterwards. The agent itself keeps running.
- **Agents by name.** Memory is counted per agent session and checkout ("my-app · feat/search: build, 4 test browsers"), not per app that happens to host the agents. Each row has the one thing to do: pause what the agent runs (the agent keeps its place), resume it, or end a dev server nobody has open. Headroom reads each server's port and the connections to it: ten minutes with no page open and no work done, and it is listed as idle with one button to end it.
- **Today** lists the day's slow moments with their reasons, so "why was it slow earlier?" is answered before you ask.
- **Build gate** is a Claude Code hook that queues agents' heavy builds when the Mac is full (default: 2 at a time).
- **Free up space** finds finished worktrees, idle build output, Xcode leftovers, simulators and caches, and removes what you pick. Switched on, it does this by itself once a day: finished worktrees and idle build folders that a fresh scan marks safe, and caches unused for a week.
- **Ask** answers questions like "why was it slow at two?" from two weeks of minute-by-minute history.

## Install

```sh
scripts/bundle.sh --install   # ~/Applications/Headroom.app and ~/.local/bin/headroom
headroom install-hook         # add the build gate to Claude Code (uninstall-hook removes it)
```

Claude is reached through your Claude Code login. `headroom set-key` stores an Anthropic API key in the keychain instead.

## CLI

| Command | What it does |
|---|---|
| `headroom status [--json]` | What is slowing the Mac down right now |
| `headroom explain` | Claude's diagnosis and suggested actions |
| `headroom ask "why was it slow at two?"` | Answer from the recorded history |
| `headroom history [--hours N]` | The minute history the app recorded, and its slow moments |
| `headroom disk [--advise]` | Scan for space to free, optionally with Claude's picks |
| `headroom clean PATH… \| --safe [--yes]` | Remove items from the last scan (dry run without `--yes`) |
| `headroom gate-status` | Build slots, reservations and waiting agents |
| `headroom mcp` | MCP server with a `machine_status` tool for agents |

## What it will and won't remove

- A worktree goes whole only when its PR is merged or closed (or HEAD is already in main), it has no uncommitted changes, nothing has used it for 3 days and no process is working in it. It goes through `git worktree remove` without `--force`; the branch and its commits stay.
- Build output (`.build`, `node_modules`, `.next`…) is deleted only while git still ignores it and tracks nothing inside.
- Anything used in the last day, or with a process in it, is kept. Nothing is removed without a confirm; the daily clean is off until you switch it on, and its confirm says what the first run takes.
- Sizes are what deleting frees: APFS clones and hard links shared with other files don't count.

## Privacy

Claude sees process, project and branch names and numbers. Disk scans reach Claude as short references, without file paths. History stays in `~/Library/Application Support/Headroom/history.sqlite` and is pruned after 14 days.
