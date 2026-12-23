# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/).

## Unreleased

### Added

- **The menu bar shows what the last half hour cost.** On battery it reads
  `62% ↓6.2%` instead of instantaneous watts, with the span since you unplugged
  (`↓1.1%/8m`) when that is shorter. Measured on the raw mAh counter, because macOS's
  integer percent wanders by two points on its own.
- **Drain trend panel.** A least-squares slope over the last 30 minutes, rated
  Light / Moderate / Heavy / Very heavy, compared with your median rate over
  the past week, and flagged when the last ten minutes are climbing or easing
  off. Charted as charge with the fitted line over it, and as a rolling
  five-minute slope — the derivative — against your usual rate.

- **GPU use per app.** The sampler reads each process's GPU time from the GPU
  driver (no root needed), credits it to the app that launched it, and the panel
  lists what is keeping the GPU busy. Found on the first read: a local-model
  indexer holding 49% of the GPU, invisible to every existing list because CPU
  ranking has no GPU in it and energy impact folds it in with CPU.
- **Quit from the list.** Every app row has a ⋯ menu and right-click menu with
  Quit, Force Quit, and Show in Finder. It acts on the app you launched, not the
  helper; re-checks the pid is still the same program first; and is never
  offered for processes you do not own.

### Changed

- **It can stand in for Apple's battery icon.** The menu bar always shows the
  charge, taken from macOS the moment it changes, plugging in included. It used
  to trail by up to 45 seconds and hide the charge while on battery.
- **Quicker and lighter.** An open panel updates within seconds of a new sample
  and rebuilds only then; a closed one wakes once a minute instead of four times.
- **Stores far less.** Processes that used next to nothing are not written, and
  per-process energy older than a day keeps one tick per five minutes. It was
  heading for twelve million rows a month. An index nothing used is gone.

### Fixed

- **Per-app energy stopped after about half a day.** Each powermetrics reading
  left both of its output pipes open. After about 1,270 readings the daemon was
  out of file descriptors and every later launch failed, until a restart bought
  another half day. The runner now closes what it opens, drains its autorelease
  pool, and kills a powermetrics that ignores the polite signal.
- **The panel says when per-app energy has stopped**, and how to restart it.
- **The power list never ranked by measured energy**, even with the root daemon
  running: it read the rows that carry CPU but no energy. It now uses the
  powermetrics rows when they cover the last ten minutes, and CPU otherwise.
- **Most reported stalls were not stalls.** macOS's memory *warning*, which a
  busy Mac sits in for hours, counted as one by itself; so did reading files
  quickly, and five megabytes of swap. Episodes also ran straight through sleep.
  One ordinary week went from 148 stalls and 48 hours to 99 and under one hour.
- Stalls are only pinned on a session that held a substantial share of the Mac,
  in the pressure panel as well as the insights.
- With the root daemon installed, the list no longer blames unreadable root
  processes or suggests installing it.
- The week view draws hourly bars labelled by day, not two thousand slivers
  labelled "12:00 AM" seven times. Stall and insight times name the day.
- The activity chart draws bars. It was drawing dashes floating at each value.
- A CPU stall names the busiest process, not the one holding the most memory,
  and nothing is named when nothing was heavy.
- Insights stay quiet about apps when energy was recorded for less than half
  the window, instead of crediting a few minutes' readings with all of it.
- "DEAD_TASKS" is called short-lived processes, Dia's helpers count as Dia, and
  the kernel is no longer marked "not running".
- The database file shrinks after old rows are thinned; SQLite keeps the freed
  pages otherwise.
- Header no longer reads "Charging · Charging"; small print is legible.
- **The app was one of the larger energy users on the machine it measured.**
  It rebuilt the full report every 15 seconds with the panel closed. The menu
  bar now reads two hours of battery rows; the report is built only while the
  panel is open, and builds several times faster: tracked rows are thinned in
  SQL for the session timeline, and only the stalls on screen get attribution,
  each from its own rows (it was quadratic). A week went from 11 s to 2.9 s;
  the default 6 h window takes 0.4 s.
- **The database grew a gigabyte a month**, almost all of it tracked rows at a
  hundred-odd per 30-second tick. Rows older than a day are now thinned to one
  tick per five minutes, a day at a time, resuming where they left off.
- **Sampler failures were invisible.** Errors went only to the unified log,
  which recorded nothing, so per-app energy rows stopped for hours with an
  empty `daemon.log`. Failures now go to `daemon.log` when they start, change,
  and every ten minutes, and recovery is logged too.
- **One bad byte dropped every process for the tick.** Invalid UTF-8 in a
  single process name, or trailing output after the plist separator, failed the
  whole powermetrics document. The parser now repairs and retries.
- **Percentages were shares of what the tool tracked, not of your Mac.** A row
  reading "Arc 75%" meant 75% of the 0.6 cores the list happened to see, on a
  machine using 3. Shares are now against measured machine-wide CPU, so 40%
  means 40% of the Mac. On a real machine the top row went from 75% to 5.9%.
