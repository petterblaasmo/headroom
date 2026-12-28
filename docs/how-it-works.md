# How it works

Headroom is a Swift package with four parts.

| Target | What it is |
|---|---|
| `HeadroomCore` | Sampling, grouping, rules, history, the build gate and the disk scan. Foundation only. |
| `HeadroomUI` | The menu, as SwiftUI views over one observable `AppModel`. |
| `HeadroomApp` | The menu bar app, and the offscreen renderer used for screenshots. |
| `headroom` | The command line tool, the Claude Code hook and the MCP server. Links only `HeadroomCore`, so it starts fast. |

## From processes to causes

```
libproc sample ──► Attribution ──► Causes ──► Workloads ──► the menu
   every 2 s        (grouping)      │            │
                                    ▼            ▼
                                Detectors     Relief (pause, resume)
                                (findings)
```

1. **Sample.** `Monitor` reads every process through `libproc`: footprint, CPU time, disk writes, parent, and the process that answers for it. Counters become rates between two samples, and the energy macOS counts per process becomes watts. The Mac's sensors say what it draws in all, how warm the chip is and how fast the fans turn.
2. **Group.** `Attribution` walks each process's ancestors and files it under the thing a person would name:

   | Cause | How it is recognised |
   |---|---|
   | Build | A build driver (`swift-build`, `xcodebuild`, `cargo`, `next build`…) or a compiler above it |
   | Language server | `sourcekit-lsp`, `tsserver`, `rust-analyzer`… |
   | Test run | `jest`, `vitest`, `playwright test` or `tsc`, and their workers |
   | Test browser | A headless Chrome, or anything from Playwright's or Puppeteer's folders |
   | Test copy | An app opened from a worktree or a temporary folder |
   | Dev server | `next dev`, `vite`, `npm run dev` and what they fork, one per checkout |
   | Agent | `claude`, `codex`, `gemini`, `aider`… and the shells it runs |
   | Simulator | Everything under one `launchd_sim`, named from the device's `device.plist` |
   | App | The outermost `.app` bundle of the process that answers for it |
   | macOS | Root-owned processes and anything under `/System` or `/usr` |

3. **Gather.** `Workloads` joins causes per checkout or agent session: the agent, its builds, its test browsers and the dev servers in the same folder become "my-app · feat/search".
4. **Judge.** `Detectors` are plain rules over the figures: swapping, memory pressure, too many builds at once, a process stuck on a core for hours, a full disk. They decide *that* something is wrong. Claude is asked only for *why*, and never decides what gets paused.

## Where the heat comes from

| Figure | Source |
|---|---|
| Watts, whole Mac | The system management controller, key `PSTR`. Chip, memory, screen and the rest; not what charges the battery |
| Hottest | The hottest believable sensor on the processor and graphics cores, read every 12 s |
| Fans | The fastest one, as a share of its top speed |
| Watts per checkout or app | `ri_energy_nj` from `proc_pid_rusage`, summed over its processes |

macOS does not tell an ordinary app what other users' processes draw, so its own work is only known as part of what is left when the named watts are taken off the total. That rest also holds the screen, memory, graphics, and processes that came and went between two samples.

## When the Mac counts as slow

A slowdown starts when, over the last minute, memory pressure was raised for at least half the samples, or swap traffic averaged 20 MB/s. It ends when neither holds. Slow minutes are stored, joined into moments, and shown on the History page with the reason Claude gave at the time.

## Which dev servers and simulators count as unused

- **Dev server:** Headroom reads the TCP ports its processes listen on and the connections open to them. A browser tab holds a connection for as long as the page is open. Ten minutes with nothing connected and under 5 % of a core makes it idle. Where no port can be seen, it takes an hour.
- **Simulator:** in use while the apps installed in it use at least 1 % of a core together. An app that is merely left open does not count. Ten minutes without that makes it unused.

## Keeping cool

`Cooling` moves what agents run to background priority (`PRIO_DARWIN_BG`), where the same work takes a fraction of the power and two to four times as long. Gentler settings change nothing on a process that already runs. Nothing is stopped. The same pages in Playwright's WebKit drew 5.2 W at full speed and 0.8 W slowed, took three times as long, and used half the energy in all (M5 Pro).

| Mode | Compilers | Tests, test browsers, agents' commands, test copies of apps |
|---|---|---|
| Balanced (default) | At 80 °C averaged over 30 s: the hungriest checkout first, another every 24 s while it stays hot. Back to full speed, one at a time, after a minute at 70 °C or less; that minute doubles, up to eight, when the heat comes straight back. Five minutes of each build at most, since an agent gives a command only so long; the next build in the checkout is slowed again | From 24 s after the first build was slowed if it is still hot, or at once if no build is behind it. All of them together, and new ones as they start, since a test is over before its turn would come. They get their speed back first, and after five minutes at most |
| Cool | Always | As in Balanced |
| Fast | Never | Never |

A slowed test may run into a time limit of its own, which is why builds go first. Agents, dev servers, any other command something can connect to, and the app in front keep their speed, and so does a build a person started in their main checkout. A process started by a slowed one is born slowed, so whatever is new and not on the list gets its full speed within one sample. When the last one is let go, and when Headroom quits or starts again after a crash, every process of the user's is set to full speed, which changes nothing for those that have it. On a Mac whose temperature cannot be read, Balanced does nothing.

The slowed process ids are kept in `slowed.json` while they are slowed, and the next launch puts back whatever a crash left behind.

## Unused test browsers

A headless browser that has used less than 1 % of a core for ten minutes, with no test run or build in the same checkout, is offered to be closed. It is never closed by itself, since an agent may hold one open to come back to.

## Making room

When memory stays short for 18 seconds while agents work, `Relief` freezes the builds and test browsers of the heaviest one with `SIGSTOP`. The agent itself keeps running and waits for its command. After 30 seconds of calm the work is resumed, one workload at a time; if that brings the strain back, the calm it asks for next time doubles, up to four minutes. Nothing stays frozen longer than five minutes, and work holding less than 1 GB is not worth freezing.

The frozen process ids are written to `paused.json`. If the app dies, the next launch resumes them.

## History

One row a minute goes into `~/Library/Application Support/Headroom/history.sqlite`: the system figures, watts, temperature and fans, the findings, the biggest causes and who drew the most power. Everything Headroom did by itself is stored beside it. Rows are pruned after 14 days. The Ask box answers from this.
