---
name: mac-health-check
description: Grade a Mac's vitals green, amber, or red in one read-only command, then hand over the right remedy. Use when the machine feels slow, the fan is loud, or something is eating the CPU.
---

# mac-health-check

A quick checkup that turns the Mac's vitals into a green/amber/red dashboard and a remedy plan: measure,
grade, then fix what is not green. It only reads the system. The fixes are separate, deliberate steps the
user approves.

## Do this, in order

### 1. Run the graded check

```bash
bash scripts/health.sh
```

The script measures each vital, grades it against the thresholds, prints a dashboard with colored dots, a
**worst-of overall verdict** (any red makes the machine red), and a NEXT STEPS block listing only what is
not green plus the heaviest apps running. The grading happens in the script, so the dots are deterministic
rather than eyeballed.

It exits 0 on green, 1 on amber, 2 on red, so it composes into other scripts.

For a shareable report, add `--html`. It renders the live results into a styled page in light and dark and
opens it in the browser:

```bash
bash scripts/health.sh --html
bash scripts/health.sh --html ~/Desktop/mac-health.html   # or to a chosen path
```

### 2. Read it back as a table

Present the results as a compact table, not prose. One row per vital, with the dot, the reading, and the
actual cause or remedy in the last column (write “None needed” for greens). Then one short verdict line
under it. The table is the readout, so do not narrate each vital in paragraphs.

| Vital | Status | Reading | Cause / Remedy |
|---|---|---|---|
| Disk | 🟢 | 73% used, 60GB free | None needed |
| Memory | 🟢 | 83% free | None needed |
| Swap | 🟢 | 0MB | None needed |
| CPU load | 🔴 | 237 on 12 cores (19.8×) | Post-reboot Spotlight indexing; settles on its own in 15 to 30 min |
| Thermal | 🟡 | Speed limit 73/100 | Throttling from the indexing burst; lifts when it finishes |
| Processes | 🟢 | Clean, no runaways | None needed |
| Uptime | 🟢 | 0 days (just rebooted) | The reboot is why the burst is running |

**Verdict: 🔴 red now, self-healing.** Wait it out; re-check in about 30 minutes.

Name the actual cause in the remedy column rather than restating the metric. Write “post-reboot Spotlight
indexing”, not “load is 19.8×”. If a flagged vital's cause is not obvious from the heaviest-apps list, dig
once with `ps -Areo %cpu,pid,comm | sort -rn | head -15` before writing the table, so the cause column is
real. Add at most a sentence or two of context after the verdict when the situation needs it, such as a
self-healing post-boot burst against a stuck process.

### 3. Hand over the right remedy, and do not auto-run fixes

Map each non-green vital to its fix and offer to do it. The checkup is read-only by design, so any change
is the user's call.

- **Disk amber or red.** Clear caches and build artifacts, which regenerate. Then triage the largest
  folders and confirm before deleting anything the user cannot rebuild.
- **Memory or swap amber or red.** Name the heaviest apps from the readout, suggest closing the ones not in
  use, and a reboot to clear accumulated swap. More RAM is the only structural fix, and older machines
  cannot add it.
- **CPU load amber or red.** Point at the top process. Let it finish if it is real work, or quit it if it
  is a runaway.
- **Runaway process flagged.** The finding names the process, its PID, its age, and how many cores it is
  burning. Confirm with the user before killing anything, and verify the PID is still that process first,
  so a recycled PID cannot catch something else.
- **Thermal red.** Find the CPU hog, improve airflow, let it cool. Sustained throttling with no load can
  mean dust or a failing fan.
- **Orphaned headless Chrome.** Kill only the headless instances with `pkill -9 -f "headless=new"`. Never
  match on the Chrome name alone, because that pattern also matches the user's real browser and closes
  every tab they had open.
- **High uptime.** A reboot clears swap and compressed memory. It is the cheapest reset available.

### 4. Offer to re-check after a fix

Re-run the script to confirm the dot moved toward green, the same way a disk cleanup is verified by
re-reading free space.

## The grading rubric

Thresholds live in the `THRESHOLDS` block at the top of `scripts/health.sh`, and every one also reads from
the environment, so a single run can be retuned without editing the file. The defaults suit a 16GB machine
with a 233GB disk.

| Vital | Green | Amber | Red |
|---|---|---|---|
| Disk used | up to 80% | 80 to 90% | over 90% |
| Memory free | 40% or more | 20 to 40% | under 20% |
| Swap used | under 1GB | 1 to 4GB | over 4GB |
| CPU load (1-min ÷ cores) | under 0.7× | 0.7 to 1.0× | over 1.0× |
| Thermal (speed limit) | 100 | 50 to 99 | under 50 |
| Process hygiene | clean | memory hog during swap pressure | runaway process, or orphaned headless Chrome |
| Uptime | under 3 days | 3 to 7 days | over 7 days |

Memory free and swap tell one story, so the readout flags the memory remedy if either is not green.

## How the runaway check works

The hygiene row covers three conditions, and the worst one wins.

- **A CPU runaway.** The script takes two process samples three seconds apart and compares cumulative CPU
  time, which gives each process's true current core usage. A process is flagged only when it is burning
  0.8 cores or more right now and has been alive at least 30 minutes. The age gate is what makes this
  usable: it clears every build, render, export, and script, so a two-minute job at full tilt stays clean
  while a browser tab that has held a core for ten hours does not.
- **A memory hog.** A single process holding 15% or more of physical RAM, but only while the swap row is
  already amber or red. Coupling the two prevents flagging a legitimately large process on a healthy
  machine.
- **Orphaned headless Chrome.** A headless instance on the default profile, or a throwaway-profile run
  still alive after ten minutes, which means its parent died. Either can seize the real Chrome's lock and
  stop the browser from launching at all.

System processes with no user remedy are exempt, along with Apple's maintenance daemons, whose remedy is to
wait. `kernel_task` is exempt because high CPU there means it is suppressing heat, so flagging it would
blame the fire extinguisher. User applications and agent sessions are deliberately not exempt: the rate
gate already clears them, and a name allowlist is how the original blind spot in this check survived.

**Known limit.** A bursty process sampled during a burst can produce a false positive. That is accepted
rather than engineered around, because the tool never kills anything, so a false positive costs the reader
one line of text.

## Notes

- **Read-only.** This skill measures and grades. It never deletes, kills, or reboots.
- macOS only. The data volume is `/System/Volumes/Data` on modern macOS, with a fallback to `/`. Thermal
  comes from `pmset -g therm`, which prints nothing when there is no throttling and is treated as green.
- Written for bash 3.2, the version macOS ships.
- A high CPU reading from a live agent or editor session is expected rather than a runaway.
