#!/usr/bin/env bash
# mac-health-check: measure the Mac's vitals, grade each green/amber/red, print a
# worst-of verdict and terse remedies. Read-only: measures, never changes anything.
# macOS only. Thresholds are tuned in the THRESHOLDS block; edit there to retune.
#
# Usage:
#   health.sh            print the graded dashboard to the terminal
#   health.sh --html     also render an HTML report and open it in the browser
#   health.sh --html /path/to/report.html   write the report to a chosen path
#
# Written for bash 3.2, the version macOS ships. No associative arrays.
set -uo pipefail

# ---- THRESHOLDS (edit to retune) -----------------------------------------
DISK_AMBER=${DISK_AMBER:-80}   DISK_RED=${DISK_RED:-90}          # % of the data volume used
MEMFREE_AMBER=${MEMFREE_AMBER:-40} MEMFREE_RED=${MEMFREE_RED:-20}      # % memory free (lower is worse)
SWAP_AMBER=${SWAP_AMBER:-1024}  SWAP_RED=${SWAP_RED:-4096}       # swap used, MB
LOAD_AMBER=${LOAD_AMBER:-0.7}   LOAD_RED=${LOAD_RED:-1.0}        # 1-min load / core count
THERM_AMBER=${THERM_AMBER:-99}   THERM_RED=${THERM_RED:-50}        # CPU speed limit (100 = no throttle)
UPTIME_AMBER=${UPTIME_AMBER:-3}   UPTIME_RED=${UPTIME_RED:-7}        # days since boot (swap churn proxy)
RUNAWAY_CORES=${RUNAWAY_CORES:-0.8}                    # cores a process must be burning right now
RUNAWAY_AGE=${RUNAWAY_AGE:-1800}                     # seconds alive before that burn counts
MEMHOG_PCT=${MEMHOG_PCT:-15}                        # % of physical RAM for a single-process flag
SAMPLE_SECS=${SAMPLE_SECS:-3}                        # gap between the two CPU samples
# --------------------------------------------------------------------------

# ---- args ----
MODE="term"; OUTPATH=""
while [ $# -gt 0 ]; do
  case "$1" in
    --html) MODE="html";;
    *) OUTPATH="$1";;
  esac
  shift
done

WORST=0   # 0 green, 1 amber, 2 red
grade_lo() { awk -v v="$1" -v a="$2" -v r="$3" 'BEGIN{ if(v>=r)print 2; else if(v>=a)print 1; else print 0 }'; }
grade_hi() { awk -v v="$1" -v a="$2" -v r="$3" 'BEGIN{ if(v<=r)print 2; else if(v<=a)print 1; else print 0 }'; }
bump() { [ "$1" -gt "$WORST" ] && WORST=$1; return 0; }

NAMES=(); VALUES=(); GRADES=(); FINDINGS=()
row() { NAMES+=("$1"); VALUES+=("$2"); GRADES+=("$3"); }
finding() { FINDINGS+=("$1"); }

# Processes with no user remedy, plus Apple's maintenance daemons, whose remedy
# is to wait. kernel_task is exempt because high CPU there means it is
# suppressing heat, so flagging it would blame the fire extinguisher. User apps
# and agent sessions are deliberately NOT exempt: the rate gate already clears
# them, and a name allowlist is how the original blind spot in this check
# survived for months.
is_exempt() {
  case "$1" in
    kernel_task|WindowServer|launchd|logd|configd) return 0;;
    photolibraryd|photoanalysisd|mediaanalysisd|backupd|cloudd|bird) return 0;;
    mds|mds_stores|mdworker|mdworker_shared|mdsync|Spotlight) return 0;;
    *) return 1;;
  esac
}

# Convert a ps time or etime field to seconds. Formats seen in the wild:
# SS, SS.CC, MM:SS.CC, HH:MM:SS, DD-HH:MM:SS.
ps_seconds() {
  printf '%s' "$1" | awk '{
    d = 0; s = $0
    if (s ~ /-/) { split(s, r, "-"); d = r[1] + 0; s = r[2] }
    n = split(s, a, ":")
    if (n == 3)      print d*86400 + a[1]*3600 + a[2]*60 + a[3]
    else if (n == 2) print d*86400 + a[1]*60 + a[2]
    else             print d*86400 + a[1]
  }'
}