- **Most CPU was silently dropped.** The sampler kept the top 6 processes per
  resource; measured against ground truth that covered 62% of process CPU. It
  now keeps 20, and what is still unlisted is shown as an explicit row rather
  than vanishing.
- The remainder is split by *why* it is unaccounted for: processes below the
  cut, versus CPU that cannot be read at all. `proc_pidinfo` and
  `proc_pid_rusage` are both denied for processes the user does not own, so an
  unprivileged sampler cannot see any root-owned process — `syspolicyd` and
  `WindowServer` were the two heaviest on the machine this was found on, and
  `/bin/ps` only manages it by being setuid root. That row says so instead of
  claiming to be kernel time.
- The sampler records the summed CPU of every process it can see each tick, so
  "not listed" and "not readable" are distinguishable at all.

### Investigated and found correct

- The kernel tick-counter maths was suspected of reading ~1.5x high. Measured
  against `top` over identical windows it agrees to within half a percent
  (23.9/24.0, 26.6/26.1, 22.5/22.2). The earlier discrepancy was two readings
  taken at different moments on a fluctuating machine, not a bug.

## 1.0.0 — 2026-08-17

First release.

### Added

- Stall diagnosis, a second axis alongside battery drain: `pressure_samples`
  records memory pressure, swap, page-ins, load average, and thermal throttling
  every tick, and `StallAnalyzer` turns stretches of it into episodes with a
  cause and a severity. A Mac can hang badly on AC power while the battery is
  untouched, so this is measured in its own right rather than inferred from watts.
- Coding-agent sessions, grouped by process ancestry: an orchestrator plus every
  agent, helper, and compiler beneath it collapses into one row, so eight
  `claude` processes read as "one Rudder session running eight agents, holding
  11 GB". An agent with no orchestrator ancestor roots its own session.
  Recognizes `claude`, `codex`, `aider`, `goose`, `opencode`, `amp`,
  `cursor-agent`, `gemini`, `copilot`, `crush`, and `droid` under `rudder`,
  `conductor`, `crystal`, `sculptor`, or `vibe-kanban`.
- Stalls are attributed to the sessions that were resident through them, in
  correlational wording ("was running", never "caused"), and only when a session
  held a substantial share of the machine — a stall caused by something else is
  reported with no culprit rather than blamed on whichever agent was running.
- Two insight rules: one for stalls, one warning when agent sessions hold a large
  share of memory before anything has stalled yet.
- `System pressure` and `Agent sessions` panels in the popover, placed above the
  battery attribution — when a Mac is stalling, that is the question being asked.
- Agent sampling works with no privileges. Ancestry, resident memory, and CPU
  time come from the process table rather than `powermetrics`, so stall
  attribution does not wait for the root daemon to be installed. Costs about 4 ms
  per 30-second tick.
- The machine's heaviest processes by memory, CPU, and disk are recorded
  alongside the agent sessions, so a stall caused by Spotlight, Time Machine, or
  a runaway browser is named rather than reported with no culprit. An agent
  session still outranks a lone process as the thing to blame, because a session
  is the more actionable unit.
- Per-process and system-wide disk I/O, via `proc_pid_rusage` and
  `IOBlockStorageDriver`. Disk stalls are a common reason a Mac feels frozen and
  were invisible in every other signal here — a process can pin the machine
  while using little CPU and no unusual memory.
- Pressure is now sampled every **5 seconds** rather than every 30, with the
  process table still read every 30. A twenty-second stall used to fall entirely
  between two samples; the minimum recordable episode drops from 45 s to 15 s.
- Sampler starvation is treated as evidence. When the daemon cannot get
  scheduled for several intervals while the monotonic clock keeps pace with the
  wall clock, the machine was awake and unable to spare four milliseconds — that
  gap is recorded as a critical stall spanning the hole itself. Sleep leaves the
  same hole and is excluded by comparing the two clocks.
- `ppid` and `resident_bytes` on `process_samples`, a `tracked_samples` table,
  and uptime/disk/interval columns on `pressure_samples` (schema v3 through v5).
  All migrate in place, and an app built against the new schema reads an older
  daemon's database without error — it simply has less to say.

- An activity timeline: the day in five-minute slices, on one scale, over the
  range the picker actually names — and every slice opens into what was running
  during it, with agent sessions grouped. Replaces a chart that plotted battery
  percentage and watts on one frame with two y-scales, mostly across hours it
  had no data for.
- CPU is now measured as real utilisation from `host_statistics(HOST_CPU_LOAD_INFO)`
  tick counters rather than inferred from the load average, which is a queue
  length and says nothing about work done. It also keeps working on AC, where
  there is no battery discharge to measure at all.
- `Scripts/install-agent.sh` and `uninstall-agent.sh`: a per-user install with no
  root and no password, following the LaunchAgent + login-item pattern. The root
  daemon is now optional and buys exactly one thing — per-app energy attribution.

