# Thorbis iOS (SwiftUI)

Native field app for technicians, owners and office staff: schedule, jobs and the job screen,
customers, estimates, invoices and payments, messages, search, reports, team and settings.
Design source: Paper → "Thorbis Mobile".

The app is a client of the Thorbis API, which lives in the `byronwade/Thorbis-TanStack`
repository (`services/api`). No business rules live here.

All iOS work follows the [app-wide golden rules](docs/design/ios-golden-rules.md)
and [implementation/review process](docs/design/ios-implementation-process.md).
The full user-supplied field-management design guidelines are retained as context;
existing implementation gaps remain explicit in [design coverage](docs/design/README.md).

```sh
xcodegen generate
xcodebuild -project Thorbis.xcodeproj -scheme Thorbis -sdk iphonesimulator \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro' -derivedDataPath build build
```

A release build talks only to `https://app.thorbis.com`. A debug build can be pointed at an API
running on this Mac: set `THORBIS_API_URL` in the scheme's environment to a loopback address such
as `http://localhost:8799` (where `pnpm dev` serves it), then sign in with an account on that
API. Running the API locally is covered by `docs/runbooks/local-development.md` in
`Thorbis-TanStack`.

## TestFlight

From GitHub, with no Mac: Actions > TestFlight > Run workflow, on `main`. It checks that the iOS
checks passed on that commit, takes the next free build number from App Store Connect, archives on a
GitHub Mac, lets Apple sign it on a second one, checks the signed file kept every entitlement, uploads
that same file, and waits until App Store Connect lists it. The run's summary gives the build number
and the commit. Turn off "Upload it" to do everything but the upload; do that the first time.

It needs one key, added once by the owner:

1. App Store Connect > Users and Access > Integrations > App Store Connect API > Team Keys: make a
   key with Admin access, which signing in Apple's cloud needs, and download its `.p8` file. Apple
   offers that file once.
2. This repository's Settings > Environments: make `testflight`, and under deployment branches allow
   only `main`.
3. In that environment, add three secrets: `ASC_KEY_ID` (the key's ID), `ASC_ISSUER_ID` (above the
   list of keys) and `ASC_KEY_P8` (the whole text of the file, with its BEGIN and END lines).

This repository is public, and the key can do anything in the App Store Connect account. Step 2 is what
protects it: pull requests, forks and other branches cannot read it, and neither can the job that runs
other people's build tools and packages. Whoever can push to `main` can, so if more people get write
access, protect `main` and add yourself to the environment as a required reviewer. To cut the key off,
revoke it in App Store Connect.

On a Mac signed in to Xcode with team T677262U5B, pick the next build number after the latest one
in App Store Connect and run:

```sh
BUILD_NUMBER=<n> scripts/testflight.sh             # test, archive, upload
BUILD_NUMBER=<n> scripts/testflight.sh --no-upload # stop after exporting the .ipa
```

Record each upload in `docs/release/build-<n>.md`.

## CI

`.github/workflows/ios.yml` runs on every pull request. It builds the app once, runs the unit
tests, and then runs the UI tests from that build in four parallel shards
(`scripts/ui_test_shards.py --shards 4 --list` shows the split). `UI tests` is the one check that
says every shard passed. The shards are balanced by measured seconds from
`scripts/ui_test_weights.tsv`, and a class longer than one shard's share runs in pieces, split by
test. The planner counts tests a class inherits or declares in an extension, and stops with an
error for any `func test…` it cannot place in a class it names. The guard in `controls-lint` proves
each test is in exactly one shard, so a test never drops out of the split unnoticed.

