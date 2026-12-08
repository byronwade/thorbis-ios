#!/usr/bin/env bash
# Try to start the simulator's keyboard processes before the first UI test (BYR-1843), and say
# whether that took and how long they needed.
#
#   scripts/ci-keyboard-warm.sh <simulator id> <cpu-load dir> [skip <reason>]
#
# Why: the first keyboard on a fresh simulator starts the keyboard daemon (kbd) and the keyboard's
# UI process (InputUI) on demand, and on loaded runners both took 26.5 s and 31.4 s from spawn to
# running (9.5 s on a run that passed). The first test that types paid for it: its first word came
# 20 to 41 s late, past its 20 s wait, three times on the iPad. Once started, both stayed up for the
# rest of the shard (one launchctl dump showed runs = 1). This tries to move their first start into
# the warm step.
#
# How: the warm step calls it last, after its warm launches. It launches the app once more on the
# design preview's sign-up screen (--paper-preview --paper-preview-screen onboard-signup), which
# focuses its name field on its own, so the keyboard should come up as it does in a test. Nothing
# here has shown that it does outside XCTest; the line says whether it did. It then reads the host's
# process list (`ps`; the simulator's processes run on the host) every 5 s for up to 120 s, until a
# process named exactly kbd and one named exactly InputUI both run as children of the one
# launchd_sim (assumed, not yet seen on a runner; if their parent is another process, the line
# says no, and its "kbd rows elsewhere <n>" shows it). Then it stops the app, waits 3 s and reads
# the list once more. Then it writes one line:
#   SETTING keyboard-warm: started yes|no|not known (kbd <s> s, InputUI <s> s; <reason>)
# to <cpu-load dir>/treatment.txt (the CPU load table repeats it in its budget block), to the job
# log and to the step summary. <s> is the process's elapsed time (etime) at the first list that
# showed it under its own name: spawn to first seen by name, not launchd's "running". "-" when it
# was not seen, was already running, or its etime could not be read.
# yes: the last list exited 0, has exactly one launchd_sim, and both run under it.
# no: skip mode or no simulator id (nothing was run); or the last list read fine and one of the two
# is not there, unless the launch was stopped by its alarm. A "no" after a launch adds "kbd rows
# elsewhere <n>": the most rows named exactly kbd with a parent other than the one launchd_sim in
# any one list read; more than 0 means the parent assumption may be wrong.
# not known: anything else, for example a list stopped by its alarm or one whose result file could
# not be read, no launchd_sim or more than one, a launch stopped by its alarm (it may still
# finish), or the script cut at its limit. Output it cannot read never counts as yes: every read
# starts from "-", so a failed read never keeps an earlier list's values.
# Each list is printed as its row count and only its launchd_sim, kbd, InputUI and xpcproxy_sim
# rows (any parent), so the log shows a kbd row even when its parent is not launchd_sim.
#
# It never fails the job and runs no test. Every command runs under its own alarm (and is killed
# 2 s after it, if it is still there), with its text, stdout, stderr, exit status and seconds
# printed; command output goes to a scratch directory that is removed at the end. The whole script
# runs under a 240 s limit: past it, it gets SIGALRM, and its process group is killed if it has not
# ended 20 s later; a run cut short that way reads "not known". The script always exits 0.
#
# Test-only settings: THORBIS_SETTING_ALARM_CAP caps each alarm; THORBIS_SETTING_PAUSE sets each
# pause; THORBIS_SETTING_WINDOW sets the 120 s poll window; THORBIS_SETTING_POLLS ends the poll
# after that many polls (at least one is made; unset, there is no such count); THORBIS_SETTING_LIMIT
# and THORBIS_SETTING_GRACE set the 240 s limit and the 20 s after it. Each is ignored unless it is
# a plain number.
set -u