- Terminal work is attributed to the **tab**, not the terminal. A tab is found
  in the process tree — one `login` + `zsh` per tab — and labelled with the
  folder it is sitting in, which is where the terminal gets its own title, so no
  accessibility or screen-recording permission is involved. Everything spawned
  inside a tab counts toward it, however deep.
- One headline list, "using the most power", replacing the category breakdown,
  top-offenders, agent-session, and drain-chart panels. Rows below a floor are
  dropped: an idle Mac has a hundred processes ticking over at a thousandth of a
  core, and ranking those produces a confident list of `distnoted` and
  `suggestd` that means nothing.
- Diagnosis panels now appear only when there is something to report.
- Helper processes are named after the app the human launched. A row reading
  "Browser Helper (Renderer)" names neither the app nor the page; walking up to
  the process just below `launchd` recovers "Arc", because that is where a
  user-launched app sits. Daemons `launchd` started directly are already their
  own root, and work started in a terminal still belongs to its tab — the walk
  stops at a terminal rather than rolling a tab up into "ghostty".
- Each kept process's ancestors are recorded too, so that walk has a chain to
  follow. They cost nothing and would never survive a top-N cut.

### Removed

- `DrainChartView`, `CategoryBreakdownView`, `TopOffendersView`,
  `ProcessSamplerMissingNotice`, and `ChartData`, all superseded by the single
  power list and the activity timeline.

### Fixed

- Executables installed under a version directory were named after the version.
  Claude Code lives at `~/.local/share/claude/versions/2.1.233`, so `argv[0]`'s
  last component is a version number: it listed as `2.1.233`, which names
  nothing, and kept every Claude Code process out of the agent roster entirely.
  When the last path component says nothing, the name now comes from the first
  segment above it that does.
- **Every CPU figure was about 42x too low.** `proc_taskinfo` reports CPU time
  in mach absolute time units, not nanoseconds, and the two differ by the
  platform timebase — 125/3 on Apple Silicon, 1/1 on Intel, which is why
  assuming nanoseconds looks fine on one and is badly wrong on the other. A
  three-core busy loop measured as 0.02 cores. Caught by running a known load
  and not believing the output.
- A stopped sampler was reported as a stalled machine. Restarting, reinstalling,
  or quitting the app leaves the same hole in the data that a wedged machine
  does, and the clock test could not tell them apart — so every restart claimed
  the Mac had been unresponsive. Each sample now records which sampler *run*
  wrote it (schema v6).
- `launchctl bootout` returns before the service is actually gone, so
  re-installing raced and failed with a bare "Input/output error". The installer
  waits for the old service to disappear.
- The installer's readiness check counted every row in the database, so it
  reported success from a previous install's data while the current one had
  silently failed to start. It now counts only rows written after it began.
- Process names are read from `argv[0]` rather than the kernel's `p_comm`, which
  reports the interpreter and truncates at 16 characters. Every coding agent
  shipped as a Node script was showing up as `node`, and so was invisible to the
  grouping.
- `proc_pid_rusage` was called with the address of a lone pointer variable, as
  its Swift signature invites, handing the kernel eight bytes to write several
  hundred into. It trapped on the first call; the struct is now allocated by the
  caller, which is what the C API actually asks for.

### Also in this release — the original sampler and menu bar app

- `batteryscoped`, a root LaunchDaemon sampler joining `powermetrics` per-process
  energy impact with IOKit/AppleSmartBattery watts, cycle count, capacity, and
  temperature into a WAL-mode SQLite database, sampled continuously.
- `BatteryScope.app`, a menu-bar-only (`LSUIElement`) SwiftUI app showing current
  draw at a glance and, on click, a drain chart, top-offending processes and
  categories, battery health, and a set of ranked insights (heavy process, heavy
  category, drain-rate trend, sleep drain, high drain rate, battery health,
  browser-vs-terminal, mostly-plugged-in). Onboarding until at least two samples
  exist.
- Process categorization into browser, terminal, devtools, media, communication,
  system, and background, with helper-process merging (e.g. renderer/GPU helpers
  folded into their parent app) for attribution.
- Per-app watt-hour and percentage estimates, apportioning measured battery
  discharge across processes by energy-impact share and labeled as estimates
  throughout the UI, since macOS exposes no per-process wattmeter.
- Drain-rate math that excludes charging periods and sleep gaps rather than
  averaging over them, drawing chart holes instead of misleading zeros.
- `Scripts/install-daemon.sh` / `Scripts/uninstall-daemon.sh` to install and
  remove the LaunchDaemon, its log rotation config, and its data; `--purge`
  deletes the collected database, which is otherwise kept across uninstalls.
- `Scripts/bundle-app.sh` to build and assemble `dist/BatteryScope.app`,
  ad-hoc signed.
- `Scripts/make-icon.swift` and `Resources/AppIcon.icns`, a generated app icon:
  a battery divided into proportional segments, echoing the breakdown the app
  itself shows.
- Log rotation for `/Library/Logs/BatteryScope/daemon.log` via a `newsyslog.d`
  drop-in installed alongside the daemon.
- No external dependencies — pure SwiftPM against the system SQLite and IOKit,
  macOS 14+.
