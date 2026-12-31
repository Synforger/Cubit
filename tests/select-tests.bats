#!/usr/bin/env bats
# Tests for the selection of the tests a change needs (_core/.tooling/runners/select_tests.py), in throwaway
# repositories of two areas, `app` and `lib`, each with its own origin.

load helpers

setup() {
    mk_select_repo
}

@test "a change of documents only selects no test" {
    echo 'more' >> README.md
    echo 'more' >> docs/guide.md
    select_report
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ]
    [[ "$output" == *"not-selected: 3"* ]]
}

@test "a change of one area selects that area's tests and no other" {
    echo 'x = 2' > app/main.py
    select_report
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=2" ]
    [ "${lines[1]}" = "app/tests/a.bats" ]
    [ "${lines[2]}" = "app/tests/b.bats" ]
    [[ "$output" != *"lib/tests/c.bats"* ]]
}

@test "a test file selects its area, and a deleted one does too" {
    echo '# more' >> lib/tests/c.bats
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=lib/contracts.txt files=1" ]
    rm lib/tests/c.bats
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=lib/contracts.txt files=0" ]
}

@test "a change is read against the base branch: committed, staged and unstaged work all count" {
    echo 'x = 2' > app/main.py
    git add app/main.py
    commit_all "app change"
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=2" ]
    echo 'y = 2' > lib/core.py
    git add lib/core.py
    select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
}

@test "a new file that git has not seen counts" {
    echo 'w = 1' > lib/new.py
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=lib/contracts.txt files=1" ]
}

@test "a base branch the repository chooses is the one compared with" {
    git push -q origin develop:trunk
    printf 'base_branch: "trunk"\n' > .tooling/repo/repo-choices.yaml
    git add .tooling/repo/repo-choices.yaml
    commit_all "choose trunk"
    git push -q origin feature/work:trunk
    select_report
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ]
}

@test "a shared fixture, the area declaration and the selection declaration select every test" {
    local path
    for path in tests/helpers.bash .tooling/repo/test-areas.txt .tooling/repo/test-select.txt \
                Taskfile.yml .tooling/runners/run_bats.py; do
        mkdir -p "$(dirname "${path}")"
        echo "# changed" >> "${path}"
        select_report
        [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ] \
            || { echo "${path}: ${output}"; return 1; }
        git stash -q -u
    done
}

@test "a code path no area holds selects every test and is named" {
    echo 'z = 2' > src/app.py
    select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    [[ "$output" == *"undeclared: src/app.py"* ]]
}

@test "a base branch that cannot be fetched selects every test and says why" {
    git remote set-url origin "${BATS_TEST_TMPDIR}/no-such-origin.git"
    echo '# more' >> README.md
    select_report
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    [[ "$output" == *"note: could not fetch origin/develop"* ]]
}

@test "TEST_SELECT=all selects every test, even for a change of documents" {
    echo 'more' >> README.md
    TEST_SELECT=all select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
}

@test "TEST_BASE names the commit a change is read from, with no fetch and whatever the base branch is" {
    echo 'x = 2' > app/main.py
    git add app/main.py
    commit_all "app change"
    echo 'y = 2' > lib/core.py
    git add lib/core.py
    commit_all "lib change"
    select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    git remote set-url origin "${BATS_TEST_TMPDIR}/no-such-origin.git"
    TEST_BASE="$(git rev-parse HEAD~1)" select_report
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "test-select: kind=part areas=lib/contracts.txt files=1" ]
    [[ "$output" != *"note:"* ]]
    TEST_BASE="$(git rev-parse HEAD)" select_report
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ]
    TEST_BASE="$(git rev-parse HEAD~1)" select_report --line
    [ "$output" = "test-select: kind=part areas=lib/contracts.txt files=1" ]
}

@test "a TEST_BASE that is all zeros or that this clone does not hold selects every test and says why" {
    echo 'more' >> README.md
    TEST_BASE=0000000000000000000000000000000000000000 select_report
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    [[ "$output" == *"note: the run starts from no commit"* ]]
    TEST_BASE=1234567890123456789012345678901234567890 select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    [[ "$output" == *"note: no commit 1234567890123456789012345678901234567890 here"* ]]
}

@test "without TEST_BASE, or with it empty, the change is read against the base branch as before, and TEST_SELECT=all wins over it" {
    echo 'more' >> README.md
    TEST_BASE= select_report
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ]
    TEST_BASE="$(git rev-parse HEAD)" TEST_SELECT=all select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
}