sim=${1:-}
cpu_load=${2:-}
mode=${3:-}
skip_reason=${4:-}
name=keyboard-warm
bundle=com.thorbis.field
limit=240
grace=20
window=120
if [[ "${THORBIS_SETTING_LIMIT:-}" =~ ^[0-9]+$ ]]; then limit=$THORBIS_SETTING_LIMIT; fi
if [[ "${THORBIS_SETTING_GRACE:-}" =~ ^[0-9]+$ ]]; then grace=$THORBIS_SETTING_GRACE; fi
if [[ "${THORBIS_SETTING_WINDOW:-}" =~ ^[0-9]+$ ]]; then window=$THORBIS_SETTING_WINDOW; fi
poll_cap=
if [[ "${THORBIS_SETTING_POLLS:-}" =~ ^[0-9]+$ ]]; then poll_cap=$THORBIS_SETTING_POLLS; fi

if [[ -z "$cpu_load" ]]; then
  echo "usage: ci-keyboard-warm.sh <simulator id> <cpu-load dir> [skip <reason>]"
  exit 0
fi
if ! mkdir -p "$cpu_load"; then
  echo "::warning::Keyboard warm-up: $cpu_load could not be made, so no line can be kept. The job goes on."
fi
treatment="$cpu_load/treatment.txt"

# Add a line to a file; a failed write is printed with its status.
append() { # <file> <line>
  local status
  printf '%s\n' "$2" >>"$1"
  status=$?
  ((status == 0)) || echo "Keyboard warm-up: could not write $1 (exit $status)"
}

due=
verdict() { # <yes|no|not known> <kbd seconds> <InputUI seconds> <reason>
  local head="SETTING $name: started $1 (kbd $2 s, InputUI $3 s; " line
  # The reason is cut so the line keeps to 200 characters.
  line="$head${4:0:$((199 - ${#head}))})"
  due=
  echo "$line"
  append "$treatment" "$line"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then append "$GITHUB_STEP_SUMMARY" "- $line"; fi
  case "$1" in
    yes) echo "::notice::The keyboard processes ran at the warm-up's last process list ($4). The tests run as planned." ;;
    no) echo "::warning::The keyboard processes were not seen running after the warm-up ($4). The tests run as planned." ;;
    *) echo "::warning::Whether the keyboard processes ran after the warm-up is not known ($4). The tests run as planned." ;;
  esac
}

