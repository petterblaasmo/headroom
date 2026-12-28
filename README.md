<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/icon-dark.png">
    <img src="docs/images/icon-light.png" width="112" alt="Headroom’s icon: an H whose crossbar is how full the memory is">
  </picture>
</p>

<h1 align="center">Headroom</h1>

<p align="center">
  <b>An activity monitor for Macs that run coding agents, with the tools to fix what it finds.</b><br>
  It says who makes the Mac hot or slow, cools it down by itself, and keeps parallel agents from swamping it.
</p>

<p align="center">
  <img alt="macOS 15 or later" src="https://img.shields.io/badge/macOS-15%2B-111111">
  <img alt="Swift 6" src="https://img.shields.io/badge/Swift-6-F05138">
  <a href="https://github.com/petterblaasmo/headroom/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/petterblaasmo/headroom?color=111111"></a>
  <a href="LICENSE"><img alt="MIT licence" src="https://img.shields.io/badge/licence-MIT-2E7D5B"></a>
</p>

<p align="center">
  <img src="docs/images/now-light.png" width="340" alt="The menu while the Mac is hot, light">
  <img src="docs/images/now-dark.png" width="340" alt="The same menu, dark">
</p>

## Why

Five agents each start a Swift build. Memory fills, macOS swaps, and the menu bar takes seconds to answer. Activity Monitor then shows 900 processes and says the app that hosts the agents "uses 13 GB".

Headroom answers the questions that view leaves open:

| Question | Where Headroom answers it |
|---|---|
| Why is it slow right now? | One sentence at the top of the menu, written by Claude from live figures |
| Why is it hot? | The last hour's power, and the watts of each agent, app and simulator |
| Who holds the memory? | Agents by checkout and branch, simulators by device, apps, dev servers |
| What can I do about it? | A short list with one button each, biggest gain first |
| Can it not get this bad again? | A build gate makes agents' heavy builds take turns |

## What it does

<table>
<tr>
<td width="50%" valign="top">

### See

- **How the Mac is doing** in a sentence, with the last hour's power under it. The rest shows up only when something is wrong.
- **Who makes the heat**, or holds the memory. An agent's session, its builds and its test browsers count as one thing, named after the checkout it works in.
- **Everything running**, sortable by power, processor or memory. Open a row to see its heaviest processes.
- **A booted iOS simulator is one row**, not 200 processes.
- **Dev servers** with their port, uptime and whether any page is connected.

</td>
<td width="50%" valign="top">

### Fix

- **Cool, Balanced or Fast**: agents' work runs gently while the Mac is hot. Cool slows their builds all the time, Fast slows nothing.
- **Things to tidy up**: unused simulators, idle dev servers and apps that have grown large, each with the memory it gives back.
- **Pause** an agent's builds without losing the agent's session, and resume them later.
- **End** a dev server nobody has open, **shut down** a simulator, **quit** or **restart** an app.
- **Free disk space**: finished worktrees, stale build folders, Xcode leftovers and caches, with rules for what is never touched.
- **Ask** "why was it slow at two?" and get an answer from two weeks of history.

</td>
</tr>
</table>

<p align="center">
  <img src="docs/images/processes-light.png" width="270" alt="The list of everything running">
  <img src="docs/images/history-light.png" width="270" alt="Everything Headroom did by itself, with reasons">
  <img src="docs/images/settings-light.png" width="270" alt="What Headroom may do by itself">
</p>

### What it does by itself

Everything automatic is listed under Settings, can be switched off, and is written to History with its reason.

| Rule | Default | What happens |
|---|---|---|
| Take turns | on, 2 at once | An agent's heavy build waits until a slot is free, at most 8 minutes |
| Pause work when memory is short | on | The heaviest builds and test browsers are frozen, then resumed when there is room, after 5 minutes at most. Work no T3 Code agent is waiting on goes first |
| End unused dev servers | off | Dev servers with nothing connected for 2 hours are ended, or after 10 minutes once every T3 Code thread in the checkout is settled. Never while a thread there is working |
| When the Mac is hot | Balanced | Agents' compilers run at background priority until it has cooled, and their tests, test browsers and scripts too if that is not enough, for five minutes each at most. Cool always slows compilers, Fast nothing |
| Shut down unused simulators | off | Simulators unused for 4 hours are shut down, or for 30 minutes while no T3 Code thread is working anywhere |
| Clean up the disk every day | off | Removes what a fresh disk scan marks safe |
| Stay up to date | on | A new version is fetched, verified and installed while the menu is closed and nothing is going on |

