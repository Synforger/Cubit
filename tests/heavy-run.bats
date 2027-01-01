#!/usr/bin/env bats
# Tests for the heavy-run gate (_core/.tooling/runners/heavy_run.py, with memory_reading.py, heavy_admission.py and the
# claim of heavy_claim.py): the memory is a file the test writes (HEAVY_RUN_MEMORY_FILE) before and while a run waits,
# so no test needs a machine short of memory.

bats_require_minimum_version 1.5.0

load helpers

setup() {
    # The pid of a run left in the background; a name of its own, emptied here, so teardown stops only what this test started.
    RUN_PID=""
    HOLDER_PIDS=""
    export AGENT_PLATFORM_ROOT="${BATS_TEST_TMPDIR}/platform"
    CLAIMS="${AGENT_PLATFORM_ROOT}/state/platform/heavy-claims"
    WAITS="${AGENT_PLATFORM_ROOT}/state/platform/heavy-waits.jsonl"
    mkdir -p "${CLAIMS}"
    export HEAVY_RUN_MEMORY_FILE="${BATS_TEST_TMPDIR}/memory.json"
    export PWA_SID="ses_fixture"
    unset CI HEAVY_RUN_ACTIVE
    set_memory 8 1
    cd "${BATS_TEST_TMPDIR}" || return 1
}

teardown() {
    if [ -n "${RUN_PID}" ]; then kill "${RUN_PID}" 2>/dev/null || true; fi
    release_claims
}

# set_memory <free GB> <level> — what the gate reads as the machine's memory.
# The reading is put in place whole (a temporary file, then mv): the gate reads it every 0.1 s, and a file caught
# emptied by `>` reads as no reading at all, which lets the command start without its waiting and entered lines.
set_memory() {
    printf '{"free_gb": %s, "level": %s}\n' "$1" "$2" > "${HEAVY_RUN_MEMORY_FILE}.tmp"
    mv "${HEAVY_RUN_MEMORY_FILE}.tmp" "${HEAVY_RUN_MEMORY_FILE}"
}

# heavy [args...] — the gate, with short waits. A run left in the background is started as "${HEAVY[@]}", not through
# this function, so the pid kept is the gate's own.
HEAVY=(python3 "${RUNNERS}/heavy_run.py" --poll-seconds 0.1 --report-seconds 0.3)
heavy() {
    "${HEAVY[@]}" "$@"
}

# wait_for <file> <text> — until the file holds the text, at most 20 seconds.
wait_for() {
    local count
    for count in $(seq 200); do
        if grep -qF -- "$2" "$1" 2>/dev/null; then return 0; fi
        sleep 0.1
    done
    echo "no '$2' in $1:"; cat "$1"
    return 1
}

# start_heavy <label> <command...> — a gated run left in the background, its output in err.txt and out.txt.
start_heavy() {
    local label="$1"
    shift
    "${HEAVY[@]}" --label "${label}" -- "$@" > "${BATS_TEST_TMPDIR}/out.txt" 2> "${BATS_TEST_TMPDIR}/err.txt" 3>&- &
    RUN_PID=$!
}

# hold_claim <seconds before now it started, or `unreadable`> [label] — the claim of another live heavy run, held by
# a process of this test.
hold_claim() {
    sleep 120 3>&- &
    local holder=$!
    HOLDER_PIDS="${HOLDER_PIDS} ${holder}"
    python3 - "${CLAIMS}/${holder}.json" "${holder}" "$1" "${2:-other}" <<'PYTHON'
import json, sys
from datetime import datetime, timedelta
started = "unreadable"
if sys.argv[3] != "unreadable":
    before = datetime.now().astimezone() - timedelta(seconds=float(sys.argv[3]))
    started = before.isoformat(timespec="seconds")
open(sys.argv[1], "w").write(json.dumps({"pid": int(sys.argv[2]), "parallel": 1, "cwd": "/", "label": sys.argv[4],
    "sid": "", "command_pid": 1, "started": started}))
PYTHON
}

