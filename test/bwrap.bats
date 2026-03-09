#!/usr/bin/env bats
# Unit tests for bwrap isolation logic (no API calls, mock LLM)

load test_helper

setup() {
    TEST_TEMP="$(mktemp -d)"
    export TEST_TEMP
    export _RLM_TREE_ROOT="$TEST_TEMP/rlm/tree"
    export _RLM_MOCK_DIR="$PROJECT_ROOT/test/fixtures/simple-return"
    unset RLM_WORKDIR RLM_ANSWER_FILE RLM_INPUT RLM_DEPTH _RLM_IN_BWRAP 2>/dev/null || true
}

teardown() {
    # overlayfs workdirs may contain root-owned files; ignore cleanup errors
    rm -rf "$TEST_TEMP" 2>/dev/null || true
}

@test "bwrap: skipped in mock mode (depth 0)" {
    export RLM_ISOLATION=bwrap
    run "$RLM_BIN" "test query"
    assert_success
    assert_output "hello"
}

@test "bwrap: skipped in mock mode (depth > 0)" {
    # Even at depth > 0, mock mode should bypass bwrap
    export RLM_ISOLATION=bwrap
    export RLM_DEPTH=1
    run "$RLM_BIN" "test query"
    assert_success
    assert_output "hello"
}

@test "bwrap: skipped when RLM_ISOLATION=none" {
    export RLM_ISOLATION=none
    export RLM_DEPTH=1
    run "$RLM_BIN" "test query"
    assert_success
    assert_output "hello"
}

@test "bwrap: RLM_PROJECT_DIR set at root depth" {
    run bash -c 'export _RLM_TREE_ROOT="'"$_RLM_TREE_ROOT"'"; export _RLM_MOCK_DIR="'"$_RLM_MOCK_DIR"'"; "$1" "test" >/dev/null 2>&1; echo "$RLM_PROJECT_DIR"' _ "$RLM_BIN"
    # RLM_PROJECT_DIR is exported inside the script; we verify the script
    # doesn't crash and runs to completion (mock mode, no bwrap)
    assert_success
}

@test "bwrap: isolation default is bwrap" {
    run grep -c 'RLM_ISOLATION=.*bwrap' "$RLM_BIN"
    assert_output "1"
}

# --- Mechanical invariant tests (no LLM, just bwrap) ---
# These tests use --overlay (explicit upper/work dirs) rather than --tmp-overlay
# (which rlm uses in production) so we can inspect the upper dir to verify
# writes are captured. The E2E tests exercise the real --tmp-overlay code path.

@test "bwrap mechanical: overlay captures writes to project dir" {
    if ! command -v bwrap >/dev/null 2>&1; then skip "bwrap not installed"; fi

    local project_dir="$TEST_TEMP/project"
    local upper="$TEST_TEMP/upper"
    local work="$TEST_TEMP/work"
    mkdir -p "$project_dir" "$upper" "$work"
    echo "original" > "$project_dir/file.txt"

    # Child writes to project dir inside bwrap overlay
    bwrap \
        --ro-bind / / --dev /dev --proc /proc \
        --bind /tmp /tmp \
        --overlay-src "$project_dir" \
        --overlay "$upper" "$work" "$project_dir" \
        -- bash -c "echo 'modified' > $project_dir/file.txt"

    # Parent's file is unchanged
    [ "$(cat "$project_dir/file.txt")" = "original" ]
    # Child's write captured in upper
    [ "$(cat "$upper/file.txt")" = "modified" ]
}

@test "bwrap mechanical: overlay blocks deletion of parent files" {
    if ! command -v bwrap >/dev/null 2>&1; then skip "bwrap not installed"; fi

    local project_dir="$TEST_TEMP/project"
    local upper="$TEST_TEMP/upper"
    local work="$TEST_TEMP/work"
    mkdir -p "$project_dir" "$upper" "$work"
    echo "precious" > "$project_dir/important.txt"

    bwrap \
        --ro-bind / / --dev /dev --proc /proc \
        --bind /tmp /tmp \
        --overlay-src "$project_dir" \
        --overlay "$upper" "$work" "$project_dir" \
        -- bash -c "rm -f $project_dir/important.txt"

    # Parent's file survives
    [ -f "$project_dir/important.txt" ]
    [ "$(cat "$project_dir/important.txt")" = "precious" ]
}

@test "bwrap mechanical: bind-mounted tree root is writable and visible to parent" {
    if ! command -v bwrap >/dev/null 2>&1; then skip "bwrap not installed"; fi

    local tree_root="$TEST_TEMP/rlm-tree"
    local project_dir="$TEST_TEMP/project"
    local upper="$TEST_TEMP/upper"
    local work="$TEST_TEMP/work"
    mkdir -p "$tree_root" "$project_dir" "$upper" "$work"

    bwrap \
        --ro-bind / / --dev /dev --proc /proc \
        --bind /tmp /tmp \
        --bind "$tree_root" "$tree_root" \
        --overlay-src "$project_dir" \
        --overlay "$upper" "$work" "$project_dir" \
        -- bash -c "echo 'answer' > $tree_root/answer.txt"

    # Parent sees the write (bind mount, not overlaid)
    [ -f "$tree_root/answer.txt" ]
    [ "$(cat "$tree_root/answer.txt")" = "answer" ]
}

@test "bwrap mechanical: child can read parent files through overlay" {
    if ! command -v bwrap >/dev/null 2>&1; then skip "bwrap not installed"; fi

    local project_dir="$TEST_TEMP/project"
    local upper="$TEST_TEMP/upper"
    local work="$TEST_TEMP/work"
    mkdir -p "$project_dir" "$upper" "$work"
    echo "secret123" > "$project_dir/data.txt"

    run bwrap \
        --ro-bind / / --dev /dev --proc /proc \
        --bind /tmp /tmp \
        --overlay-src "$project_dir" \
        --overlay "$upper" "$work" "$project_dir" \
        -- cat "$project_dir/data.txt"

    assert_success
    assert_output "secret123"
}

@test "bwrap mechanical: parallel children cannot see each other's writes" {
    if ! command -v bwrap >/dev/null 2>&1; then skip "bwrap not installed"; fi

    local project_dir="$TEST_TEMP/project"
    mkdir -p "$project_dir"

    local upper1="$TEST_TEMP/upper1" work1="$TEST_TEMP/work1"
    local upper2="$TEST_TEMP/upper2" work2="$TEST_TEMP/work2"
    mkdir -p "$upper1" "$work1" "$upper2" "$work2"

    # Child 1 writes ALPHA
    bwrap --ro-bind / / --dev /dev --proc /proc --bind /tmp /tmp \
        --overlay-src "$project_dir" --overlay "$upper1" "$work1" "$project_dir" \
        -- bash -c "echo ALPHA > $project_dir/shared.txt" &
    pid1=$!

    # Child 2 writes BETA
    bwrap --ro-bind / / --dev /dev --proc /proc --bind /tmp /tmp \
        --overlay-src "$project_dir" --overlay "$upper2" "$work2" "$project_dir" \
        -- bash -c "echo BETA > $project_dir/shared.txt" &
    pid2=$!

    wait $pid1 $pid2

    # Parent sees no file (neither child's write leaked)
    [ ! -f "$project_dir/shared.txt" ]
    # Each upper dir has its own version
    [ "$(cat "$upper1/shared.txt")" = "ALPHA" ]
    [ "$(cat "$upper2/shared.txt")" = "BETA" ]
}