A project on the "Left alone" list is never held, slowed, paused or ended. More in [docs/automation.md](docs/automation.md).

## Install

**[Download Headroom.dmg](https://github.com/petterblaasmo/headroom/releases/latest/download/Headroom.dmg)**, open it and drag Headroom to Applications. It needs macOS 15 or later and runs on Apple silicon and Intel. The app is signed with a Developer ID and notarised by Apple, so it opens without a warning. After that it keeps itself up to date; version 0.1.0 is the one exception and has to be replaced by hand.

Headroom lives in the menu bar as an H whose crossbar rises as memory fills, and says "Slow" while the Mac lags. Two optional steps:

```sh
# the command line tool
mkdir -p ~/.local/bin && ln -sf /Applications/Headroom.app/Contents/Helpers/headroom ~/.local/bin/headroom

# the build gate for Claude Code (also under Settings in the menu)
headroom install-hook
```

The explanations and the Ask box use Claude through your Claude Code login; `headroom set-key` stores an Anthropic API key in the keychain instead. Without either, everything else still works.

### From source

Requires Xcode 16 or later (Swift 6).

```sh
git clone https://github.com/petterblaasmo/headroom.git
cd headroom
scripts/bundle.sh --install   # builds, then installs ~/Applications/Headroom.app and ~/.local/bin/headroom
```

A build from source does not update itself: `git pull` and run the script again.

To remove it:

```sh
headroom uninstall-hook
pkill -x HeadroomApp
rm -rf /Applications/Headroom.app ~/Applications/Headroom.app ~/.local/bin/headroom ~/Library/Application\ Support/Headroom
defaults delete com.petterblaasmo.headroom
```

## Command line

| Command | What it does |
|---|---|
| `headroom status [--json]` | What is slowing the Mac down right now |
| `headroom explain` | Claude's diagnosis and suggested actions |
| `headroom ask "why was it slow at two?"` | An answer from the recorded history |
| `headroom history [--hours N]` | The minute history and its slow moments |
| `headroom heat [--days N]` | Average watts and time spent hot, day by day |
| `headroom disk [--advise]` | Scan for space to free, optionally with Claude's picks |
| `headroom clean PATH… \| --safe [--yes]` | Remove items from the last scan (a dry run without `--yes`) |
| `headroom gate-status` | Build slots, reservations and waiting agents |
| `headroom gate-pass <project> \| --all` | Let waiting builds start now |
| `headroom mcp` | An MCP server with a `machine_status` tool, so agents can check before a heavy build |

The full reference is in [docs/cli.md](docs/cli.md).

## Safety

- **Pausing** sends `SIGSTOP` to builds and test browsers only, never to the agent. If Headroom crashes, the next launch resumes whatever it left frozen.
- **The build gate fails open.** If Headroom is not installed any more, the build simply runs. If the wait runs out, the agent is told why and can run it again.
- **Nothing is deleted without a confirm**, and the daily clean is off until you switch it on. A worktree is removed only when its pull request is merged or closed, it has no uncommitted changes, and nothing has used it for three days. It goes through `git worktree remove` without `--force`, so the branch and its commits stay.
- **The app that hosts your agents** is never offered as something to quit.

## Privacy

Headroom runs locally and has no telemetry. Once a day it asks GitHub whether there is a new version, unless you switch that off. When you use the explanations or the Ask box, Claude receives process, project and branch names with their figures. Disk scans reach Claude as short references without file paths. History stays in `~/Library/Application Support/Headroom/` and is pruned after 14 days. Details in [docs/privacy.md](docs/privacy.md).

## Documentation

| Page | What is in it |
|---|---|
| [How it works](docs/how-it-works.md) | Sampling, grouping processes into causes, the rules that decide what is slow |
| [Build gate](docs/build-gate.md) | The Claude Code hook, which commands count as heavy, slots and waiting |
| [Automation](docs/automation.md) | Every rule, its default, and the settings file |
| [Command line](docs/cli.md) | Every command with examples |
| [Privacy](docs/privacy.md) | What stays on the Mac and what Claude sees |
| [Contributing](CONTRIBUTING.md) | Building, testing and rendering screenshots |
| [Releasing](docs/releasing.md) | How a signed, notarised release is made |

## Licence

[MIT](LICENSE)
