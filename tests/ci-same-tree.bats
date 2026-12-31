#!/usr/bin/env bats
# Tests for the shipped ci.yml skipping its gates after a push that brings only what they passed on the pull request.
# GitHub is a `gh` of the test's own on PATH, which answers from files; no test asks the real one.

load helpers

SAME_TREE="${BATS_TEST_DIRNAME}/../_core/.tooling/runners/same_tree.py"
TEMPLATE_CI_YML="${BATS_TEST_DIRNAME}/../_core/.github/workflows/ci.yml"

setup() {
    ANSWERS="${BATS_TEST_TMPDIR}/answers"
    mkdir -p "${ANSWERS}" "${BATS_TEST_TMPDIR}/bin"
    cat > "${BATS_TEST_TMPDIR}/bin/gh" <<'EOF'
#!/usr/bin/env bash
[ "$1" = api ] && [ "$#" -eq 2 ] || { echo "gh: not a plain GET: $*" >&2; exit 1; }
case "$2" in
    repos/o/r/commits/pushed/pulls\?*) file=pulls ;;
    repos/o/r/git/commits/pushed) file=pushed ;;
    repos/o/r/git/commits/head) file=head ;;
    repos/o/r/commits/head/check-runs\?per_page=100\&page=*) file="checks-${2##*=}" ;;
    *) file=unknown ;;
esac
[ -f "${ANSWERS}/${file}" ] || { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
cat "${ANSWERS}/${file}"
EOF
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
    export ANSWERS PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
    # A run of this suite on Actions has these set for its own job.
    export GITHUB_EVENT_NAME=push GITHUB_REPOSITORY=o/r GITHUB_SHA=pushed TEST_SHARD='' TEST_SELECT=''
    export GITHUB_OUTPUT="${BATS_TEST_TMPDIR}/output" GITHUB_STEP_SUMMARY="${BATS_TEST_TMPDIR}/summary"
    pulls "$(pull 7 pushed)"
    tree pushed t1
    tree head t1
    checks 1 "$(check 1 gates success)"
}

# pull <number> <merge commit> [<merged_at, as JSON>]
pull() {
    printf '{"number":%s,"merge_commit_sha":"%s","merged_at":%s,"head":{"sha":"head"}}' \
        "$1" "$2" "${3:-\"2027-01-01T00:00:00Z\"}"
}

# check <id> <name> <conclusion, or null> [<app>]
check() {
    local conclusion="\"$3\"" status=completed
    if [ "$3" = null ]; then conclusion=null status=in_progress; fi
    printf '{"id":%s,"name":"%s","status":"%s","conclusion":%s,"app":{"slug":"%s"}}' \
        "$1" "$2" "${status}" "${conclusion}" "${4:-github-actions}"
}

join() { local IFS=,; echo "$*"; }
pulls() { echo "[$(join "$@")]" > "${ANSWERS}/pulls"; }
tree() { echo "{\"tree\":{\"sha\":\"$2\"}}" > "${ANSWERS}/$1"; }
# checks <page> <check>...
checks() { local page="$1"; shift; echo "{\"check_runs\":[$(join "$@")]}" > "${ANSWERS}/checks-${page}"; }

# judged <true|false> <words of the reason> — run the step and hold its exit code, output, log and summary.
judged() {
    rm -f "${GITHUB_OUTPUT}" "${GITHUB_STEP_SUMMARY}"
    run python3 -B "${SAME_TREE}"
    local way='the gates run'
    if [ "$1" = true ]; then way='the gates are skipped'; fi
    [ "$status" -eq 0 ] || { echo "exit ${status}: ${output}"; return 1; }
    [[ "$output" == "same-tree: ${way}: "*"$2"* ]] || { echo "${output}"; return 1; }
    [ "${#lines[@]}" -eq 1 ] || { echo "${output}"; return 1; }
    [ "$(cat "${GITHUB_OUTPUT}")" = "same=$1" ] || { cat "${GITHUB_OUTPUT}"; return 1; }
    [ "$(cat "${GITHUB_STEP_SUMMARY}")" = "${output}" ] || { cat "${GITHUB_STEP_SUMMARY}"; return 1; }
}

@test "the same tree and passed gates skip the gates, with the skipped run of the branch's own push beside them" {
    pulls "$(pull 6 other null)" "$(pull 7 pushed)"
    checks 1 "$(check 1 gates success)" "$(check 2 gates skipped)" "$(check 3 gates neutral)" \
        "$(check 4 lint failure)" "$(check 5 gates failure other-app)"
    judged true 'pull request #7'
}

@test "with shards every gates check of the count has to have passed, on any page" {
    export TEST_SHARD=2/3
    # 99 other runs beside the first gates make a full page of 100.
    local others
    others="$(printf '{"id":%s,"name":"lint","conclusion":"success","app":{"slug":"github-actions"}},' $(seq 100 198))"
    checks 1 "$(check 1 'gates (1/3)' success)" "${others%,}"
    checks 2 "$(check 2 'gates (2/3)' success)" "$(check 3 'gates (3/3)' success)" "$(check 4 gates skipped)"
    judged true 'pull request #7'
    checks 2 "$(check 2 'gates (2/3)' success)" "$(check 3 'gates (3/3)' failure)"
    judged false 'gates (3/3)'
    rm "${ANSWERS}/checks-2"
    judged false 'gh api failed'
}