# Skip mode runs nothing; it only writes the line, so every shard has one.
if [[ "$mode" == skip ]]; then
  reason=${skip_reason:0:80}
  reason=${reason//[!A-Za-z0-9 _.,:-]/?}
  verdict no - - "skipped: ${reason:-no reason given}; nothing was run"
  exit 0
fi
if [[ -n "$mode" ]]; then
  echo "::warning::Keyboard warm-up: the third argument '${mode:0:40}' is not 'skip'; it is ignored."
fi

# The outer limit: the script runs again under a perl parent in its own process group. The parent
# sends SIGALRM at the limit and SIGKILL to the whole group if the script has not ended after the
# grace, then removes the scratch directory. If the script wrote no line, the parent writes the
# "not known" one.
# shellcheck disable=SC2016 # perl code, expanded by perl
watchdog='
  use POSIX ();
  use File::Path ();
  my ($limit, $grace, $file, $prefix, $line, $scratch, @cmd) = @ARGV;
  my $pid = fork;
  if (!defined $pid) { print "Keyboard warm-up: cannot fork: $!\n"; exit 0 }
  if ($pid == 0) {
    setpgrp(0, 0);
    exec { $cmd[0] } @cmd or do { print STDERR "cannot run $cmd[0]: $!\n"; POSIX::_exit(127) };
  }
  my $status = 0;
  my $wait = sub {
    my $seconds = shift; my $got = 0;
    eval { local $SIG{ALRM} = sub { die "alarm\n" }; alarm $seconds; waitpid($pid, 0); $status = $?; $got = 1; alarm 0 };
    alarm 0; return $got;
  };
  my $late = 0;
  if (!$wait->($limit)) {
    $late = 1;
    print "Keyboard warm-up: the script ran past its $limit s limit; SIGALRM to it\n";
    kill "ALRM", $pid;
    if (!$wait->($grace)) {
      print "Keyboard warm-up: still running $grace s later; SIGKILL to its process group\n";
      kill "KILL", -$pid; waitpid($pid, 0);
    }
  }
  File::Path::rmtree($scratch) if -d $scratch;
  my $have = 0;
  if (open(my $in, "<", $file)) { while (<$in>) { $have = 1 if index($_, $prefix) == 0 } close $in }
  exit 0 if $have;
  my $why = $late ? "stopped at its $limit s limit" : "the script ended with status " . ($status >> 8) . " and wrote no line";
  my $text = "$line $why)";
  print "$text\n::warning::Whether the keyboard processes ran after the warm-up is not known ($why). The tests run as planned.\n";
  for my $path ($file, $ENV{GITHUB_STEP_SUMMARY} // "") {
    next if $path eq "";
    my $lead = $path eq $file ? "" : "- ";
    if (open(my $out, ">>", $path)) { print $out $lead, $text, "\n"; close $out }
    else { print "Keyboard warm-up: could not write $path: $!\n" }
  }
  exit 0;
'
if [[ -z "${THORBIS_KEYBOARD_WARM_WATCHED:-}" ]]; then
  scratch="${TMPDIR:-/tmp}/ci-keyboard-warm.$$.$RANDOM"
  THORBIS_KEYBOARD_WARM_WATCHED=$scratch perl -e "$watchdog" "$limit" "$grace" "$treatment" "SETTING $name:" \
    "SETTING $name: started not known (kbd - s, InputUI - s;" "$scratch" bash "$0" "$@"
  echo "ci-keyboard-warm.sh: done (perl exit $?); this never fails the step"
  exit 0
fi

tmp=
launched=no
stopped=no
rc=0
# shellcheck disable=SC2317,SC2329 # run by the traps below
on_exit() {
  local status=$1
  trap '' ALRM TERM INT
  if [[ -n "$due" ]]; then verdict "not known" - - "the script ended with status $status before its verdict"; fi
  # A run cut short must not leave the app it launched running.
  if [[ "$launched" == yes && "$stopped" == no && -n "$tmp" ]]; then
    stopped=yes
    run stop-late 10 xcrun simctl terminate "$sim" "$bundle"
  fi
  if [[ -n "$tmp" ]]; then rm -rf "$tmp"; fi
  echo "ci-keyboard-warm.sh: ended with status $status"
  exit 0
}
trap 'on_exit $?' EXIT
trap 'echo "Keyboard warm-up: got SIGALRM (its $limit s limit)"; exit 142' ALRM
trap 'echo "Keyboard warm-up: got SIGTERM"; exit 143' TERM
trap 'echo "Keyboard warm-up: got SIGINT"; exit 130' INT

# Each command's stdout and stderr go to files here, never to a pipe a helper could hold open.
# The outer perl parent named it, and removes it if the script is killed.
tmp=$THORBIS_KEYBOARD_WARM_WATCHED
if ! mkdir -m 700 "$tmp"; then
  echo "::warning::Keyboard warm-up: no scratch directory ($tmp), so no command's output can be read."
  tmp=
fi

# Run one command under its own alarm, never through a shell. Sets $rc (142: its alarm).
# shellcheck disable=SC2016 # perl code, expanded by perl
bounded='
  use POSIX ();
  my ($limit, @cmd) = @ARGV;
  my $pid = fork;
  if (!defined $pid) { print STDERR "cannot fork: $!\n"; exit 126 }
  if ($pid == 0) { exec { $cmd[0] } @cmd or do { print STDERR "cannot run $cmd[0]: $!\n"; POSIX::_exit(127) } }
  my $status; my $done = 0;
  eval { local $SIG{ALRM} = sub { die "alarm\n" }; alarm $limit; waitpid($pid, 0); $status = $?; $done = 1; alarm 0 };
  alarm 0;
  exit($status & 127 ? 128 + ($status & 127) : $status >> 8) if $done;
  kill "ALRM", $pid;
  eval { local $SIG{ALRM} = sub { die "alarm\n" }; alarm 2; waitpid($pid, 0); $done = 1; alarm 0 };
  alarm 0;
  if (!$done) { kill "KILL", $pid; waitpid($pid, 0) }
  exit 142;
'
run() { # <label> <seconds> <command> [args...]
  local label=$1 seconds=$2 out err began
  shift 2
  if [[ "${THORBIS_SETTING_ALARM_CAP:-}" =~ ^[0-9]+$ ]] && ((THORBIS_SETTING_ALARM_CAP < seconds)); then
    seconds=$THORBIS_SETTING_ALARM_CAP
  fi
  echo "+ $* (alarm $seconds s)"
  if [[ -z "$tmp" ]]; then
    rc=125
    echo "exit $rc ($label: not run, no scratch directory)"
    return 0
  fi
  out="$tmp/$label.out"
  err="$tmp/$label.err"
  began=$SECONDS
  perl -e "$bounded" "$seconds" "$@" </dev/null >"$out" 2>"$err"
  rc=$?
  case "$label" in
    census-*) show_census "$out" ;;
    *) cat "$out" ;;
  esac
  if [[ -s "$err" ]]; then
    echo "stderr:"
    cat "$err"
  fi
  if ((rc == 142)); then
    echo "exit 142 ($label: stopped by its $seconds s alarm, after $((SECONDS - began)) s)"
  else
    echo "exit $rc ($label, $((SECONDS - began)) s)"
  fi
  return 0
}