# release_claims — end the processes that hold claims; waited for, so the next run reads them as gone.
release_claims() {
    local holder
    for holder in ${HOLDER_PIDS}; do
        kill "${holder}" 2>/dev/null || true
        wait "${holder}" 2>/dev/null || true
    done
    HOLDER_PIDS=""
}

# set_line <state> — the machine's load line.
set_line() {
    printf '{"state": "%s"}\n' "$1" > "${AGENT_PLATFORM_ROOT}/state/platform/load-line.json"
}

# line_waits <runs it names> — a run with room in memory waits for the load line and says for which runs.
line_waits() {
    : > "${BATS_TEST_TMPDIR}/err.txt"
    "${HEAVY[@]}" --label build --settle-seconds 0 -- true > /dev/null 2> "${BATS_TEST_TMPDIR}/err.txt" 3>&- &
    RUN_PID=$!
    local line="heavy_run: waiting build free=8.0 level=1 reason=line behind=$1"
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "${line}"
    kill "${RUN_PID}"; wait "${RUN_PID}" || true; RUN_PID=""
    grep -qxF -- "${line}" "${BATS_TEST_TMPDIR}/err.txt" || { cat "${BATS_TEST_TMPDIR}/err.txt"; return 1; }
}

# enters — a run is let in without a wait.
enters() {
    rm -f "${BATS_TEST_TMPDIR}/entered"
    : > "${BATS_TEST_TMPDIR}/err.txt"
    "${HEAVY[@]}" --label build --settle-seconds 0 -- touch "${BATS_TEST_TMPDIR}/entered" \
        > /dev/null 2> "${BATS_TEST_TMPDIR}/err.txt" 3>&- &
    RUN_PID=$!
    local count
    for count in $(seq 200); do
        if [ -e "${BATS_TEST_TMPDIR}/entered" ]; then wait "${RUN_PID}"; RUN_PID=""; return 0; fi
        if grep -qF "heavy_run: waiting" "${BATS_TEST_TMPDIR}/err.txt"; then break; fi
        sleep 0.1
    done
    echo "the run was not let in:"; cat "${BATS_TEST_TMPDIR}/err.txt"
    return 1
}

# record_wait <waited seconds> — the record's own door, without a wait to sit through.
record_wait() {
    PYTHONPATH="${RUNNERS}" PYTHONDONTWRITEBYTECODE=1 python3 - "${AGENT_PLATFORM_ROOT}" "$1" <<'PYTHON'
import sys
from pathlib import Path
import wait_record
wait_record.record_wait(Path(sys.argv[1]), "direct", "", float(sys.argv[2]),
                        {"memory": float(sys.argv[2]), "line": 0.0, "settle": 0.0})
PYTHON
}

@test "a run with room starts its command at once and returns the command's exit code" {
    run heavy --label e2e -- sh -c 'exit 7'
    [ "$status" -eq 7 ]
    [[ "$output" != *"heavy_run:"* ]] || { echo "$output"; false; }
    run heavy --label e2e -- true
    [ "$status" -eq 0 ]
}

@test "a command that passed the gate, and what it starts, run at the lowest priority" {
    run heavy --label tests -- bash -c 'ps -o nice= -p $$; bash -c "ps -o nice= -p \$\$"'
    [ "${status}" -eq 0 ]
    [ "$(tr -d " " <<< "${lines[0]}")" = 19 ]
    [ "$(tr -d " " <<< "${lines[1]}")" = 19 ]
}

@test "a gate called from a shell already at the lowest priority runs its command" {
    # Two steps of nice: macOS goes to 20 and refuses a further change, Linux stays at 19.
    run nice -n 19 nice -n 19 "${HEAVY[@]}" --label tests -- echo ran
    [ "${status}" -eq 0 ] || { echo "$output"; false; }
    [ "${output}" = ran ] || { echo "$output"; false; }
}

