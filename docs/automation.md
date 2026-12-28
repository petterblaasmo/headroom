# Automation

Headroom acts by the rules on its Settings page, and the choice of Cool, Balanced or Fast at the foot of the menu, and no others. Everything it does is listed on the History page with what it did, to whom, for how long and why.

<p align="center"><img src="images/settings-light.png" width="340" alt="The Settings page"></p>

| Rule | Default | Options | Setting |
|---|---|---|---|
| Take turns | on | 1 to 6 at once (2) | `gateEnabled`, `maxConcurrentBuilds` |
| Test runs at once (and type checks) | 2 | 1 to 6. In a line of their own, with a wait of 2 min at most | `maxConcurrentChecks` |
| Longest wait for a build | 8 min | 1, 2, 4, 8 min. After it, the build runs if memory keeps up and is refused if not | `maxWaitSeconds` |
| When the Mac is hot | Balanced | Cool, Balanced, Fast | `heatMode` |
| Pause work when memory is short | on | | `autoRelief` |
| Longest pause | 5 min | 1, 2, 5, 10 min | `longestPauseSeconds` |
| End unused dev servers | off | after 30 min to 8 h (2 h) | `autoEndServers`, `endServersAfterSeconds` |
| Shut down unused simulators | off | after 1 h to 1 d (4 h) | `autoShutSimulators`, `shutSimulatorsAfterSeconds` |
| Clean up the disk every day | off | | `autoClean` |
| Stay up to date | on | | in the app's preferences, not the settings file |
| Left alone | empty | project names | `exempt` |

The settings live in `~/Library/Application Support/Headroom/settings.json`. The app and the command line tool read the same file.

## What each rule will not do

- **Slowing work** never touches an agent, a dev server, the app in front, or a build you started in your main checkout. Tests, test browsers, scripts and test copies of apps are slowed only when slowing a build was not enough, and may run into time limits of their own. In Balanced a build finishes at full speed after five minutes; the rest does in Cool as well.
- **Pausing** never touches an agent, only what it runs, and never a dev server unless you press Pause yourself.
- **Pausing** asks T3 Code first, through `t3 thread list`, which agents are in the middle of a turn. Their builds are paused only when nothing else big enough is left; the History page says so when that happens. Without `t3`, every agent counts as idle, as before. Headroom asks the agents nothing, since a busy thread reads a message only once its turn is over.
- **Ending servers** only applies to servers whose ports Headroom can see, and never while a T3 Code thread in that checkout is working. With no agent in the checkout it waits the rule's time; once every T3 Code thread there is settled, 10 minutes with nothing connected is enough.
- **Shutting a simulator down** keeps what is installed in it. Nothing records which thread booted a simulator, so the shorter wait of 30 minutes goes by the whole Mac: it applies only while T3 Code says no thread is working in any checkout an agent sits in.
- **A project that is left alone** is never held in line, slowed, paused or ended. The quickest way to add one is "Leave … alone" under a row on the History page.

## Updates

Headroom looks for a new version once a day and fetches it in the background. It restarts into it once the menu has been closed for ten minutes, the Mac is not slow, and nothing is paused, being cleaned, scanned or asked. Until then the menu says it is ready, with a Restart button. The History page lists each update.

Only what is signed with the release key is accepted, both the list of versions and the app itself. "Check for updates…" on the Settings page asks at once, also when the rule is off. A build from source has neither the rule nor the button.

## The daily clean

Off until you switch it on, and the question it asks first shows what the first run would take.

| Kind | Removed when |
|---|---|
| Worktree | Its pull request is merged or closed (or its HEAD is already in the main branch), it has no uncommitted changes, nothing has used it for 3 days (1 day once its T3 Code thread is settled), no process works in it, and no T3 Code thread in it is unsettled or snoozed. Removed with `git worktree remove`, never `--force`; the branch stays. |
| Build output (`.build`, `node_modules`, `.next`…) | git still ignores the folder and tracks nothing inside it |
| Caches | Unused for a week |

Anything used in the last day, or with a process in it, is kept. Sizes are what deleting frees: APFS clones and hard links shared with other files do not count.
