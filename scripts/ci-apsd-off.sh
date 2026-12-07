#!/usr/bin/env bash
# Stop the simulator's push daemon for the UI tests (BYR-1896) on the shards of the plan, and say
# whether it took.
#
#   scripts/ci-apsd-off.sh <simulator id> <cpu-load dir> <shard>
#
# <shard> is the job's own name: phone1 to phone6, or ipad1 or ipad2. The plan is one swapped repeat,
# for one run: the push daemon is stopped on the shards in `stopped` below (phone2 phone3 phone6
# ipad1) and every other shard is left alone. On a shard left alone, and on an empty or unknown name,
# the script runs no command in or about the simulator. It writes one line that names the shard it
# was given (for example phone4; "none" for an empty name; at most 40 characters, any character
# other than a letter, a digit, "_" or "-" shown as "?"):
#   SETTING apsd-off: left alone (shard phone4; plan: stopped on phone2 phone3 phone6 ipad1)
# to the same three places as the applied line below, and exits 0. An empty or unknown name also
# prints a warning that names it.
#
# The warm step calls it right after the simulator has booted and before the app is installed.
# Inside the simulator it runs `launchctl list`; if com.apple.apsd is there, `launchctl bootout
# system/com.apple.apsd`, then waits up to 5 s for the old pid to go (`ps -p` on the host, where the
# simulator's processes run), reads `launchctl list` again and lists every process with its parent.
# Then it writes one line:
#   SETTING apsd-off: applied yes|no|not known (<reason>)
# to <cpu-load dir>/treatment.txt (uploaded with the CPU load record, whose table repeats it), to the
# job log and to the step summary. yes: the bootout exited 0, the second list exited 0 and has no
# com.apple.apsd, and no apsd runs under launchd_sim. A bootout stopped by its alarm is "not known",
# whatever follows, because the launchctl inside the simulator may still finish later. no: no
# simulator id, the first list failed or has no com.apple.apsd, apsd is still listed, or an apsd
# runs under launchd_sim. Anything else is "not known". Nothing checks after the tests whether
# apsd came back; the CPU load record's ident rows and its apsd_sim figure show it.
#
# It never fails the job. Every command runs under its own alarm (and is killed 2 s after it, if it
# is still there), with its stdout, its stderr and its exit status printed; command output goes to a
# scratch directory that is removed at the end. The whole script runs under a 120 s limit: past it,
# it gets SIGALRM, and its process group is killed if it has not ended 20 s later; a run cut short
# that way reads "not known". The script always exits 0.
#
# Test-only settings: THORBIS_SETTING_ALARM_CAP caps each alarm; THORBIS_SETTING_PAUSE sets each
# 1 s wait; THORBIS_SETTING_LIMIT and THORBIS_SETTING_GRACE set the 120 s limit and the 20 s after it.
set -u

sim=${1:-}
cpu_load=${2:-}
shard=${3:-}
name=apsd-off
# The plan of the repeat (BYR-1896): the shards whose push daemon is stopped. All others are left alone.
stopped="phone2 phone3 phone6 ipad1"
limit=120
grace=20
if [[ "${THORBIS_SETTING_LIMIT:-}" =~ ^[0-9]+$ ]]; then limit=$THORBIS_SETTING_LIMIT; fi
if [[ "${THORBIS_SETTING_GRACE:-}" =~ ^[0-9]+$ ]]; then grace=$THORBIS_SETTING_GRACE; fi

if [[ -z "$cpu_load" ]]; then
  echo "usage: ci-apsd-off.sh <simulator id> <cpu-load dir> <shard>"
  exit 0
fi
if ! mkdir -p "$cpu_load"; then
  echo "::warning::Push daemon off: $cpu_load could not be made, so no line can be kept. The job goes on."
fi
treatment="$cpu_load/treatment.txt"

# A shard not in the plan is left alone: nothing below runs, only the line is written.
planned=no
for one in $stopped; do
  if [[ "$shard" == "$one" ]]; then planned=yes; fi
