# Privacy

Headroom has no telemetry and no account. It talks to Claude when asked to explain something, and to GitHub to see whether there is a new version.

## What stays on the Mac

Everything in `~/Library/Application Support/Headroom/`:

| File | What is in it |
|---|---|
| `history.sqlite` | One row a minute of system figures, findings and the biggest causes, and what Headroom did. Pruned after 14 days. |
| `settings.json` | The rules |
| `gate.json` | Builds that are starting or waiting |
| `disk-report.json` | The last disk scan |
| `paused.json` | Process ids that are frozen right now, so a crash cannot leave them frozen |

An Anthropic API key, if you set one, is in the macOS keychain.

## What Claude sees

| When | What is sent |
|---|---|
| A slowdown is explained (automatically, or with Ask Claude or `headroom explain`) | System figures, a short trend, the findings, and the biggest causes with their names: process, app, project and branch names |
| A question in the Ask box or `headroom ask` | The question and the stretch of recorded history it is about |
| Clean-up advice (`headroom disk --advise`, or in the app) | The scan's items as short references with sizes and ages. No file paths. |

Requests go through your Claude Code login, or straight to the Anthropic API with your key. "Explain Slowdowns Automatically" in the settings menu switches the automatic ones off. Without Claude Code and without a key nothing is sent at all, and everything except the explanations keeps working.

## What GitHub sees

Once a day the app fetches a small file from this repository's newest release, and the new version if there is one. The request carries nothing about you or your Mac beyond what any download does: an address and the app's version. Switch off "Stay up to date" on the Rules page and it is never sent. A build from source never sends it.

## What it reads

Process names, arguments and working folders for builds, agents, script hosts and language servers; listening ports of dev servers; the names of iOS simulators; and for the disk scan, your git checkouts and the state of their pull requests through `gh`.