@test "an input declared for an area makes a change there run that area" {
    mkdir -p shared
    echo 'v = 1' > shared/util.py
    select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    [[ "$output" == *"undeclared: shared/util.py"* ]]
    echo 'input app/contracts.txt | shared/**' >> .tooling/repo/test-select.txt
    commit_all "declare the input"
    git push -q origin HEAD:develop
    echo 'v = 2' > shared/util.py
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=2" ]
}

@test "--files prints only the test files, and nothing for a change that needs none" {
    echo 'x = 2' > app/main.py
    select_report --files
    [ "${lines[0]}" = "app/tests/a.bats" ]
    [ "${#lines[@]}" -eq 2 ]
    git checkout -q -- app/main.py
    echo 'more' >> README.md
    select_report --files
    [ -z "$output" ]
}

@test "a declaration this cannot read, and a repository with no area, stop with exit 2 and say where" {
    echo 'all Taskfile.yml' >> .tooling/repo/test-select.txt
    select_report
    [ "$status" -eq 2 ]
    [[ "$output" == *"test-select.txt:"*"not \`<what> | <globs>\`"* ]]
    git checkout -q -- .tooling/repo/test-select.txt
    : > .tooling/repo/test-areas.txt
    select_report
    [ "$status" -eq 2 ]
    [[ "$output" == *"no area declared"* ]]
}

@test "without a declaration of what decides, any path no area holds selects every test" {
    rm .tooling/repo/test-select.txt
    commit_all "no declaration"
    git update-ref refs/remotes/origin/develop HEAD
    echo '# more' >> README.md
    select_report
    [ "${lines[0]}" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
    [[ "$output" == *"undeclared: README.md"* ]]
}

# The template's own shape: one area whose base is the root, as in the template's .tooling/repo/test-areas.txt.
@test "the paths a reader found to select no test at all each select a test" {
    printf '%s\n' 'tests/contracts.txt | . | tests/**/*.bats' > .tooling/repo/test-areas.txt
    printf '# table\n' > tests/contracts.txt
    write_bats tests/clean.bats true
    commit_all "one area at the root"
    git push -q origin HEAD:develop
    local path
    for path in _core/.tooling/local-ci/clean.sh _core/scripts/init.py _core/.tooling/Taskfile.yml tests/clean.bats \
                tests/helpers.bash src/app.py .tooling/local-ci/check_paths_list.py; do
        mkdir -p "$(dirname "${path}")"
        echo "# changed" >> "${path}"
        select_report
        [[ "${lines[0]}" == "test-select: kind=all areas=tests/contracts.txt files=1" ]] \
            || { echo "${path}: ${output}"; return 1; }
        git stash -q -u
    done
}

@test "in a new worktree the selection and the run need no setup command" {
    git worktree add -q -b feature/second "${BATS_TEST_TMPDIR}/second" develop
    cd "${BATS_TEST_TMPDIR}/second"
    echo 'x = 2' > app/main.py
    run bash -c 'python3 .tooling/runners/select_tests.py | python3 .tooling/runners/run_bats.py --limit 5 --selection -'
    [ "$status" -eq 0 ]
    [[ "$output" == "test-select: kind=part areas=app/contracts.txt files=2"* ]]
    [[ "$output" == *"bats: kind=part files=2 not-selected=1 red=0"* ]]
    [ ! -d .git ]
}

@test "--line prints the one line only, and does not fetch: it answers with the network cut" {
    echo 'x = 2' > app/main.py
    git remote set-url origin "${BATS_TEST_TMPDIR}/no-such-origin.git"
    select_report --line
    [ "$status" -eq 0 ]
    [ "$output" = "test-select: kind=part areas=app/contracts.txt files=2" ]
}

@test "--line compares with the base branch this clone has, and reads all when it has none" {
    echo 'more' >> README.md
    git remote set-url origin "${BATS_TEST_TMPDIR}/no-such-origin.git"
    select_report --line
    [ "$output" = "test-select: kind=none areas=- files=0" ]
    git update-ref -d refs/remotes/origin/develop
    select_report --line
    [ "$output" = "test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3" ]
}

@test "the shipped test-select-command runs --line from a repository's root" {
    cp "${TEMPLATE_ROOT}/_core/.tooling/repo/test-select-command" .tooling/repo/
    commit_all "take the command"
    git push -q origin HEAD:develop
    echo 'x = 2' > app/main.py
    run bash -c "$(cat .tooling/repo/test-select-command)"
    [ "$status" -eq 0 ]
    [ "$output" = "test-select: kind=part areas=app/contracts.txt files=2" ]
}

@test "an area written from the root is found by its test files and inputs, not by every path" {
    mkdir -p root-tests
    printf '# table\n' > root-contracts.txt
    write_bats root-tests/r.bats true
    printf '%s\n' 'root-contracts.txt | . | root-tests/*.bats' >> .tooling/repo/test-areas.txt
    printf '%s\n' 'docs | **/*.md' >> .tooling/repo/test-select.txt
    commit_all "declare an area written from the root"
    git push -q origin HEAD:develop
    echo 'x = 2' > app/main.py
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=2" ]
    [[ "$output" != *"root-tests/r.bats"* ]]
    echo '# more' >> README.md
    git checkout -q -- app/main.py
    select_report
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ]
    echo '# more' >> root-tests/r.bats
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=root-contracts.txt files=1" ]
    git checkout -q -- root-tests/r.bats
    echo 'input root-contracts.txt | shared/**' >> .tooling/repo/test-select.txt
    commit_all "declare the input"
    git push -q origin HEAD:develop
    mkdir -p shared
    echo 'v = 1' > shared/util.py
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=root-contracts.txt files=1" ]
}