@test "the claim names the run, the tab and the command's pid while it runs, and is gone after" {
    run heavy --label test:backend -- sh -c "for i in \$(seq 50); do grep -qs command_pid '${CLAIMS}'/*.json && break; sleep 0.1; done; cat '${CLAIMS}'/*.json; echo; echo \$\$ > '${BATS_TEST_TMPDIR}/pid'"
    [ "$status" -eq 0 ]
    [[ "$output" == *'"label": "test:backend"'* ]] || { echo "$output"; false; }
    [[ "$output" == *'"sid": "ses_fixture"'* ]]
    [[ "$output" == *"\"command_pid\": $(cat "${BATS_TEST_TMPDIR}/pid")"* ]]
    [ -z "$(ls "${CLAIMS}"/*.json 2>/dev/null)" ]
}

@test "a run without a tab's id writes an empty sid" {
    unset PWA_SID
    run heavy --label build -- sh -c "for i in \$(seq 50); do grep -qs command_pid '${CLAIMS}'/*.json && break; sleep 0.1; done; cat '${CLAIMS}'/*.json"
    [[ "$output" == *'"sid": ""'* ]] || { echo "$output"; false; }
}

@test "free memory under 3 GB makes a run wait and say so, and the command starts when the memory has room" {
    set_memory 1.5 1
    start_heavy test:frontend sh -c "echo started > '${BATS_TEST_TMPDIR}/started'"
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting test:frontend free=1.5 level=1"
    [ ! -e "${BATS_TEST_TMPDIR}/started" ]
    set_memory 3.0 1
    wait "${RUN_PID}"
    [ "$(cat "${BATS_TEST_TMPDIR}/started")" = "started" ]
    [[ "$(cat "${BATS_TEST_TMPDIR}/err.txt")" == *"heavy_run: entered test:frontend after "* ]]
}

@test "a pressure level over 1 makes a run wait however much memory is free" {
    local level
    for level in 2 4; do
        set_memory 9.5 "${level}"
        start_heavy build sh -c "echo started > '${BATS_TEST_TMPDIR}/started'"
        wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting build free=9.5 level=${level}"
        [ ! -e "${BATS_TEST_TMPDIR}/started" ]
        kill "${RUN_PID}"
        wait "${RUN_PID}" || true
        RUN_PID=""
    done
}

@test "a waiting run says its line again after each report interval" {
    set_memory 0.5 4
    start_heavy e2e true
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting e2e free=0.5 level=4"
    sleep 1
    [ "$(grep -c 'heavy_run: waiting e2e' "${BATS_TEST_TMPDIR}/err.txt")" -ge 2 ]
}

@test "the lines of a wait come every 30 seconds unless told otherwise" {
    run python3 "${RUNNERS}/heavy_run.py" --help
    [[ "$output" == *"--report-seconds REPORT_SECONDS"* ]]
    [[ "$output" == *"[30.0]"* ]]
}

@test "a run waits while another heavy run entered less than the settle time ago, says why, and starts after" {
    hold_claim 1
    start_heavy build true
    kill "${RUN_PID}"; wait "${RUN_PID}" || true; RUN_PID=""
    "${HEAVY[@]}" --label build --settle-seconds 60 -- true > /dev/null 2> "${BATS_TEST_TMPDIR}/err.txt" 3>&- &
    RUN_PID=$!
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting build free=8.0 level=1 reason=settle"
    kill "${RUN_PID}"; wait "${RUN_PID}" || true; RUN_PID=""
    run heavy --label build --settle-seconds 0.5 -- true
    [ "$status" -eq 0 ]
}

@test "on a narrow line a run waits when as many heavy runs as the CPUs were let in 10 minutes ago or less, and names them" {
    fake_cores 4
    set_line narrow
    hold_claim 540 test:backend; hold_claim 540 test:backend; hold_claim 540 test:backend
    enters
    hold_claim 660 older
    enters
    hold_claim 540 test:backend
    line_waits "test:backend (9 min), test:backend (9 min), test:backend (9 min), test:backend (9 min)"
}

@test "on a narrow line heavy runs let in more than 10 minutes ago hold no run back, however many are live" {
    fake_cores 4
    set_line narrow
    hold_claim 660; hold_claim 3600; hold_claim 3600; hold_claim 3600; hold_claim 3600
    enters
}