done
if [[ "$planned" == no ]]; then
  case "$shard" in
    phone[1-6] | ipad[12]) ;;
    "") echo "::warning::Push daemon off: no shard name was given, so this shard is left alone." ;;
    *) echo "::warning::Push daemon off: the shard name '${shard:0:40}' is not one of phone1 to phone6, ipad1, ipad2, so this shard is left alone." ;;
  esac
  shown=${shard:0:40}
  shown=${shown//[!A-Za-z0-9_-]/?}
  line="SETTING $name: left alone (shard ${shown:-none}; plan: stopped on $stopped)"
  echo "$line"
  printf '%s\n' "$line" >>"$treatment" || echo "Push daemon off: could not write $treatment"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "- $line" >>"$GITHUB_STEP_SUMMARY" || echo "Push daemon off: could not write $GITHUB_STEP_SUMMARY"
  fi
  exit 0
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
  if (!defined $pid) { print "Push daemon off: cannot fork: $!\n"; exit 0 }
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
    print "Push daemon off: the script ran past its $limit s limit; SIGALRM to it\n";
    kill "ALRM", $pid;
    if (!$wait->($grace)) {
      print "Push daemon off: still running $grace s later; SIGKILL to its process group\n";
      kill "KILL", -$pid; waitpid($pid, 0);
    }
  }
  File::Path::rmtree($scratch) if -d $scratch;
  my $have = 0;
  if (open(my $in, "<", $file)) { while (<$in>) { $have = 1 if index($_, $prefix) == 0 } close $in }
  exit 0 if $have;
  my $why = $late ? "stopped at its $limit s limit" : "the script ended with status " . ($status >> 8) . " and wrote no line";
  my $text = "$line ($why)";
  print "$text\n::warning::Push daemon off: whether it was applied is not known ($why).\n";
  for my $path ($file, $ENV{GITHUB_STEP_SUMMARY} // "") {
    next if $path eq "";
    my $lead = $path eq $file ? "" : "- ";
    if (open(my $out, ">>", $path)) { print $out $lead, $text, "\n"; close $out }
    else { print "Push daemon off: could not write $path: $!\n" }
  }
  exit 0;
'
if [[ -z "${THORBIS_APSD_OFF_WATCHED:-}" ]]; then
  scratch="${TMPDIR:-/tmp}/ci-apsd-off.$$.$RANDOM"
  THORBIS_APSD_OFF_WATCHED=$scratch perl -e "$watchdog" "$limit" "$grace" "$treatment" "SETTING $name:" \
    "SETTING $name: applied not known" "$scratch" bash "$0" "$@"
  echo "ci-apsd-off.sh: done (perl exit $?); this never fails the step"
  exit 0
fi

tmp=
due=
# shellcheck disable=SC2317,SC2329 # run by the traps below
on_exit() {
  local status=$1
  trap '' ALRM TERM INT
  if [[ -n "$due" ]]; then verdict "not known" "the script ended with status $status before its verdict"; fi
  if [[ -n "$tmp" ]]; then rm -rf "$tmp"; fi
  echo "ci-apsd-off.sh: ended with status $status"
  exit 0
}
trap 'on_exit $?' EXIT
trap 'echo "Push daemon off: got SIGALRM (its $limit s limit)"; exit 142' ALRM
trap 'echo "Push daemon off: got SIGTERM"; exit 143' TERM
trap 'echo "Push daemon off: got SIGINT"; exit 130' INT

# Each command's stdout and stderr go to files here, never to a pipe a helper could hold open.
# The outer perl parent named it, and removes it if the script is killed.
tmp=$THORBIS_APSD_OFF_WATCHED
if ! mkdir -m 700 "$tmp"; then
  echo "::warning::Push daemon off: no scratch directory ($tmp), so no command's output can be read."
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
rc=0
run() { # <label> <seconds> <command> [args...]
  local label=$1 seconds=$2 out err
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
  perl -e "$bounded" "$seconds" "$@" </dev/null >"$out" 2>"$err"
  rc=$?
  cat "$out"
  if [[ -s "$err" ]]; then
    echo "stderr:"
    cat "$err"
  fi
  if ((rc == 142)); then
    echo "exit 142 ($label: stopped by its $seconds s alarm)"
  else
    echo "exit $rc ($label)"
  fi
  return 0
}

