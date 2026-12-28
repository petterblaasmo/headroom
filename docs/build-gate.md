# Build gate

Several agents starting a cold build at the same moment is what fills a Mac. The gate makes those builds take turns.

## Setup

```sh
headroom install-hook     # adds a PreToolUse hook for the Bash tool to Claude Code's settings.json
headroom uninstall-hook   # removes it and leaves everything else in the file as it was
```

The hook runs `headroom gate` before each shell command an agent starts. Commands that are not heavy builds pass straight through.

## What counts as a heavy build

Matched per shell segment, so `cd app && swift build 2>&1 | tail` counts.

| Tool | Commands |
|---|---|
| Swift | `swift build`, `swift test`, `swift run`, `swift-build` |
| Xcode | `xcodebuild`, except `-list`, `-showBuildSettings` and `-version` |
| Rust | `cargo build`, `test`, `run`, `check`, `clippy` |
| JavaScript | `npm`, `pnpm`, `yarn` or `bun` with `build` or `run build`; `next`, `vite`, `astro` or `nuxt` with `build` |
| Scripts | Anything named `build.sh` |

## Tests and type checks

These are short, use every core and are run all day, so they take turns in a line of their own: two at once, and two minutes at most. They never wait for a build, and a build never waits for them.

| What | Commands |
|---|---|
| Tests | `jest`, `vitest`, `mocha`, `playwright test`, also through `npx`, `pnpm exec` and the like |
| Type checks | `tsc` |
| Scripts | `test`, `check`, `typecheck` and `e2e` through `npm`, `pnpm`, `yarn` or `bun` |

A run that names a test file goes straight through and takes no slot, and so does anything in watch mode.

## What happens to one

| Situation | Result |
|---|---|
| A slot is free | The build starts and takes the slot |
| All slots are taken | The build waits. The menu lists it with a **Run now** button |
| Several builds wait | A build from a T3 Code thread you started goes before builds from threads agents started; otherwise the oldest goes first |
| A slot frees up | A waiting build starts, and the agent is told how long it waited and why |
| The longest wait runs out (default 8 minutes) and memory keeps up | The build runs, and the agent is told it waited |
| The longest wait runs out and memory is short | The command is refused with the reason and how many builds were ahead, and the agent can run it again |
| The project is on the "Left alone" list | The build is never held |
| Headroom is not installed any more | The hook exits 0 and the build runs |

## Controls

| Where | What |
|---|---|
| Settings page | Switch the gate on or off, builds at once and test runs at once (1 to 6 each), longest wait (1 to 8 minutes) |
| `headroom gate-status` | Slots, builds starting, builds waiting |
| `headroom gate-pass <project>` | Let that project's waiting builds start now |
| `headroom gate-pass --all` | Let every waiting build start now |
| `HEADROOM_GATE=off` in the environment | Skip the gate for that command |

## For agents

`headroom mcp` is an MCP server over stdio with one tool, `machine_status`. It returns memory, swap, processor and disk pressure, what is causing it, and how many build slots are free, so an agent can check before it starts something heavy.

```json
{ "mcpServers": { "headroom": { "command": "headroom", "args": ["mcp"] } } }
```