@test "on a narrow line one CPU waits for one heavy run let in 10 minutes ago or less" {
    fake_cores 1
    set_line narrow
    hold_claim 3600
    enters
    hold_claim 540
    line_waits "other (9 min)"
}

@test "on a narrow line a heavy run whose start cannot be read counts as let in 10 minutes ago or less" {
    fake_cores 2
    set_line narrow
    hold_claim unreadable
    enters
    hold_claim unreadable
    line_waits "other (? min), other (? min)"
}

@test "on a stop line a run waits for any live heavy run, and on an under line for none" {
    fake_cores 8
    set_line stop
    hold_claim 3600
    line_waits "other (60 min)"
    release_claims
    set_line under
    hold_claim 60
    enters
}

@test "the claims of a run_bats run are not heavy runs: they do not make a run wait on a stop line" {
    set_line stop
    sleep 120 3>&- &
    HOLDER_PIDS="$!"
    printf '{"pid": %s, "parallel": 4, "started": "2026-12-07T19:00:00+09:00", "cwd": "/"}\n' "${HOLDER_PIDS}" \
        > "${CLAIMS}/${HOLDER_PIDS}.json"
    enters
}

@test "a run that waited leaves one line: when, which run and tab, the seconds in all and by reason" {
    fake_cores 2
    set_memory 1.5 1
    start_heavy test:frontend true
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting test:frontend"
    sleep 1.1
    set_line narrow
    hold_claim 60
    hold_claim 60
    set_memory 8 1
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "reason=line"
    sleep 1.1
    release_claims
    wait "${RUN_PID}"
    RUN_PID=""
    python3 - "${WAITS}" <<'PYTHON'
import json, sys
from datetime import datetime
lines = open(sys.argv[1]).read().splitlines()
assert len(lines) == 1, lines
record = json.loads(lines[0])
assert sorted(record) == ["at", "label", "reasons", "sid", "waited_seconds"], record
assert (record["label"], record["sid"]) == ("test:frontend", "ses_fixture"), record
assert datetime.fromisoformat(record["at"]).utcoffset() is not None, record
reasons = record["reasons"]
assert sorted(reasons) == ["line", "memory", "settle"], record
assert reasons["memory"] >= 1 and reasons["line"] >= 1 and reasons["settle"] == 0, record
assert record["waited_seconds"] >= 2, record
PYTHON
}

@test "a run let in at once, or after less than a second, leaves no record" {
    enters
    [ ! -e "${WAITS}" ]
    record_wait 0.9
    [ ! -e "${WAITS}" ]
    record_wait 1
    record_wait 1
    [ "$(grep -c '"label": "direct"' "${WAITS}")" -eq 2 ]
}

@test "the record of waits drops its older half when it passes 1 MB" {
    python3 -c 'for number in range(11000): print("{\"n\": %05d, \"pad\": \"%s\"}" % (number, "x" * 80))' > "${WAITS}"
    record_wait 2
    python3 - "${WAITS}" <<'PYTHON'
import os, sys
lines = open(sys.argv[1]).read().splitlines()
assert os.path.getsize(sys.argv[1]) < 1024 * 1024
assert len(lines) == 11001 - 11001 // 2, len(lines)
assert lines[0].startswith('{"n": 05500,'), lines[0]
assert lines[-2].startswith('{"n": 10999,'), lines[-2]
assert '"label": "direct"' in lines[-1], lines[-1]
PYTHON
}

@test "a record that cannot be written changes nothing about the run" {
    mkdir "${WAITS}"
    set_memory 1.5 1
    start_heavy build sh -c 'exit 6'
    wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting build"
    sleep 1.1
    set_memory 8 1
    local code=0
    wait "${RUN_PID}" || code=$?
    RUN_PID=""
    [ "${code}" -eq 6 ] || { cat "${BATS_TEST_TMPDIR}/err.txt"; false; }
    [ "$(grep -vcE '^heavy_run: (waiting|entered) ' "${BATS_TEST_TMPDIR}/err.txt")" -eq 0 ]
}

