#!/usr/bin/env bats
# setup-branch-protection.sh against a `gh` of the test's own; nothing reaches GitHub.

load helpers

setup() {
    REPO="${BATS_TEST_TMPDIR}/repo"
    CALLS="${BATS_TEST_TMPDIR}/calls"
    BODIES="${BATS_TEST_TMPDIR}/bodies"
    mkdir -p "${REPO}/.tooling/github" "${REPO}/.tooling/repo" "${BATS_TEST_TMPDIR}/bin" "${BODIES}"
    cp "${TEMPLATE_ROOT}/_core/.tooling/github/setup-branch-protection.sh" "${REPO}/.tooling/github/"
    git init -q "${REPO}"
    git -C "${REPO}" remote add origin "git@github-alias:owner-a/name.one.git"
    cat > "${BATS_TEST_TMPDIR}/bin/gh" <<'GH'
#!/usr/bin/env bash
echo "$*" >> "${CALLS}"
case "$*" in
    *"-X PUT"*)
        branch="${4%/protection}"
        cat > "${BODIES}/${branch##*/}.json"
        exit "${GH_PUT_EXIT:-0}" ;;
    *) printf '%s\n' ${GH_BRANCHES-main develop feature/x} ;;
esac
GH
    chmod +x "${BATS_TEST_TMPDIR}/bin/gh"
    export CALLS BODIES PATH="${BATS_TEST_TMPDIR}/bin:${PATH}"
    unset GITHUB_OWNER GITHUB_REPO
    cd "${REPO}" || return 1
}

# protect — run the script as `task setup:branch-protection` does, with no argument.
protect() {
    run bash .tooling/github/setup-branch-protection.sh
}

# field <branch> <python expression of `body`> — a value of the protection sent for a branch.
field() {
    python3 -c "import json,sys; body=json.load(open(sys.argv[1])); print($2)" "${BODIES}/$1.json"
}

@test "main and develop of origin's repository require a pull request and gates, and refuse force push and deletion" {
    protect
    [ "${status}" -eq 0 ]
    grep -qF -- "-X PUT repos/owner-a/name.one/branches/main/protection" "${CALLS}"
    grep -qF -- "-X PUT repos/owner-a/name.one/branches/develop/protection" "${CALLS}"
    for branch in main develop; do
        [ "$(field "${branch}" 'body["required_pull_request_reviews"]["required_approving_review_count"]')" = "0" ]
        [ "$(field "${branch}" '[c["context"] for c in body["required_status_checks"]["checks"]]')" = "['gates']" ]
        [ "$(field "${branch}" 'body["enforce_admins"], body["restrictions"]')" = "True None" ]
        [ "$(field "${branch}" 'body["allow_force_pushes"], body["allow_deletions"]')" = "False False" ]
    done
}

@test "a second run sends the same protection" {
    protect
    cp "${BODIES}/main.json" "${BATS_TEST_TMPDIR}/first.json"
    protect
    [ "${status}" -eq 0 ]
    cmp "${BATS_TEST_TMPDIR}/first.json" "${BODIES}/main.json"
}

@test "ci_shards makes every shard's check required" {
    echo "ci_shards: 3" > .tooling/repo/repo-choices.yaml
    protect
    [ "${status}" -eq 0 ]
    [ "$(field main '[c["context"] for c in body["required_status_checks"]["checks"]]')" \
        = "['gates (1/3)', 'gates (2/3)', 'gates (3/3)']" ]
}

@test "the repository named in GITHUB_OWNER and GITHUB_REPO comes before origin" {
    GITHUB_OWNER=owner-b GITHUB_REPO=other protect
    [ "${status}" -eq 0 ]
    grep -qF -- "-X PUT repos/owner-b/other/branches/main/protection" "${CALLS}"
    run grep -F "owner-a" "${CALLS}"
    [ "${status}" -eq 1 ]
}

@test "a branch the repository does not have is skipped, and with neither the run fails" {
    GH_BRANCHES="main" protect
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"no branch develop"* ]]
    [ ! -e "${BODIES}/develop.json" ]

    GH_BRANCHES="trunk" protect
    [ "${status}" -eq 1 ]
}

@test "a refusal of GitHub fails the run, and a repository that cannot be named stops with 2" {
    GH_PUT_EXIT=1 protect
    [ "${status}" -ne 0 ]

    git remote remove origin
    protect
    [ "${status}" -eq 2 ]
}