@test "another tree, no pull request, two of them or one that was not merged run the gates" {
    tree head t2
    judged false 'the tree differs'
    tree head t1
    pulls
    judged false '0 merged pull requests'
    pulls "$(pull 7 pushed null)"
    judged false '0 merged pull requests'
    pulls "$(pull 7 other)"
    judged false '0 merged pull requests'
    pulls "$(pull 7 pushed)" "$(pull 8 pushed)"
    judged false '2 merged pull requests'
}

@test "a gates check that is red, still running, only skipped or neutral, or one of too few runs the gates" {
    checks 1 "$(check 1 gates failure)"
    judged false 'is failure'
    checks 1 "$(check 1 gates success)" "$(check 2 gates cancelled)"
    judged false 'is cancelled'
    checks 1 "$(check 2 gates null)" "$(check 1 gates success)"
    judged false 'is in_progress'
    checks 1 "$(check 1 gates skipped)"
    judged false 'no result'
    checks 1 "$(check 1 gates neutral)"
    judged false 'no result'
    checks 1 "$(check 1 gates success other-app)"
    judged false 'no result'
    export TEST_SHARD=1/2
    checks 1 "$(check 1 'gates (1/2)' success)" "$(check 2 'gates (2/2)' skipped)"
    judged false 'gates (2/2)'
    checks 1 "$(check 1 'gates (1/2)' success)"
    judged false 'gates (2/2)'
    checks 1 "$(check 1 'gates (1/2)' success)" "$(check 2 'gates (2/2)' success)" "$(check 3 gates failure)"
    judged false 'gates on the pull request'
}

@test "an API that fails, answers no JSON or another shape runs the gates and the step still exits 0" {
    rm "${ANSWERS}/pulls"
    judged false 'gh api failed: gh: Not Found (HTTP 404)'
    echo '<html>busy</html>' > "${ANSWERS}/pulls"
    judged false 'not JSON'
    echo '{"message":"Resource not accessible by integration"}' > "${ANSWERS}/pulls"
    judged false 'another shape'
    pulls "$(pull 7 pushed)"
    echo '{}' > "${ANSWERS}/pushed"
    echo '{}' > "${ANSWERS}/head"
    judged false 'another shape'
    tree pushed ''
    tree head ''
    judged false 'another shape'
    tree pushed t1
    tree head t1
    echo '{"message":"Server Error"}' > "${ANSWERS}/checks-1"
    judged false 'another shape'
}

@test "a gh that does not answer is not waited for past the limit" {
    printf '#!/usr/bin/env bash\nexec sleep 20\n' > "${BATS_TEST_TMPDIR}/bin/gh"
    run python3 -B -c 'import sys; sys.path.insert(0, sys.argv[1]); import same_tree
same_tree.API_TIMEOUT_SECONDS = 1
print(same_tree.judge({"GITHUB_EVENT_NAME": "push"}, same_tree.ask_github))' "$(dirname "${SAME_TREE}")"
    [ "$status" -eq 0 ] || { echo "${output}"; false; }
    [[ "$output" == *"same=False"*"did not answer within 1 s"* ]] || { echo "${output}"; false; }
}

@test "an event that is no push, or a push that selects every test, runs the gates without asking GitHub" {
    rm "${BATS_TEST_TMPDIR}/bin/gh"
    printf '#!/usr/bin/env bash\necho asked >> "%s"\n' "${BATS_TEST_TMPDIR}/asked" > "${BATS_TEST_TMPDIR}/bin/gh"
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
    for event in pull_request workflow_dispatch schedule; do
        GITHUB_EVENT_NAME="${event}" judged false "the event is ${event}"
    done
    TEST_SELECT=all judged false 'selects every test'
    [ ! -e "${BATS_TEST_TMPDIR}/asked" ]
}

# gates_job — the lines of the gates job of the shipped ci.yml.
gates_job() { awk '/^  gates:$/ { job = 1; next } job && /^  [^ ]/ { exit } job' "${TEMPLATE_CI_YML}"; }

@test "the comparison follows the checkout, cannot turn the job red, and every later step is skipped on the same content" {
    # One line for each step: its place, whether it is the comparison, and whether it carries the skip.
    steps="$(gates_job | awk -v skip="        if: steps.same-tree.outputs.same != 'true'" '
        function step() { if (n) print n, (same ? "compare" : checkout ? "checkout" : "other"), (skipped ? "skipped" : "always") }
        /^      - / { step(); n++; same = skipped = checkout = 0 }
        /actions\/checkout@/ { checkout = 1 }
        /^        id: same-tree$/ { same = 1 }
        $0 == skip { skipped = 1 }
        END { step() }')"
    expected="$(printf '1 checkout always\n2 compare always\n'; for n in $(seq 3 "$(wc -l <<<"${steps}")"); do echo "${n} other skipped"; done)"
    [ "${steps}" = "${expected}" ] || { echo "${steps}"; false; }
    [ "$(wc -l <<<"${steps}")" -ge 6 ] || { echo "${steps}"; false; }
    gates_job | grep -qE '^        continue-on-error: true$'
    gates_job | grep -qE '^        run: python3 \.tooling/runners/same_tree\.py$'
}

@test "the gates job may read contents, pull requests and checks, and write nothing" {
    permissions="$(gates_job | awk '/^    permissions:$/ { block = 1; next } block && !/^      / { exit } block')"
    [ "${permissions}" = "$(printf '      contents: read\n      pull-requests: read\n      checks: read')" ] \
        || { echo "${permissions}"; false; }
    ! grep -qE ': write$' "${TEMPLATE_CI_YML}"
}