@test "without a platform folder, in CI, and inside another heavy run the command runs as it is, whatever the memory" {
    set_memory 0.1 4
    run env AGENT_PLATFORM_ROOT= python3 "${RUNNERS}/heavy_run.py" --label e2e -- sh -c 'exit 3'
    [ "$status" -eq 3 ]
    run env CI=true python3 "${RUNNERS}/heavy_run.py" --label e2e -- sh -c 'exit 4'
    [ "$status" -eq 4 ]
    run env HEAVY_RUN_ACTIVE=outer python3 "${RUNNERS}/heavy_run.py" --label e2e -- sh -c 'exit 5'
    [ "$status" -eq 5 ]
}

@test "a CI set to false or 0 is no CI: the run goes through the gate" {
    set_memory 0.1 4
    local value
    for value in false 0; do
        CI="${value}" start_heavy e2e true
        wait_for "${BATS_TEST_TMPDIR}/err.txt" "heavy_run: waiting e2e free=0.1 level=4"
        kill "${RUN_PID}"; wait "${RUN_PID}" || true; RUN_PID=""
    done
}

@test "the command of a gated run is marked as inside a heavy run, so a gate it calls does not wait for the memory" {
    cat > "${BATS_TEST_TMPDIR}/outer.sh" <<SCRIPT
echo "inside=\${HEAVY_RUN_ACTIVE}"
printf '{"free_gb": 0.1, "level": 4}\n' > "${HEAVY_RUN_MEMORY_FILE}"
python3 "${RUNNERS}/heavy_run.py" --label inner -- sh -c 'exit 8'
SCRIPT
    run heavy --label outer -- sh "${BATS_TEST_TMPDIR}/outer.sh"
    [ "$status" -eq 8 ]
    [[ "$output" == *"inside=outer"* ]]
    [[ "$output" != *"heavy_run: waiting"* ]]
}

@test "a memory that cannot be read runs the command without waiting, and says so" {
    rm "${HEAVY_RUN_MEMORY_FILE}"
    run heavy --label e2e -- sh -c 'exit 9'
    [ "$status" -eq 9 ]
    [[ "$output" == *"heavy_run: the memory cannot be read, so e2e runs without waiting"* ]]
}

@test "a command that is not found or cannot run exits 127 or 126, with and without the gate" {
    run -127 heavy --label e2e -- no-such-command-here
    run -127 env AGENT_PLATFORM_ROOT= python3 "${RUNNERS}/heavy_run.py" --label e2e -- no-such-command-here
    : > "${BATS_TEST_TMPDIR}/not-executable"
    run -126 heavy --label e2e -- "${BATS_TEST_TMPDIR}/not-executable"
}

@test "a terminate to the run goes on to the command, and the claim is gone after" {
    start_heavy e2e sh -c "echo \$\$ > '${BATS_TEST_TMPDIR}/pid'; sleep 60"
    local count
    for count in $(seq 200); do
        if [ -s "${BATS_TEST_TMPDIR}/pid" ]; then break; fi
        sleep 0.1
    done
    [ -s "${BATS_TEST_TMPDIR}/pid" ]
    kill -TERM "${RUN_PID}"
    local code=0
    wait "${RUN_PID}" || code=$?
    RUN_PID=""
    [ "${code}" -eq 143 ]
    [ -z "$(ls "${CLAIMS}"/*.json 2>/dev/null)" ]
}

@test "the claim of a gone run is removed by the next, and a missing label or command is a usage error" {
    printf '{"pid": 99999999, "parallel": 1, "label": "gone", "started": "2026-12-07T19:00:00+09:00"}\n' \
        > "${CLAIMS}/99999999.json"
    run heavy --label e2e -- true
    [ "$status" -eq 0 ]
    [ ! -e "${CLAIMS}/99999999.json" ]
    run heavy --label e2e
    [ "$status" -eq 2 ]
    run heavy -- true
    [ "$status" -eq 2 ]
}

# set_limits <line...> — the machine's settings of the time limit.
set_limits() {
    mkdir -p "${AGENT_PLATFORM_ROOT}/config/platform"
    printf '%s\n' "$@" > "${AGENT_PLATFORM_ROOT}/config/platform/heavy-run.toml"
}