# A process list is about 700 rows on a loaded runner, read up to 32 times: print its row count and
# only the rows named exactly launchd_sim, kbd, InputUI or xpcproxy_sim, whatever their parent.
# When no row has 4 fields, the first 5 rows are printed, so an odd format can be seen.
show_census() { # <census output>
  awk '
    NF == 4 { four++ }
    NF == 4 && ($4 == "launchd_sim" || $4 == "kbd" || $4 == "InputUI" || $4 == "xpcproxy_sim") { print }
    NR <= 5 { first[NR] = $0 }
    END {
      if (!four) for (n = 1; n <= NR && n <= 5; n++) print first[n]
      print "(" NR + 0 " rows; only launchd_sim, kbd, InputUI and xpcproxy_sim rows are shown)"
    }' "$1"
}

pause() { # <seconds>
  if [[ "${THORBIS_SETTING_PAUSE:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then sleep "$THORBIS_SETTING_PAUSE"; else sleep "$1"; fi
}

# Read one process list (pid ppid etime ucomm). Rows that do not have exactly 4 fields, or whose
# pid is not a number, are ignored. Writes one line to <to>:
#   <launchd_sim count> <kbd pid> <kbd s> <InputUI pid> <InputUI s> <xpcproxy_sim count> <other>
# with "-" for a process not under the one launchd_sim, and for an etime not of the form
# [[dd-]hh:]mm:ss. <other> is the number of rows named exactly kbd whose parent is not the one
# launchd_sim. A process counts only when its parent is a launchd_sim and there is exactly one.
# Every xpcproxy_sim child of launchd_sim (a spawned job not yet exec'd) is added to <xpcproxy> as
# "<pid> <s>".
read_census() { # <census output> <to> <xpcproxy>
  awk -v xpfile="$3" '
    function secs(e,   d, n, a) {
      if (e !~ /^([0-9]+-)?([0-9]+:)?[0-9]+:[0-9]+$/) return "-"
      d = 0
      if (index(e, "-")) { d = substr(e, 1, index(e, "-") - 1); e = substr(e, index(e, "-") + 1) }
      n = split(e, a, ":")
      if (n == 3) return ((d * 24 + a[1]) * 60 + a[2]) * 60 + a[3]
      if (d) return "-"
      return a[1] * 60 + a[2]
    }
    NR == FNR { if (NF == 4 && $1 ~ /^[0-9]+$/ && $4 == "launchd_sim") { sim[$1] = 1; nsim++ } next }
    NF == 4 && $1 ~ /^[0-9]+$/ && !(nsim == 1 && ($2 in sim)) && $4 == "kbd" { other++ }
    NF == 4 && $1 ~ /^[0-9]+$/ && ($2 in sim) {
      if ($4 == "kbd") { nk++; kp = $1; ke = secs($3) }
      else if ($4 == "InputUI") { ni++; ip = $1; ie = secs($3) }
      else if ($4 == "xpcproxy_sim") { xp[$1] = secs($3); nx++ }
    }
    END {
      if (nsim != 1) { print nsim + 0, "-", "-", "-", "-", "-", other + 0; exit }
      for (p in xp) print p, xp[p] >> xpfile
      if (nk != 1) { kp = (nk ? kp : "-"); ke = "-" }
      if (ni != 1) { ip = (ni ? ip : "-"); ie = "-" }
      print 1, kp, ke, ip, ie, nx + 0, other + 0
    }' "$1" "$1" >"$2"
}

# Read one census result into nsim kpid ksecs ipid isecs nxp nother. Every value starts as "-", so
# a result that cannot be read (no file, an empty or short line) leaves "-" and never an earlier
# list's values; nsim "-" is never 1, so it never counts as yes.
load_census() { # <census output> <read file> <xpcproxy>
  nsim=- kpid=- ksecs=- ipid=- isecs=- nxp=- nother=-
  read_census "$1" "$2" "$3"
  if ! read -r nsim kpid ksecs ipid isecs nxp nother <"$2"; then
    echo "Keyboard warm-up: could not read $2; this list counts as not known"
    nsim=- kpid=- ksecs=- ipid=- isecs=- nxp=- nother=-
  fi
  if [[ -z "$nsim" || -z "$kpid" || -z "$ksecs" || -z "$ipid" || -z "$isecs" || -z "$nxp" || -z "$nother" ]]; then
    echo "Keyboard warm-up: $2 is short; this list counts as not known"
    nsim=- kpid=- ksecs=- ipid=- isecs=- nxp=- nother=-
  fi
  if [[ "$nother" =~ ^[0-9]+$ ]] && ((nother > elsewhere)); then elsewhere=$nother; fi
}

# The largest etime seen for <pid> while it was still xpcproxy_sim (a lower bound on its start), or "-".
xpcproxy_seen() { # <xpcproxy file> <pid>
  if [[ ! -s "$1" ]]; then
    echo -
    return 0
  fi
  awk -v p="$2" '$1 == p && $2 ~ /^[0-9]+$/ { if (!f || $2 + 0 > m) m = $2 + 0; f = 1 } END { print (f ? m : "-") }' "$1"
}

# When a process was first seen, for the line: "at <s> s" after the launch began, "before the
# launch", or "never".
seen_at() { # <seconds | before | ->
  case "$1" in
    -) echo never ;;
    before) echo "before the launch" ;;
    *) echo "at $1 s" ;;
  esac
}