pause() { # <seconds>
  if [[ "${THORBIS_SETTING_PAUSE:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then sleep "$THORBIS_SETTING_PAUSE"; else sleep "$1"; fi
}

# Add a line to a file; a failed write is printed with its status.
append() { # <file> <line>
  local status
  printf '%s\n' "$2" >>"$1"
  status=$?
  ((status == 0)) || echo "Push daemon off: could not write $1 (exit $status)"
}

verdict() { # <yes|no|not known> <reason>
  local line="SETTING $name: applied $1 (${2:0:150})"
  due=
  echo "$line"
  append "$treatment" "$line"
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then append "$GITHUB_STEP_SUMMARY" "- $line"; fi
  case "$1" in
    yes) echo "::notice::The simulator's push daemon is stopped ($2)." ;;
    no) echo "::warning::The simulator's push daemon is NOT stopped ($2). The tests run as planned." ;;
    *) echo "::warning::Whether the simulator's push daemon is stopped is not known ($2). The tests run as planned." ;;
  esac
}

# The pid column of com.apple.apsd's row in `launchctl list` output ("-" when it has none) into
# <to>; fails when no field of any row is exactly that label.
apsd_listed() { # <launchctl list output> <to>
  awk '{ for (i = 1; i <= NF; i++) if ($i == "com.apple.apsd") { print $1; found = 1; exit } }
       END { exit (found ? 0 : 1) }' "$1" >"$2"
}

# The pids of apsd rows whose parent is a launchd_sim pid, on one line, into <to>.
apsd_under_sim() { # <census output> <to>
  awk 'NR == FNR { if ($NF == "launchd_sim") sim[$1] = 1; next }
       $NF == "apsd" && ($2 in sim) { printf "%s%s", (n++ ? " " : ""), $1 }
       END { print "" }' "$1" "$1" >"$2"
}

main() {
  local listed='' under='' bootout_rc after_rc census_rc k gone=no began still=no
  if [[ -z "$sim" ]]; then
    verdict no "no simulator id, so nothing was stopped"
    return
  fi
  due=yes
  if [[ -z "$tmp" ]]; then
    verdict "not known" "no scratch directory, so nothing was run"
    return
  fi
  run list-before 15 xcrun simctl spawn "$sim" launchctl list
  if ((rc != 0)); then
    verdict no "launchctl list in the simulator exited $rc; nothing was stopped"
    return
  fi
  if ! apsd_listed "$tmp/list-before.out" "$tmp/listed"; then
    verdict no "launchctl list (exit 0) has no com.apple.apsd; nothing was stopped"
    return
  fi
  read -r listed <"$tmp/listed"
  echo "launchctl list has com.apple.apsd; its pid column: $listed"
  run bootout 15 xcrun simctl spawn "$sim" launchctl bootout system/com.apple.apsd
  bootout_rc=$rc
  if [[ "$listed" =~ ^[0-9]+$ ]]; then
    began=$SECONDS
    for k in 1 2 3 4 5; do
      run "gone-$k" 3 ps -p "$listed" -o pid=,ucomm=
      if ((rc == 1)) && [[ ! -s "$tmp/gone-$k.out" ]]; then gone=yes; break; fi
      pause 1
    done
    echo "apsd pid $listed gone: $gone after $((SECONDS - began)) s"
  fi
  run list-after 15 xcrun simctl spawn "$sim" launchctl list
  after_rc=$rc
  if ((after_rc == 0)) && apsd_listed "$tmp/list-after.out" "$tmp/listed-after"; then
    still=yes
    echo "launchctl list still has com.apple.apsd"
  fi
  run census 10 ps -Ao pid=,ppid=,user=,etime=,ucomm=
  census_rc=$rc
  if ((census_rc == 0)); then
    apsd_under_sim "$tmp/census.out" "$tmp/under"
    read -r under <"$tmp/under" || under=
  fi
  echo "apsd under launchd_sim now: ${under:-none}"
  if ((bootout_rc == 0 && after_rc == 0 && census_rc == 0)) && [[ "$still" == no && -z "$under" ]]; then
    verdict yes "bootout exit 0; launchctl list has no com.apple.apsd; no apsd under launchd_sim; old pid gone: $gone"
  elif ((bootout_rc == 142)); then
    verdict "not known" "bootout stopped by its alarm and may still finish; list after exit $after_rc, still listed: $still"
  elif ((after_rc == 0)) && [[ "$still" == yes ]]; then
    verdict no "bootout exit $bootout_rc; launchctl list still has com.apple.apsd"
  elif [[ -n "$under" ]]; then
    verdict no "bootout exit $bootout_rc; apsd under launchd_sim: pid $under"
  else
    verdict "not known" "bootout exit $bootout_rc, launchctl list after exit $after_rc, census exit $census_rc"
  fi
}

main
exit 0