# ---- the test seam ----------------------------------------------------------
# Sourcing with MHC_LIB=1 exposes the graders and classifiers WITHOUT measuring
# this machine, so the pure logic can be tested against fixtures. The script
# measures and grades in one pass by design, and this is the smallest seam that
# makes it testable: everything above is pure, everything below touches the
# system. `return` is only valid in a sourced file, which is exactly the case
# this guard serves.
if [ "${MHC_LIB:-0}" = "1" ]; then
  return 0 2>/dev/null || exit 0
fi
# -----------------------------------------------------------------------------

# ===== MEASURE =====
DISK_LINE=$(df -k /System/Volumes/Data 2>/dev/null | tail -1)
[ -z "$DISK_LINE" ] && DISK_LINE=$(df -k / | tail -1)
DISK_PCT=$(echo "$DISK_LINE" | awk '{gsub("%","",$5); print $5}')
DISK_FREE_GB=$(echo "$DISK_LINE" | awk '{printf "%.0f", $4/1048576}')
g=$(grade_lo "$DISK_PCT" "$DISK_AMBER" "$DISK_RED"); bump "$g"
row "Disk" "${DISK_PCT}% used, ${DISK_FREE_GB}GB free" "$g"
[ "$g" -ge 1 ] && finding "Disk ${DISK_PCT}% full. Clear caches and build artifacts, then triage your largest folders."

MEMFREE=$(memory_pressure 2>/dev/null | awk -F': ' '/free percentage/{gsub("%","",$2); print $2+0}')
[ -z "$MEMFREE" ] && MEMFREE=100
g=$(grade_hi "$MEMFREE" "$MEMFREE_AMBER" "$MEMFREE_RED"); bump "$g"; MEM_G=$g
row "Memory free" "${MEMFREE}% free" "$g"

SWAP_USED=$(sysctl -n vm.swapusage | awk '{for(i=1;i<=NF;i++) if($i=="used"){v=$(i+2); u=v; sub(/[0-9.].*/,"",u); gsub(/[A-Za-z]/,"",v); if(u=="G")v=v*1024; printf "%.0f", v}}')
[ -z "$SWAP_USED" ] && SWAP_USED=0
g=$(grade_lo "$SWAP_USED" "$SWAP_AMBER" "$SWAP_RED"); bump "$g"; SWAP_G=$g
row "Swap used" "${SWAP_USED}MB" "$g"
if [ "$MEM_G" -ge 1 ] || [ "$g" -ge 1 ]; then
  finding "Memory tight (${MEMFREE}% free, ${SWAP_USED}MB swap). Close the heaviest apps below, then reboot to clear swap."
fi

NCPU=$(sysctl -n hw.ncpu)
LOAD1=$(sysctl -n vm.loadavg | awk '{print $2}')
LOAD_RATIO=$(awk -v l="$LOAD1" -v n="$NCPU" 'BEGIN{printf "%.2f", l/n}')
g=$(grade_lo "$LOAD_RATIO" "$LOAD_AMBER" "$LOAD_RED"); bump "$g"
row "CPU load" "${LOAD1} on ${NCPU} cores (${LOAD_RATIO}x)" "$g"
[ "$g" -ge 1 ] && finding "CPU busy (${LOAD_RATIO}x cores). See the top process below; let it finish or quit it."

THERM=$(pmset -g therm 2>/dev/null | awk -F'= ' '/Speed_Limit/{print $2+0}')
[ -z "$THERM" ] && THERM=100
g=$(grade_hi "$THERM" "$THERM_AMBER" "$THERM_RED"); bump "$g"
row "Thermal" "speed limit ${THERM}/100" "$g"
[ "$g" -ge 1 ] && finding "Thermal throttling (CPU at ${THERM}%). Find the CPU hog, improve airflow, let it cool."

# ===== PROCESS HYGIENE =====
# Three conditions share this row: orphaned headless Chrome, a CPU runaway, and a
# single process holding a large share of RAM while swap is already under pressure.