# publish_app_rows <row>... — app's table holds these rows on the base branch; back on the feature branch after.
publish_app_rows() {
    printf '%s\n' '# table' "$@" > app/contracts.txt
    commit_all "rows of the app table"
    git push -q origin HEAD:develop
}

ROW_A='main.py | tests/a.bats | A starts.'
ROW_B='main.py | tests/b.bats | B starts.'
EVERY_TEST='test-select: kind=all areas=app/contracts.txt,lib/contracts.txt files=3'

@test "a row added to a table selects the one test file it names, and says which row" {
    publish_app_rows "${ROW_A}"
    echo "${ROW_B}" >> app/contracts.txt
    select_report
    [ "$status" -eq 0 ]
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=1" ] || { echo "$output"; false; }
    [ "${lines[1]}" = "app/tests/b.bats" ]
    [[ "$output" == *"note: app/contracts.txt: added line 3: main.py"* ]] || { echo "$output"; false; }
    [[ "$output" == *"not-selected: 2"* ]]
}

@test "a row removed from a table, and a row rewritten, select the test files the rows named and name" {
    publish_app_rows "${ROW_A}" "${ROW_B}"
    printf '%s\n' '# table' "${ROW_A}" > app/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=1" ] || { echo "$output"; false; }
    [ "${lines[1]}" = "app/tests/b.bats" ]
    [[ "$output" == *"note: app/contracts.txt: removed line 3 of the base: main.py"* ]] || { echo "$output"; false; }
    printf '%s\n' '# table' 'main.py | tests/a.bats | A starts twice.' "${ROW_B}" > app/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=1" ] || { echo "$output"; false; }
    [ "${lines[1]}" = "app/tests/a.bats" ]
    printf '%s\n' '# table' 'main.py | tests/b.bats | A starts.' "${ROW_B}" > app/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=2" ] || { echo "$output"; false; }
}

@test "comments, blank lines, the padding and the order of the rows add no test" {
    publish_app_rows "${ROW_A}" "${ROW_B}"
    printf '%s\n' '# another header' '' 'main.py      |   tests/b.bats | B starts.' '  # inside' "${ROW_A}" \
        > app/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ] || { echo "$output"; false; }
    [[ "$output" == *"not-selected: 3"* ]]
    echo 'y = 2' > lib/core.py
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=lib/contracts.txt files=1" ] || { echo "$output"; false; }
}

@test "a new test file with its row selects that file alone, whether git has seen it or not" {
    publish_app_rows "${ROW_A}" "${ROW_B}"
    write_bats app/tests/new.bats true
    echo 'main.py | tests/new.bats | New starts.' >> app/contracts.txt
    local alone='test-select: kind=part areas=app/contracts.txt files=1'
    select_report
    [ "${lines[0]}" = "${alone}" ] || { echo "$output"; false; }
    [ "${lines[1]}" = "app/tests/new.bats" ]
    git add app/tests/new.bats
    select_report
    [ "${lines[0]}" = "${alone}" ] || { echo "$output"; false; }
    commit_all "a new test"
    select_report
    [ "${lines[0]}" = "${alone}" ] || { echo "$output"; false; }
    echo '# more' >> app/tests/a.bats
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=3" ] || { echo "$output"; false; }
}