# ended <pid file...> — each process named has ended (one nothing has waited for yet counts), within 5 seconds.
ended() {
    local file pid state count
    for file in "$@"; do
        pid="$(cat "${file}")"
        for count in $(seq 50); do
            state="$(ps -o stat= -p "${pid}" 2>/dev/null || true)"
            if [ -z "${state}" ] || [[ "${state}" == Z* ]]; then continue 2; fi
            sleep 0.1
        done
        echo "still running: ${file} ${pid}"
        return 1
    done
}

# end_of_run — the exit code of the run left in the background.
end_of_run() {
    local code=0
    wait "${RUN_PID}" || code=$?
    RUN_PID=""
    return "${code}"
}

@test "a command past its limit is stopped with its children and grandchildren and nothing else, and gives its place back" {
    local tmp="${BATS_TEST_TMPDIR}"
    cat > "${tmp}/tree.sh" <<SCRIPT
echo \$\$ > '${tmp}/command.pid'
sh -c 'echo \$\$ > "${tmp}/child.pid"; sleep 30 & echo \$! > "${tmp}/grandchild.pid"; wait' &
wait
SCRIPT
    "${HEAVY[@]}" --label endless --limit-minutes 0.04 --settle-seconds 0 -- sh "${tmp}/tree.sh" \
        > "${tmp}/out.txt" 2> "${tmp}/err.txt" 3>&- &
    RUN_PID=$!
    wait_for "${tmp}/command.pid" ""
    set_line stop
    run heavy --label build --settle-seconds 0 -- sh -c 'exit 7'
    [ "$status" -eq 7 ]
    [[ "$output" == *"reason=line behind=endless (0 min, 1 min left)"* ]] || { echo "$output"; false; }
    local code=0
    end_of_run || code=$?
    [ "${code}" -eq 124 ] || { echo "${code}"; cat "${tmp}/err.txt"; false; }
    local line="heavy_run: endless passed its time limit of 0.04 min and is stopped; give a run known to take longer --limit-minutes N"
    [ "$(cat "${tmp}/err.txt")" = "${line}" ] || { cat "${tmp}/err.txt"; false; }
    ended "${tmp}/command.pid" "${tmp}/child.pid" "${tmp}/grandchild.pid"
    [ -z "$(ls "${CLAIMS}"/*.json 2>/dev/null)" ]
}

@test "a process that ignores the terminate is killed after the grace" {
    local tmp="${BATS_TEST_TMPDIR}"
    run heavy --label deaf --limit-minutes 0.03 --stop-grace-seconds 0.5 -- \
        sh -c "sh -c 'trap \"\" TERM; echo \$\$ > \"${tmp}/deaf.pid\"; exec sleep 30' > /dev/null 2>&1 & wait"
    [ "$status" -eq 124 ] || { echo "$output"; false; }
    ended "${tmp}/deaf.pid"
}

@test "a command that was paused when its limit came is let go on, so it can end by its own handler" {
    local tmp="${BATS_TEST_TMPDIR}"
    run heavy --label paused --limit-minutes 0.03 --stop-grace-seconds 5 -- \
        sh -c "trap 'echo ended > \"${tmp}/handled\"; exit 0' TERM; kill -STOP \$\$; sleep 30"
    [ "$status" -eq 124 ] || { echo "$output"; false; }
    [ "$(cat "${tmp}/handled")" = ended ] || { echo "$output"; false; }
}

@test "a process beside the command is left running when the command is stopped" {
    sleep 30 3>&- &
    local beside=$!
    HOLDER_PIDS="${HOLDER_PIDS} ${beside}"
    run heavy --label endless --limit-minutes 0.01 -- sleep 30
    [ "$status" -eq 124 ] || { echo "$output"; false; }
    kill -0 "${beside}"
}

@test "an id the system has given to another process since is not one of the command's" {
    run env PYTHONPATH="${RUNNERS}" PYTHONDONTWRITEBYTECODE=1 python3 - <<'PYTHON'
from time_limit import _Row, _tree_of
rows = [_Row(10, 1, "S", "then"), _Row(11, 10, "S", "then"), _Row(20, 1, "S", "now"), _Row(21, 20, "S", "now"),
        _Row(12, 11, "Z", "then")]
print(sorted(_tree_of(rows, {10: "then", 20: "then"})))
PYTHON
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ "$output" = "[10, 11]" ] || { echo "$output"; false; }
}

