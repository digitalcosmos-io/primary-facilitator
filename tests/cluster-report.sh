#!/usr/bin/env bash
# Test of make cluster-report over a record and logs written here. No cluster and no Docker.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
# shellcheck source=tests/lib.sh
. tests/lib.sh
unset HOURS PROJECT
T=${PRIMARY_FACILITATOR_LOCAL_DIR:?}
B=$T/state/benchmarks L=$T/state/runs
mkdir -p "$B/example-project" "$B/example-other" "$L/example-project"
export PRIMARY_FACILITATOR_NODES_FILE=$T/nodes
printf 'lab-host-a 4000 8192 4000 8192\nlab-host-b 2000 4096 2000 4096\n' >"$PRIMARY_FACILITATOR_NODES_FILE"
# run PROJECT HOURS_AGO RUN STAGE NODE WAITED SECONDS RESULT
run() {
  printf '%s\t%s\t%s\tsmall\t%s\t2000\t1024\t%s\t%s\t%s\t-\t-\tprimary\t-\t-\n' \
    "$(date -u -d "@$(($(date +%s) - $2 * 3600 - 60))" +%Y-%m-%dT%H:%M:%SZ)" "$3" "$4" "$5" "$6" "$7" "$8" >>"$B/$1/runs.tsv"
}
log() { cat >"$L/example-project/$1.log"; }
has() { grep -qE -- "$1" "$OUT" || fail "$2 (no '$1')"; ok "$2"; }
hasnt() { ! grep -qE -- "$1" "$OUT" || fail "$2 ('$1' is there)"; ok "$2"; }
report() { make -s cluster-report "$@"; }

printf 'ended\trun\tstage\tsize\tnode\treserved_millicpu\treserved_mb\tqueued_s\tseconds\tresult\tcpu_seconds\tmemory_peak_mb\tfrom\tcontainers\tthrottled_s\n' >"$B/example-project/runs.tsv"
expect 0 'none recorded' 'a record with only its header has no runs' report

run example-project 1 unit-suite-aaaaaaa-000001 unit-suite lab-host-a 60 3600 passed
run example-project 2 unit-suite-bbbbbbb-000002 unit-suite lab-host-a 120 1800 exit-2
run example-project 3 unit-suite-bbbbbbb-000003 unit-suite lab-host-a 600 1800 passed
run example-project 30 unit-suite-ccccccc-000004 unit-suite lab-host-b 0 600 exit-1
run example-project 4 unit-suite-ddddddd-000005 unit-suite - 30 0 stopped
run example-project 5 unit-suite-ddddddd-000006 unit-suite lab-host-a 30 60 no-verdict
run example-project 6 unit-suite-ddddddd-000007 unit-suite lab-host-a 30 60 exit-93
run example-project 7 cut-eeeeeee-000008-s1 cut lab-host-b 0 300 passed
run example-project 7 cut-eeeeeee-000008-s2 cut lab-host-b 0 300 exit-2
run example-project 8 cut-fffffff-000009-s1 cut lab-host-b 0 300 exit-2
run example-project 9 cut-fffffff-00000a-s1 cut lab-host-b 0 300 exit-2
run example-project 10 web-aaaaaaa-00000b web lab-host-b 0 300 exit-1
run example-project 11 web-aaaaaaa-00000c web lab-host-b 0 300 exit-1
run example-project 500 old-aaaaaaa-00000d old lab-host-b 0 300 exit-1
printf '2026-01-01T00' >>"$B/example-project/runs.tsv"  # a line cut short
log unit-suite-bbbbbbb-000002 <<'E2'
  ok   a red suite prints a FAIL row
There were 2 failures:
1) Tests\Feature\ClockTest::it_knows_the_year
Failed asserting that false is true.
2) Tests\Feature\ClockTest::it_knows_the_day
make: *** [Makefile:3: unit] Error 1
E2
log unit-suite-ccccccc-000004 <<'E2'
FAILED tests/test_clock.py::test_year - AssertionError
E2
printf '  pass  one\n  \033[31mFAIL\033[0m  names agree   (12s)\n          FAIL  check-names.sh failed 1 of 9\n' | log cut-eeeeeee-000008-s2
printf '  FAIL  names agree   (15s)\n          FAIL  check-links.sh failed 2 of 9\n' | tee "$L/example-project/cut-fffffff-00000a-s1.log" | log cut-fffffff-000009-s1
printf '[warn] TypeError: noise in a passing test\nTypeError: scroll is not a function\n' | log web-aaaaaaa-00000b

expect 0 '^all  *13  *3  *7  *1  *2  *30.0%' 'every run of the window is counted once, and the rate leaves out stopped runs and those without a verdict' report
has '^48 to 24 h ago  *1  *0  *1 ' 'a run is counted in its own day'
has '^unit-suite  *7  *2  *2  *1  *2  *50.0%  *60.0m' 'a stage has its counts and the time of its passed runs'
has '^lab-host-a .* 2.0h  *1%$' 'a node has its running time and the share of its CPU that was reserved'
has '^\(no node\)  *1 ' 'a run stopped before it had a node is named so'
hasnt 'old-aaaaaaa' 'a run from before the window is left out'
has '1x unit-suite: Tests.Feature.ClockTest::it_knows_the_year$' 'the first failed PHPUnit test is the reason'
has 'unit-suite-bbbbbbb-000002  on lab-host-a, exit-2, and 1 more  INTERMITTENT: .* unit-suite-bbbbbbb-000003' 'a failure on a commit that also passed is called intermittent'
has '1x unit-suite: tests/test_clock.py::test_year' 'a pytest failure is read'
has '1x cut: names agree: check-names.sh failed 1 of 9$' 'what failed under a heading is told with it, without colours and times'
has '2x cut: names agree: check-links.sh failed 2 of 9$' 'the same failure on two runs is one group'
hasnt 'cut-eeeeeee-000008-s2.*INTERMITTENT' 'another shard of the same commit passing does not make a red shard intermittent'
has '1x web: TypeError: scroll is not a function$' 'an error is read only from the start of a line'
has '1x web: its log is no longer kept' 'a failed run whose log is gone is still listed'
has 'no kubeconfig' 'without a cluster the report says so and still answers from the record'

expect 0 '^all  *12 ' 'HOURS sets the window' report HOURS=24
run example-other 1 unit-aaaaaaa-00000e unit lab-host-a 0 60 passed
expect 0 '^example-other/unit ' 'with several projects a stage is named with its project' report
expect 0 '^all  *1  *1  *0 ' 'PROJECT keeps to one project' report PROJECT=example-other
has '^No run failed' 'a window without failures says so'
expect fail 'HOURS must be' 'HOURS must be a number' report HOURS=week
expect fail 'no runs of a project' 'an unknown project is refused' report PROJECT=example-none
expect fail 'must be a project' 'a path is no project' report PROJECT=../x
expect 0 'read-only' 'DRY_RUN contacts nothing' report DRY_RUN=1
printf '%d checks passed\n' "$n"