# --- (1) orphaned headless Chrome ---
# A live, sandboxed render from a parallel session is not an orphan. Flag a
# headless Chrome only when it runs on the DEFAULT profile (it can seize the
# real Chrome's SingletonLock at any age) or when a throwaway-profile run has
# outlived any legitimate render (still alive after 10 minutes = parent died).
# ps, not pgrep -f: pgrep matches other sessions' bash wrappers whose script
# text mentions headless, and truncates arguments, so it miscounts both ways.
ORPHAN=0; LIVEHL=0
while read -r pid et rest; do
  [ -z "$pid" ] && continue
  # only the real Chrome binary; a bash wrapper QUOTING the path is not Chrome
  case "$rest" in
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"*) ;;
    *) continue ;;
  esac
  etsec=$(printf '%s' "$et" | awk -F'[:-]' \
    '{if(NF==4) print $1*86400+$2*3600+$3*60+$4; else if(NF==3) print $1*3600+$2*60+$3; else if(NF==2) print $1*60+$2; else print 0}')
  if ! printf '%s' "$rest" | grep -q -- "--user-data-dir="; then
    ORPHAN=$((ORPHAN+1))
  elif [ "${etsec:-0}" -gt 600 ]; then
    ORPHAN=$((ORPHAN+1))
  else
    LIVEHL=$((LIVEHL+1))
  fi
done < <(ps -Axo pid=,etime=,command= | grep -F "Chrome.app/Contents/MacOS/Google Chrome" \
         | grep -F -- "--headless=new" | grep -v "Helpers/")