@test "the machine's default_limit_minutes is the limit of a run that asks for none, and --limit-minutes wins over it" {
    set_limits 'default_limit_minutes = 0.01'
    run heavy --label endless -- sleep 30
    [ "$status" -eq 124 ] || { echo "$output"; false; }
    [[ "$output" == *"endless passed its time limit of 0.01 min"* ]] || { echo "$output"; false; }
    run heavy --label long --limit-minutes 5 -- sh -c 'sleep 1.5; exit 7'
    [ "$status" -eq 7 ] || { echo "$output"; false; }
    [[ "$output" != *"time limit"* ]]
}

@test "the claim says the limit of the run, 60 minutes unless asked or set otherwise" {
    local read_claim="for i in \$(seq 50); do grep -qs command_pid '${CLAIMS}'/*.json && break; sleep 0.1; done; cat '${CLAIMS}'/*.json"
    run heavy --label build -- sh -c "${read_claim}"
    [[ "$output" == *'"limit_minutes": 60.0'* ]] || { echo "$output"; false; }
    run heavy --label build --settle-seconds 0 --limit-minutes 90 -- sh -c "${read_claim}"
    [[ "$output" == *'"limit_minutes": 90.0'* ]] || { echo "$output"; false; }
}

@test "a run from a folder under no_limit_under, or in a remote-run worktree, has no limit" {
    local tmp="${BATS_TEST_TMPDIR}"
    mkdir -p "${tmp}/free/inside" "${tmp}/clone.worktrees/remote-run/build-abc/inside"
    set_limits 'default_limit_minutes = 0.01' "no_limit_under = [\"${tmp}/free\"]"
    local folder
    for folder in "${tmp}/free" "${tmp}/free/inside" "${tmp}/clone.worktrees/remote-run/build-abc/inside"; do
        cd "${folder}"
        run heavy --label long --settle-seconds 0 -- sh -c "sleep 1; cat '${CLAIMS}'/*.json; exit 7"
        [ "$status" -eq 7 ] || { echo "${folder}: $output"; false; }
        [[ "$output" != *limit_minutes* ]] || { echo "${folder}: $output"; false; }
    done
}

@test "a settings file that cannot be read gives no limit and is said in one line" {
    local content
    for content in 'default_limit_minutes =' 'default_limit_minutes = "60"' 'default_limit_minutes = 0' \
        'no_limit_under = ["relative/folder"]' 'no_limit_under = "/one"' 'default_limit_minute = 5'; do
        set_limits "${content}"
        run heavy --label e2e --settle-seconds 0 -- sh -c 'exit 7'
        [ "$status" -eq 7 ] || { echo "${content}: $output"; false; }
        [ "${#lines[@]}" -eq 1 ] || { echo "${content}: $output"; false; }
        [[ "$output" == "heavy_run: ${AGENT_PLATFORM_ROOT}/config/platform/heavy-run.toml cannot be read ("*"), so this run has no time limit" ]] \
            || { echo "${content}: $output"; false; }
    done
}

@test "a run that does not pass the gate has no limit, and a limit that is no number over 0 is a usage error" {
    run env CI=true "${HEAVY[@]}" --label e2e --limit-minutes 0.001 -- sh -c 'sleep 0.5; exit 3'
    [ "$status" -eq 3 ] || { echo "$output"; false; }
    run env HEAVY_RUN_ACTIVE=outer "${HEAVY[@]}" --label e2e --limit-minutes 0.001 -- sh -c 'sleep 0.5; exit 4'
    [ "$status" -eq 4 ] || { echo "$output"; false; }
    local limit
    for limit in 0 -1 nan inf; do
        run heavy --label e2e --limit-minutes "${limit}" -- true
        [ "$status" -eq 2 ] || { echo "${limit}: $output"; false; }
    done
}