@test "a new test file selects that file alone though an input of its area holds it, and runs another area whose input does" {
    echo 'input app/contracts.txt | app/**' >> .tooling/repo/test-select.txt
    commit_all "declare the area's own folder as its input"
    git push -q origin HEAD:develop
    write_bats app/tests/new.bats true
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=1" ] || { echo "$output"; false; }
    echo 'input lib/contracts.txt | app/tests/**' >> .tooling/repo/test-select.txt
    commit_all "declare it as an input of the other area"
    git push -q origin HEAD:develop
    write_bats app/tests/newer.bats true
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=lib/contracts.txt,app/contracts.txt files=2" ] || { echo "$output"; false; }
    [[ "$output" == *"lib/tests/c.bats"* ]]
}

@test "a row of a test that was removed with its row, and a row with no test, name no file to run" {
    publish_app_rows "${ROW_A}" "${ROW_B}"
    echo 'main.py | - tried by hand | C starts.' >> app/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=none areas=- files=0" ] || { echo "$output"; false; }
    rm app/tests/b.bats
    printf '%s\n' '# table' "${ROW_A}" > app/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=1" ] || { echo "$output"; false; }
    [ "${lines[1]}" = "app/tests/a.bats" ]
}

@test "a changed row of another shape selects every test and says which line" {
    publish_app_rows "${ROW_A}"
    echo 'main.py | tests/b.bats' >> app/contracts.txt
    select_report
    [ "${lines[0]}" = "${EVERY_TEST}" ] || { echo "$output"; false; }
    [[ "$output" == *"note: app/contracts.txt:3: not "* ]] || { echo "$output"; false; }
    publish_app_rows "${ROW_A}" 'main.py | tests/b.bats'
    printf '%s\n' '# table' "${ROW_A}" "${ROW_B}" > app/contracts.txt
    select_report
    [ "${lines[0]}" = "${EVERY_TEST}" ] || { echo "$output"; false; }
    [[ "$output" == *"note: app/contracts.txt (base):3: not "* ]] || { echo "$output"; false; }
}

@test "a row that names a test file that is not there selects every test and names it" {
    publish_app_rows "${ROW_A}"
    echo 'main.py | tests/gone.bats | Gone starts.' >> app/contracts.txt
    select_report
    [ "${lines[0]}" = "${EVERY_TEST}" ] || { echo "$output"; false; }
    [[ "$output" == *"note: app/contracts.txt:3 names app/tests/gone.bats"* ]] || { echo "$output"; false; }
}

@test "a table whose change cannot be read selects every test and says so" {
    publish_app_rows "${ROW_A}"
    printf '\377\376\n' >> app/contracts.txt
    select_report
    [ "$status" -eq 0 ] || { echo "$output"; false; }
    [ "${lines[0]}" = "${EVERY_TEST}" ] || { echo "$output"; false; }
    [[ "$output" == *"note: cannot read the change of app/contracts.txt"* ]] || { echo "$output"; false; }
    rm app/contracts.txt
    select_report
    [ "${lines[0]}" = "${EVERY_TEST}" ] || { echo "$output"; false; }
    [[ "$output" == *"note: cannot read the change of app/contracts.txt"* ]] || { echo "$output"; false; }
}

@test "a row of a table is read against TEST_BASE, and a table the base does not hold is all added rows" {
    publish_app_rows "${ROW_A}"
    echo "${ROW_B}" >> app/contracts.txt
    commit_all "add a row"
    TEST_BASE="$(git rev-parse HEAD~1)" select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=1" ] || { echo "$output"; false; }
    git rm -q --cached app/contracts.txt
    git update-ref HEAD "$(git commit-tree "$(git write-tree)" -p HEAD -m 'the base holds no table')"
    TEST_BASE="$(git rev-parse HEAD)" select_report
    [ "${lines[0]}" = "test-select: kind=part areas=app/contracts.txt files=2" ] || { echo "$output"; false; }
}

@test "a row added to the table of an area written from the root selects the file it names" {
    printf '%s\n' 'tests/contracts.txt | . | tests/**/*.bats' > .tooling/repo/test-areas.txt
    printf '# table\n' > tests/contracts.txt
    write_bats tests/one.bats true
    write_bats tests/two.bats true
    commit_all "one area at the root"
    git push -q origin HEAD:develop
    echo 'src/app.py | tests/two.bats | Two starts.' >> tests/contracts.txt
    select_report
    [ "${lines[0]}" = "test-select: kind=part areas=tests/contracts.txt files=1" ] || { echo "$output"; false; }
    [ "${lines[1]}" = "tests/two.bats" ]
}
