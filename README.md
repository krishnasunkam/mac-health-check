# mac-health-check

One read-only command that tells you why your Mac feels slow, grades each vital green, amber, or red, and
hands you the fix. It never deletes, kills, or reboots anything.

It ships as a [Claude Code](https://claude.com/claude-code) skill, and the script runs fine on its own if
you just want a shell tool.

```
  macOS HEALTH CHECK   2026-08-08 08:53
  ------------------------------------------------------------
  🟡 Disk             84% used, 36GB free
  🟢 Memory free      64% free
  🟡 Swap used        2786MB
  🟢 CPU load         2.40 on 12 cores (0.20x)
  🟢 Thermal          speed limit 100/100
  🔴 Process hygiene  runaway: Google Chrome Helper (pid 22388) at 0.90 cores for 582 min
  🔴 Uptime           7 days since boot
  ------------------------------------------------------------
  VERDICT: 🔴 RED. Address the flagged items now.

  NEXT STEPS
  - Disk 84% full. Clear caches and build artifacts, then triage your largest folders.
  - Memory tight (64% free, 2786MB swap). Close the heaviest apps below, then reboot to clear swap.
  - Runaway process: Google Chrome Helper (pid 22388) at 0.90 cores for 582 min. Quit it if it is
    not doing work you need. Nothing was killed.
  - Up 7 days. A reboot clears accumulated swap and compressed memory.
```

## Why it exists

A slow Mac is rarely a mystery once you look at the right numbers. The cause is almost always one of
five things. The disk is nearly full. Memory has spilled into swap. The processor has more work than
cores. Something is burning a core in the background. Or the machine is hot and slowing itself to cool
off.

The trouble is that those five readings live in five different tools. Checking them by hand every time is
slow enough that you skip it.

This turns the hunt into one command. Seven vitals, scored, with the one or two things worth fixing named
in the order that matters.

## Install

Standalone, as a shell script:

```bash
git clone https://github.com/krishnasunkam/mac-health-check.git
bash mac-health-check/scripts/health.sh
```

As a Claude Code skill, so you can type `/mac-health-check`:

```bash
git clone https://github.com/krishnasunkam/mac-health-check.git ~/.claude/skills/mac-health-check
```

## Usage

```bash
bash scripts/health.sh                          # the graded dashboard
bash scripts/health.sh --html                   # also render an HTML report and open it
bash scripts/health.sh --html ~/report.html     # write the report to a path you choose
```

The exit code carries the verdict, so the check composes into other scripts: `0` green, `1` amber, `2` red.

## What it measures

| Vital | Green | Amber | Red |
|---|---|---|---|
| Disk used | up to 80% | 80 to 90% | over 90% |
| Memory free | 40% or more | 20 to 40% | under 20% |
| Swap used | under 1GB | 1 to 4GB | over 4GB |
| CPU load (1-min ÷ cores) | under 0.7× | 0.7 to 1.0× | over 1.0× |
| Thermal (speed limit) | 100 | 50 to 99 | under 50 |
| Process hygiene | clean | memory hog during swap pressure | runaway process, or orphaned headless Chrome |
| Uptime | under 3 days | 3 to 7 days | over 7 days |

The overall verdict is the worst of the seven, because a machine is only as fast as its weakest number.

Memory free and swap describe one problem from two angles, so the readout raises the memory remedy when
either is not green.

## The runaway check, and why it is not a CPU percentage

The `%cpu` column on macOS is a decaying average over a process's whole life, so a ten-hour burn and a fresh
spike can print the same number. Instead this takes two process samples three seconds apart and compares
cumulative CPU time, which gives each process's true usage right now.

A process is flagged only when both hold:

- it is burning 0.8 cores or more at this moment, and
- it has been alive at least 30 minutes.

The age gate is what makes the check usable rather than noisy. Every build, render, export, and script
clears it, so a two-minute job at 100% stays green, while a browser tab that has held a core since
breakfast does not.

This check exists because an earlier version missed exactly that case. A Chrome renderer held 90% of a
core for nearly ten hours. It pushed 4.7GB into swap and grew the swap file by half. Through five
consecutive checks the hygiene row still read “clean,” because it only knew how to look for one specific
kind of stray process.

**Exempt from the runaway check:** `kernel_task`, `WindowServer`, `launchd`, `logd`, `configd`, and Apple's
maintenance daemons (`photolibraryd`, `photoanalysisd`, `mediaanalysisd`, `backupd`, `cloudd`, `bird`,
`mds`, `mds_stores`, `mdworker`, `Spotlight`). These either offer the user no action or legitimately run hot
for hours, and their remedy is to wait. `kernel_task` in particular runs hot *because* it is suppressing
heat, so flagging it would blame the fire extinguisher.

Your own applications and agent sessions stay in scope on purpose. The rate gate already clears them,
and a name allowlist is precisely how the original blind spot survived.

## Tuning

Every threshold lives in one labeled block at the top of `scripts/health.sh`, and each also reads from the
environment, so you can retune a single run without editing the file:

```bash
SWAP_RED=8192 UPTIME_RED=14 bash scripts/health.sh
```

A 64GB workstation can hold memory to a tighter bar. A small SSD wants an earlier disk warning. A machine
that runs long compiles on purpose may want `RUNAWAY_AGE` raised well past 30 minutes.

## Known limits, stated plainly

- **macOS only.** It reads `sysctl`, `memory_pressure`, `pmset`, `df`, `ps`, and `uptime` in their BSD forms.
- **Tested on Intel.** Developed and verified on a 2019 6-core i7 running macOS 15. Apple Silicon is
  untested. `pmset -g therm` prints nothing on M-series machines, which the script treats as green, so that
  path degrades safely rather than falsely. Reports welcome.
- **A bursty process sampled mid-burst can produce a false positive.** This is accepted rather than
  engineered around, because the tool never kills anything, so the cost of a false positive is one extra
  line of text.
- **`memory_pressure` needs no privileges, but fan speed does.** If you want RPM and die temperature to go
  with this, run `sudo powermetrics --samplers smc -n 1` yourself.

## Read-only, by design

The check measures and grades. It does not delete a file, end a process, or restart the machine. Every
remedy is a separate step you take. That boundary is deliberate, because a check you can run without
thinking about consequences is a check you will actually run.

## License

MIT. See [LICENSE](LICENSE).