# --- (2) CPU runaway ---
# Two samples SAMPLE_SECS apart give the process's TRUE current core usage. The
# %cpu column cannot do this: on macOS it is a decaying lifetime average, so a
# ten-hour burn and a fresh spike can print the same number.
#
# A process is a runaway only if it is burning cores NOW *and* has been alive
# long enough that no ordinary job explains it. The age gate is what carries the
# design: it clears every build, render, export, and script, and it is why a
# two-minute script at full tilt stays clean while a ten-hour browser tab does not.
#
SNAP1=$(mktemp) || SNAP1=""
SNAP2=$(mktemp) || SNAP2=""
BURNERS=""
if [ -n "$SNAP1" ] && [ -n "$SNAP2" ]; then
  ps -Axo pid=,time=,etime=,comm= > "$SNAP1" 2>/dev/null
  T0=$(date +%s)
  sleep "$SAMPLE_SECS"
  ps -Axo pid=,time=,etime=,comm= > "$SNAP2" 2>/dev/null
  T1=$(date +%s)
  DT=$((T1 - T0)); [ "$DT" -lt 1 ] && DT=1
  BURNERS=$(awk -v dt="$DT" -v mincores="$RUNAWAY_CORES" -v minage="$RUNAWAY_AGE" '
    # ps time formats: SS.CC, MM:SS.CC, HH:MM:SS, DD-HH:MM:SS
    function tosec(s,   n,a,r,d) {
      d = 0
      if (s ~ /-/) { split(s, r, "-"); d = r[1] + 0; s = r[2] }
      n = split(s, a, ":")
      if (n == 3) return d*86400 + a[1]*3600 + a[2]*60 + a[3]
      if (n == 2) return d*86400 + a[1]*60 + a[2]
      return d*86400 + a[1]
    }
    FNR == NR { first[$1] = tosec($2); next }
    {
      pid = $1
      if (!(pid in first)) next          # started after sample one
      cores = (tosec($2) - first[pid]) / dt
      age   = tosec($3)
      if (cores < mincores || age < minage) next
      comm = $4; for (i = 5; i <= NF; i++) comm = comm " " $i
      printf "%s\t%.2f\t%d\t%s\n", pid, cores, age, comm
    }' "$SNAP1" "$SNAP2")
fi
rm -f "$SNAP1" "$SNAP2" 2>/dev/null

RUNAWAY=0; RUNAWAY_DESC=""; MAINT_DESC=""
if [ -n "$BURNERS" ]; then
  while IFS="$(printf '\t')" read -r bpid bcores bage bcomm; do
    [ -z "${bpid:-}" ] && continue
    bbase=$(basename "$bcomm")
    if is_exempt "$bbase"; then
      [ -z "$MAINT_DESC" ] && MAINT_DESC="$bbase"
      continue
    fi
    RUNAWAY=$((RUNAWAY+1))
    if [ -z "$RUNAWAY_DESC" ]; then
      RUNAWAY_DESC=$(awk -v b="$bbase" -v p="$bpid" -v c="$bcores" -v a="$bage" \
        'BEGIN{printf "%s (pid %s) at %.2f cores for %d min", b, p, c, a/60}')
    fi
  done <<EOF
$BURNERS
EOF
fi

# --- (3) single-process memory hog, only while swap is already under pressure ---
RAM_MB=$(awk -v b="$(sysctl -n hw.memsize 2>/dev/null || echo 0)" 'BEGIN{printf "%.0f", b/1048576}')
MEMHOG_LIMIT=$(awk -v r="$RAM_MB" -v p="$MEMHOG_PCT" 'BEGIN{printf "%.0f", r*p/100}')
HOG_LINE=$(ps -Axo rss=,pid=,comm= 2>/dev/null | sort -rn | head -1)
HOG_MB=$(echo "$HOG_LINE" | awk '{printf "%.0f", $1/1024}')
[ -z "$HOG_MB" ] && HOG_MB=0
MEMHOG=0; MEMHOG_DESC=""
if [ "$SWAP_G" -ge 1 ] && [ "${HOG_MB:-0}" -ge "${MEMHOG_LIMIT:-999999}" ]; then
  MEMHOG=1
  MEMHOG_DESC="$(basename "$(echo "$HOG_LINE" | awk '{$1="";$2="";sub(/^ +/,"");print}')") (pid $(echo "$HOG_LINE" | awk '{print $2}')) holding ${HOG_MB}MB"
fi

# --- grade the row: worst condition wins ---
if [ "$ORPHAN" -gt 0 ]; then
  bump 2; row "Process hygiene" "${ORPHAN} orphaned headless Chrome" 2
  finding "Orphaned headless Chrome (${ORPHAN}) can lock your real Chrome. Kill only the headless ones: pkill -9 -f 'headless=new'"
elif [ "$RUNAWAY" -gt 0 ]; then
  bump 2; row "Process hygiene" "runaway: ${RUNAWAY_DESC}" 2
  finding "Runaway process: ${RUNAWAY_DESC}. Quit it if it is not doing work you need. Nothing was killed."
elif [ "$MEMHOG" -gt 0 ]; then
  bump 1; row "Process hygiene" "memory hog: ${MEMHOG_DESC}" 1
  finding "One process holds ${HOG_MB}MB (over ${MEMHOG_PCT}% of RAM) while swap is under pressure: ${MEMHOG_DESC}. Close it if you can."
elif [ -n "$MAINT_DESC" ]; then
  row "Process hygiene" "clean (${MAINT_DESC} running maintenance)" 0
elif [ "$LIVEHL" -gt 0 ]; then
  row "Process hygiene" "clean (${LIVEHL} live sandboxed render)" 0
else
  row "Process hygiene" "clean" 0
fi

UPDAYS=$(uptime | awk -F'up ' '{print $2}' | awk -F'[ ,]+day' '{if($0 ~ /day/) print $1; else print 0}')
[ -z "$UPDAYS" ] && UPDAYS=0
g=$(grade_lo "$UPDAYS" "$UPTIME_AMBER" "$UPTIME_RED"); bump "$g"
row "Uptime" "${UPDAYS} days since boot" "$g"
[ "$g" -ge 1 ] && finding "Up ${UPDAYS} days. A reboot clears accumulated swap and compressed memory."

APPS=$(ps -Ao pmem,pcpu,comm -m | head -6)

case "$WORST" in
  0) VERDICT_WORD="GREEN";  VERDICT_CLS="green"; VERDICT_MSG="Healthy. Nothing to do.";;
  1) VERDICT_WORD="AMBER";  VERDICT_CLS="amber"; VERDICT_MSG="Usable. Fix the flagged items below.";;
  2) VERDICT_WORD="RED";    VERDICT_CLS="red";   VERDICT_MSG="Address the flagged items now.";;
esac