main() {
  local nsim kpid ksecs ipid isecs nxp nother k_s=- i_s=- k_pid=- i_pid=- k_at=- i_at=- t0 k launch_rc
  local polls_ok=yes final_rc final_sim=- final_xp=- elsewhere=0 final_ok=no final_k=no final_i=no xp=''
  if [[ -z "$sim" ]]; then
    verdict no - - "no simulator id; nothing was run"
    return
  fi
  due=yes
  if [[ -z "$tmp" ]]; then
    verdict "not known" - - "no scratch directory; nothing was run"
    return
  fi
  xp="$tmp/xpcproxy.txt"
  : >"$xp"

  # Before the launch: are they already running?
  run census-0 30 ps -Ao pid=,ppid=,etime=,ucomm=
  if ((rc == 0)); then
    load_census "$tmp/census-0.out" "$tmp/census-0.read" "$xp"
    echo "Before the launch: launchd_sim $nsim; kbd pid $kpid (${ksecs} s); InputUI pid $ipid (${isecs} s)"
    if [[ "$nsim" == 1 && "$kpid" != - && "$ipid" != - ]]; then
      verdict yes - - "already running before the launch; nothing was launched"
      return
    fi
    # One that already runs gets no seconds: its start was not this launch's.
    if [[ "$nsim" == 1 && "$kpid" != - ]]; then k_pid=$kpid; k_at=before; fi
    if [[ "$nsim" == 1 && "$ipid" != - ]]; then i_pid=$ipid; i_at=before; fi
  fi

  # The launch, as the warm loop does it, on the screen that focuses a field by itself.
  run stop-before 30 xcrun simctl terminate "$sim" "$bundle"
  if ((rc == 0)); then pause 3; fi
  t0=$SECONDS
  launched=yes
  run launch 90 xcrun simctl launch "$sim" "$bundle" --paper-preview --paper-preview-screen onboard-signup
  launch_rc=$rc

  # Poll until both are seen under their own names, or the window ends. No poll after a launch
  # that failed outright: no keyboard is expected then.
  if ((launch_rc == 0 || launch_rc == 142)); then
    for k in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21 22 23 24 25 26 27 28 29 30; do
      run "census-$k" 30 ps -Ao pid=,ppid=,etime=,ucomm=
      if ((rc != 0)); then
        polls_ok=no
      else
        load_census "$tmp/census-$k.out" "$tmp/census-$k.read" "$xp"
        if [[ "$nsim" != 1 ]]; then polls_ok=no; fi
        if [[ "$k_pid" == - && "$kpid" != - ]]; then
          k_pid=$kpid k_s=$ksecs k_at=$((SECONDS - t0))
          echo "kbd seen: pid $kpid, etime $ksecs s, $k_at s after the launch began; last seen as xpcproxy_sim at $(xpcproxy_seen "$xp" "$kpid") s"
        fi
        if [[ "$i_pid" == - && "$ipid" != - ]]; then
          i_pid=$ipid i_s=$isecs i_at=$((SECONDS - t0))
          echo "InputUI seen: pid $ipid, etime $isecs s, $i_at s after the launch began; last seen as xpcproxy_sim at $(xpcproxy_seen "$xp" "$ipid") s"
        fi
        echo "Poll $k, $((SECONDS - t0)) s after the launch began: launchd_sim $nsim; kbd $kpid; InputUI $ipid"
      fi
      if [[ "$k_pid" != - && "$i_pid" != - ]]; then break; fi
      if [[ -n "$poll_cap" ]] && ((k >= poll_cap)); then break; fi
      if ((SECONDS - t0 >= window)); then break; fi
      pause 5
    done
  fi

  # Stop the app, then check that both are still there without it.
  run stop-after 30 xcrun simctl terminate "$sim" "$bundle"
  stopped=yes
  pause 3
  run census-final 30 ps -Ao pid=,ppid=,etime=,ucomm=
  final_rc=$rc
  if ((final_rc == 0)); then
    load_census "$tmp/census-final.out" "$tmp/census-final.read" "$xp"
    final_sim=$nsim
    final_xp=$nxp
    echo "After the app stopped: launchd_sim $nsim; kbd $kpid; InputUI $ipid; jobs still xpcproxy_sim: $nxp; kbd rows under another parent: $nother"
    if [[ "$nsim" == 1 ]]; then
      final_ok=yes
      if [[ "$kpid" != - ]]; then final_k=yes; fi
      if [[ "$ipid" != - ]]; then final_i=yes; fi
    fi
  fi

  local seen missing=''
  seen="launch exit $launch_rc; kbd seen $(seen_at "$k_at"), InputUI seen $(seen_at "$i_at")"
  if [[ "$final_k" == no ]]; then missing="kbd"; fi
  if [[ "$final_i" == no ]]; then missing="${missing:+$missing and }InputUI"; fi
  if [[ "$final_ok" == yes && -z "$missing" ]]; then
    verdict yes "$k_s" "$i_s" "$seen; both still run after the app stopped"
  elif ((launch_rc == 142)); then
    verdict "not known" "$k_s" "$i_s" "the launch was stopped by its alarm and may still finish; $seen"
  elif [[ "$final_ok" == yes ]]; then
    local why="not running after the app stopped"
    if ((launch_rc != 0)); then why="not running; the launch failed"; fi
    if [[ "$final_xp" != 0 ]]; then why="$why ($final_xp still xpcproxy_sim)"; fi
    if [[ "$polls_ok" == no ]]; then why="$why; a poll could not be read"; fi
    verdict no "$k_s" "$i_s" "$missing $why; kbd rows elsewhere $elsewhere; $seen"
  else
    verdict "not known" "$k_s" "$i_s" "last process list exit $final_rc, launchd_sim count $final_sim; $seen"
  fi
}

main
exit 0
