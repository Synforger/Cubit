#!/usr/bin/env bats
# doctor.sh against commands of the test's own.

load helpers

setup() {
    mk_derived_repo
    cp "${TEMPLATE_ROOT}/_core/.tooling/local-ci/doctor.sh" .tooling/local-ci/
    printf '%s\n' '# floors' 'fake-new: ">=2.4"   # a comment' 'fake-old: ">=10.0"' 'fake-silent: ">=1.0"' \
        'pin-same: "1.5.0"' 'pin-older: "1.5.0"' 'pin-newer: "1.5.0"' 'fake-absent: ">=1.0"' > .tooling/repo/versions.yaml
    mkdir "${BATS_TEST_TMPDIR}/bin"
    fake_command fake-new "fake-new version 2.10.1 (build 7)"
    fake_command fake-old "v9.12.0"
    fake_command pin-same "1.5.0"
    fake_command pin-older "1.4.9"
    fake_command pin-newer "1.5.1"
    fake_command fake-silent "no number here"
}

# fake_command <name> <what --version prints>
fake_command() {
    printf '#!/bin/sh\necho "%s"\n' "$2" > "${BATS_TEST_TMPDIR}/bin/$1"
    chmod +x "${BATS_TEST_TMPDIR}/bin/$1"
}

@test "each entry is OK, TOO OLD or MISSING, the last line counts them, and the run exits 0" {
    run env PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" bash .tooling/local-ci/doctor.sh
    [ "${status}" -eq 0 ]
    [[ "${output}" == *"OK       fake-new 2.10.1 (wants 2.4 or newer)"* ]] || return 1
    [[ "${output}" == *"TOO OLD  fake-old 9.12.0 (wants 10.0 or newer)"* ]] || return 1
    [[ "${output}" == *"TOO OLD  fake-silent: cannot read a version"* ]] || return 1
    [[ "${output}" == *"MISSING  fake-absent (wants 1.0 or newer): brew install fake-absent"* ]] || return 1
    [ "${lines[${#lines[@]} - 1]}" = "doctor: 2 OK, 4 TOO OLD, 1 MISSING" ]
}

@test "an exact version is OK only as written, older or newer is TOO OLD with both versions" {
    run env PATH="${BATS_TEST_TMPDIR}/bin:${PATH}" bash .tooling/local-ci/doctor.sh
    [[ "${output}" == *"OK       pin-same 1.5.0 (pinned to 1.5.0)"* ]] || return 1
    [[ "${output}" == *"TOO OLD  pin-older 1.4.9 (pinned to 1.5.0)"* ]] || return 1
    [[ "${output}" == *"TOO OLD  pin-newer 1.5.1 (pinned to 1.5.0)"* ]] || return 1
}