Route list. `scripts/ios_routes.py --check` (guard job) fails on a request path missing from the web's
route list (pinned copy `scripts/ios-endpoints.json`), on a method the list lacks for that path (the
method is compared when it is a literal or fixed by the request function), and warns about a path it cannot
read, unless the site is on its short in-file list with a reason. A path kept in a local is read only
when the local is bound once, before the call, and never changed. The bindings it knows are `let` or
`var` before the name (also `if let`, `guard let`), a later name in a comma list, an unlabeled element
of a tuple or case pattern, a `for` loop variable and a closure parameter; the changes it knows are
`=` after the name, `name!`, `name?` or an unlabeled tuple in parentheses, a compound assignment such
as `+=` after the name, `name!` or `name?`, `&name`, and any member use on a `var`. A second binding
or any of those changes fails the site (the script's docstring has the full list). It cannot see
paths from server data (storage URLs), a `/` inside an interpolated id, a call through a stored
function value, a request sent without URLRequest or URLSession, or a binding or change written in a
shape not on that list. Two such shapes are known: a labeled element of a tuple or case pattern
(`let (a: n, b: path) = ...`, `case let .found(value: path)`) and a compound assignment whose target
is in parentheses (`(path) += ...`). Neither occurs in the app sources today. When the app sends a
new route, merge the web change first, then run `python3 scripts/ios_routes.py --refresh <web
checkout>`: it copies the web's list at `origin/main` and pins it. Run it again to settle a merge
conflict on the pins.

Hidden characters. `python3 scripts/hidden_characters.py --check` (guard job) fails on a raw
invisible, bidi or format character in any tracked `.swift`, `.py` or `.sh` file, and prints the
file, line, column, code point and class, never the text. The classes are the web gate's
(`hidden-characters-check.mjs`) plus five invisible code points (U+034F, U+180B to U+180D, U+180F).
Emoji joiners, variation selectors and tags must be escaped too. Data files (`.json`, `.md`, `.yml`,
`.plist`, ...) are not read. Write an escape in Swift as `"\u{202E}"`; a byte order mark is allowed
only as a file's first character.

Company time. `python3 scripts/company_time.py --check` (guard job) fails when app code counts or
shows a time in the phone's time zone. Visits, days and months belong to the company, so use
`Calendar.company`, `.companyTime` and `companyFormatted(date:time:)` (`Shared/CompanyTime.swift`).
A line about the phone itself, such as when a copy was saved on it, ends with `// phone time`.
After a merge that brings in the phone's spellings, `--fix` rewrites them.

Shard weights. Each row of `scripts/ui_test_weights.tsv` says how many seconds a UI test class took
in CI on one device, and how many tests it had then; the planner scales that to today's count.
Rename or delete a row in the same change that renames or deletes its class: the guard fails on a
row whose class is gone, and on an iPad row whose class has no iPad path. A new class runs at the
median seconds per test of the others until it has a row, and the guard warns about it. Refresh the
file when the guard warns of a shard planned over 4,200 s, or when a UI job of a green run ends more
than 25% away from its planned minutes (`--list`) on two runs in a row. To refresh: for each class,
take the median over three recent green runs of the sum of its passing test durations, read from the
job logs' lines `Test Case '-[ThorbisUITests.<Class> <test>]' passed (<s> seconds).`, rounded half
up to whole seconds. Commit the file on its own, with the run ids in the message and in its comment
lines.

The tests run a Debug build. `Release build` compiles the app and its widgets as Release, for
the simulator and unsigned, so a debug-only symbol used in shipping code fails here and not at
archive time. It compiles without the optimiser, which is what makes it quick, so it does not
stand in for the archive. It tests nothing and is its own check.

The shards run on an iPhone simulator. The iPad layout has its own run, `iPad UI tests`, on an
iPad simulator: the test classes with an iPad path (`scripts/ui_test_shards.py --tablet --shards 1
--list`), in one job. It starts only for a pull request that changes the iPad layout, a test
with an iPad path, or the workflow and scripts that plan it (`scripts/ci-ipad-scope.sh` holds the
rule). It is its own check and not yet part of `UI tests` (BYR-1843).

A merge to main does not test the same files twice. When the pull request already held all of main
and its UI tests passed, main runs the build, the unit tests and the Release build and no UI test,
so the five macOS runners stay with the pull requests that wait (`scripts/ci_already_tested.py`).
Merge main into a pull request before its last check to get this.

A failed UI test is a failure. There are three narrow exceptions, all things the simulator does by
itself. XCTest taps through a virtual touchscreen, and on a busy runner the simulator sometimes
cancels such a tap by itself: its input server logs `*** unknown digitizer`, the app sees a
cancelled touch and rightly does nothing, and the test fails on a tap nobody made.
`scripts/ci-run-ui-tests.sh` runs each shard and follows the simulator's log for that one error. A
failed test is run once more, by itself, only when every failed test in the shard failed on the wait
right after a tap, that error was logged at that tap by XCTest's own clock, the text of its first
failure holds none of the words "crash", "launch", "terminate", "lost connection", "not running",
"exception", "unexpected", "signal" or "background assertion" in any letter case (later failures
are not read for them), there are at most three of them, and the run is otherwise fully accounted
for (xcodebuild exited 65, its counts match the log, no unexpected failure). The tests' own
`waitForExistence` looks once before it hands over to XCTest's, which waits a second first
(BYR-2018), so one "Checking existence of" step for the same element may come right before that
wait; the error must then be logged by the time of that look. The same rule covers one more thing the simulator does by itself (BYR-1843): it hands a keyboard chord
to the app as a command only once the app has registered its key commands with the input server, and
on the iPad that registration now and then comes only after a test has pressed twice. The script
follows backboardd's lines about that too, and a test that failed on the wait right after a chord
counts only when every chord of the test went to the app's pid as a bare key, no key command was
matched against the app during the test, the app had registered nothing before its last chord, and
its first registration after it lists that chord.
A third case is a launch the system never registered in time (BYR-1945). XCTest asks the test
daemon to have runningboardd keep each app it launches running, and waits 10 s. Now and then
runningboardd sees none of those requests for minutes, and the test fails in Set Up though its app
is alive. The script follows testmanagerd's and runningboardd's lines about each launch too. Such a
failure counts only when the test's only steps were Set Up and opening the app, the request came
before XCTest gave up, runningboardd tracked the app's process and marked it ready, logged the
request only after the test had ended, logged no end of the app before XCTest gave up, and logged
every exit of it as SIGTERM; all such tests in a shard must belong to one hold, and there may be
at most six.
Every shard prints a census line saying whether those lines arrived and the longest wait it saw.
Every failed test in the shard must qualify under one of the three rules. The shard passes only if
each re-run shows that one test passing.
Every such run is a warning on the job and is listed in its summary with the reasons, and its
evidence is uploaded as `ios-ui-test-reruns-<shard>`, or `ios-ipad-ui-test-reruns-<shard>` for
the iPad shards (BYR-1835). A failure without that evidence is never run again.

The warm step of every UI shard ends with `scripts/ci-keyboard-warm.sh` (BYR-1843). On a fresh
simulator the first keyboard starts the keyboard daemon (`kbd`) and its UI process (`InputUI`), and
on a loaded runner both took up to 31 s to run, so the first typed word of the iPad search test
landed past its 20 s wait three times. The script launches the app once more on the sign-up preview,
which focuses a field by itself, so both should start before any test; the line says whether they
did. It runs no test. It writes one line,
`SETTING keyboard-warm: started yes|no|not known (kbd <s> s, InputUI <s> s; <reason>)`, to
`treatment.txt` beside the CPU load record (its table repeats it), to the job log and to the step
summary; the seconds are each process's age when first seen by name (spawn to first seen, not
launchd's "running"). Output it cannot read gives "not known", never "yes". A "no" after a launch
adds `kbd rows elsewhere <n>`, the kbd rows whose parent is not the simulator's launchd_sim; more
than 0 means the script may have looked under the wrong parent. It never fails a job: every command
has its own alarm, the script stops itself at 240 s, and it always exits 0. Judge it from the first
run. A word's lateness is the job log's `t =` of the first step after the value wait minus the `t =`
of its `Type` step. Keep it if "yes" shows on at least 7 shards, the iPad search test's word lands
within 5 s, no shard's first typed word is over 10 s late and the warm step fails no job. Remove it
if "no" with `kbd rows elsewhere 0` shows on 4 or more shards, the step fails or times out a job,
or an iPad shard says "yes" and its first word is still over 20 s late. Lines that say "skipped" or
"nothing was run" count as not decided. Otherwise it is not decided: one more run under the same
rule, no third run.

Every UI shard, passing or failing, also uploads `ios-ui-cpu-load-<shard>` (`ios-ipad-ui-cpu-load-<shard>`
on the iPad) for BYR-1841: `cpu-load.txt` notes once a second the host's load and the CPU time used
so far by the app (a new pid each launch), the test runner, xcodebuild and the simulator's busiest
services, read with `ps` by pid and short name only (`scripts/ci_cpu_load.py` documents each line).
Beside it, `cpu-load-table.txt`, also printed in the job log, lists every test step of 10 s or more and
every first screen read after the Customer view tap with the share of one CPU the app used during it.
That is the CPU time of all its threads together, so it can be over 100%, and 70% of one CPU can be
two threads at 35% each. 70% or more ("working") shows that the app's threads together used at least
0.7 s of CPU per second of the step, not which threads ran nor that the main thread was one of them;
30% or less ("waiting") shows that they used at most 0.3 s of CPU per second of the step, so for most
of the step no thread of the app was running (each was waiting for a CPU or blocked), and only
together with a high "host busy" (how busy the runner's CPUs were) does it point to a CPU shortage.
It is evidence, not a test, and comes out once that question is answered. In format 2 the record also
names the simulator's other busy services and tells, for each diagnosticd and apsd, whether it runs on
the host or in the simulator; the table then starts with a budget of the runner's busy CPU by service.