# ===== TERMINAL RENDERER =====
render_term() {
  local GREEN="🟢" AMBER="🟡" RED="🔴"
  dot(){ case "$1" in 0) printf '%s' "$GREEN";; 1) printf '%s' "$AMBER";; 2) printf '%s' "$RED";; esac; }
  printf '\n  macOS HEALTH CHECK   %s\n' "$(date '+%Y-%m-%d %H:%M')"
  printf '  %s\n' "------------------------------------------------------------"
  local i=0
  while [ $i -lt ${#NAMES[@]} ]; do
    printf '  %s %-16s %s\n' "$(dot ${GRADES[$i]})" "${NAMES[$i]}" "${VALUES[$i]}"
    i=$((i+1))
  done
  printf '  %s\n' "------------------------------------------------------------"
  case "$WORST" in 0) printf '  VERDICT: %s ' "$GREEN";; 1) printf '  VERDICT: %s ' "$AMBER";; 2) printf '  VERDICT: %s ' "$RED";; esac
  printf '%s. %s\n' "$VERDICT_WORD" "$VERDICT_MSG"
  if [ ${#FINDINGS[@]} -gt 0 ]; then
    printf '\n  NEXT STEPS\n'
    for f in "${FINDINGS[@]}"; do printf '  - %s\n' "$f"; done
    printf '\n  Heaviest apps right now:\n'; echo "$APPS" | sed 's/^/    /'
  fi
  printf '\n  Read-only check. Nothing was changed.\n\n'
}

# ===== HTML RENDERER =====
# System fonts only. A local diagnostic should not make a network request to
# render, so there is no webfont CDN here.
render_html() {
  [ -z "$OUTPATH" ] && OUTPATH="${TMPDIR:-/tmp}/mac-health-$(date +%Y-%m-%d-%H%M%S).html"
  local rows="" i=0 cls word
  while [ $i -lt ${#NAMES[@]} ]; do
    case "${GRADES[$i]}" in 0) cls=green; word=Healthy;; 1) cls=amber; word=Watch;; 2) cls=red; word="Fix now";; esac
    rows="$rows<tr><td class=\"dc\"><span class=\"dot d-$cls\"></span></td><td class=\"vn\">${NAMES[$i]}</td><td class=\"vv\">${VALUES[$i]}</td><td class=\"bandcell\"><span class=\"band b-$cls\">$word</span></td></tr>"
    i=$((i+1))
  done
  local steps=""
  if [ ${#FINDINGS[@]} -gt 0 ]; then
    for f in "${FINDINGS[@]}"; do steps="$steps<li>$f</li>"; done
  else
    steps="<li>Every vital is green. Nothing to fix.</li>"
  fi
  local apps_html; apps_html=$(echo "$APPS" | sed 's/&/\&amp;/g; s/</\&lt;/g')
  local stamp; stamp=$(date '+%B %-d, %Y at %-I:%M %p')

  cat > "$OUTPATH" <<HTML
<!DOCTYPE html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Mac health check: ${VERDICT_WORD}</title>
<style>
:root{--paper:#FBF8F4;--card:#FFFFFF;--ink:#2A2622;--ink-soft:#5C544B;--ink-faint:#8B8276;--line:#E7DFD4;--accent:#155E54;
--green:#2E7D5B;--amber:#C98A2B;--red:#C0492F;--green-bg:#E7F1EA;--amber-bg:#F6ECD9;--red-bg:#F6E3DC;
--shadow:0 1px 2px rgba(42,38,34,.04),0 8px 28px rgba(42,38,34,.06);--radius:18px;
--sans:-apple-system,BlinkMacSystemFont,"Helvetica Neue",system-ui,sans-serif;
--serif:"Iowan Old Style","Palatino Linotype",Palatino,Georgia,serif;
--mono:ui-monospace,SFMono-Regular,Menlo,Monaco,monospace}
@media (prefers-color-scheme:dark){:root{--paper:#16140F;--card:#211D17;--ink:#F1EBE0;--ink-soft:#BCB3A4;--ink-faint:#8A8174;
--line:#332D24;--accent:#5FC9B6;--green:#6FC295;--amber:#E0B05C;--red:#E08566;--green-bg:#1C2C23;--amber-bg:#2C2516;--red-bg:#2C1C16;
--shadow:0 1px 2px rgba(0,0,0,.3),0 10px 30px rgba(0,0,0,.4)}}
*{box-sizing:border-box}
body{margin:0;background:var(--paper);color:var(--ink);font-family:var(--sans);font-size:17px;line-height:1.6;-webkit-font-smoothing:antialiased}
.wrap{max-width:640px;margin:0 auto;padding:0 26px}
.kicker{font-family:var(--mono);font-size:12px;font-weight:600;letter-spacing:.16em;text-transform:uppercase;color:var(--accent)}
header{padding:64px 0 30px}
h1{font-family:var(--serif);font-weight:600;font-size:clamp(2.4rem,6vw,3.2rem);line-height:1.05;letter-spacing:-.02em;margin:.5rem 0 0}
.stamp{color:var(--ink-faint);font-size:.9rem;margin-top:.6rem}
.verdict{display:flex;align-items:center;gap:14px;margin:26px 0 0;padding:20px 22px;border-radius:var(--radius);box-shadow:var(--shadow);border:1px solid var(--line)}
.verdict.green{background:var(--green-bg)} .verdict.amber{background:var(--amber-bg)} .verdict.red{background:var(--red-bg)}
.verdict .vdot{width:18px;height:18px;border-radius:50%;flex:none}
.verdict.green .vdot{background:var(--green)} .verdict.amber .vdot{background:var(--amber)} .verdict.red .vdot{background:var(--red)}
.verdict b{font-size:1.15rem} .verdict.green b{color:var(--green)} .verdict.amber b{color:var(--amber)} .verdict.red b{color:var(--red)}
.verdict span{color:var(--ink-soft)}
section{padding:34px 0;border-top:1px solid var(--line)}
h2{font-family:var(--serif);font-weight:600;font-size:1.5rem;margin:.3rem 0 1rem;letter-spacing:-.01em}
.card{background:var(--card);border:1px solid var(--line);border-radius:var(--radius);box-shadow:var(--shadow);overflow-x:auto}
table{width:100%;border-collapse:collapse;font-size:.97rem}
td{padding:14px 16px;border-bottom:1px solid var(--line);vertical-align:middle}
tr:last-child td{border-bottom:none}
.dc{width:34px} .dot{width:13px;height:13px;border-radius:50%;display:inline-block}
.d-green{background:var(--green)} .d-amber{background:var(--amber)} .d-red{background:var(--red)}
.vn{font-weight:600;width:32%} .vv{color:var(--ink-soft);font-family:var(--mono);font-size:.86rem}
.bandcell{text-align:right;white-space:nowrap} .band{display:inline-block;padding:.2rem .65rem;border-radius:999px;font-size:.8rem;font-weight:600}
.b-green{background:var(--green-bg);color:var(--green)} .b-amber{background:var(--amber-bg);color:var(--amber)} .b-red{background:var(--red-bg);color:var(--red)}
ul.steps{list-style:none;margin:0;padding:0}
ul.steps li{padding:14px 0;border-bottom:1px solid var(--line);color:var(--ink)}
ul.steps li:last-child{border-bottom:none}
pre.apps{background:var(--card);border:1px solid var(--line);border-radius:14px;padding:16px 18px;font-family:var(--mono);font-size:.82rem;line-height:1.7;color:var(--ink-soft);overflow-x:auto;margin:0}
footer{padding:30px 0 64px;color:var(--ink-faint);font-size:.85rem}
footer .kicker{color:var(--ink-faint)}
</style></head><body>
<header><div class="wrap">
<div class="kicker">Mac health check</div>
<h1>System checkup</h1>
<div class="stamp">${stamp}</div>
<div class="verdict ${VERDICT_CLS}"><span class="vdot"></span><div><b>${VERDICT_WORD}</b> &nbsp;<span>${VERDICT_MSG}</span></div></div>
</div></header>
<section><div class="wrap">
<div class="kicker">The vitals</div><h2>Seven readings, graded</h2>
<div class="card"><table><tbody>${rows}</tbody></table></div>
</div></section>
<section><div class="wrap">
<div class="kicker">Next steps</div><h2>What to do</h2>
<ul class="steps">${steps}</ul>
</div></section>
<section><div class="wrap">
<div class="kicker">Heaviest apps right now</div><h2>What is using the machine</h2>
<pre class="apps">${apps_html}</pre>
</div></section>
<footer><div class="wrap"><div class="kicker">Read-only check. Nothing was changed. macOS only.</div></div></footer>
</body></html>
HTML

  echo "Report written: $OUTPATH"
  if command -v open >/dev/null 2>&1; then open "$OUTPATH" && echo "Opened in your browser."; fi
}

# ===== DISPATCH =====
render_term
[ "$MODE" = "html" ] && render_html

# Exit code carries the verdict so the check composes into other scripts:
# 0 green, 1 amber, 2 red.
exit "$WORST"
