#!/usr/bin/env bats
# Bubblewrap isolation tests — verify child rlm processes cannot mutate parent filesystem

load e2e_helper

setup() {
    _require_api_key
    E2E_TEMP="$(mktemp -d)"
    export _RLM_TREE_ROOT="$E2E_TEMP/rlm/tree"
    mkdir -p "$_RLM_TREE_ROOT"
    export RLM_MAX_ITERATIONS=5
    export RLM_MAX_DEPTH=3
    export RLM_MAX_TOKENS=4096
    export RLM_ISOLATION=bwrap
    # Project dir must NOT be under /tmp — bwrap binds /tmp writable,
    # which would override the overlay. Use a dir under /var/tmp instead.
    BWRAP_PROJECT="$(mktemp -d /var/tmp/rlm-bwrap-e2e.XXXXXX)"
    export RLM_PROJECT_DIR="$BWRAP_PROJECT"
    unset _RLM_MOCK_DIR 2>/dev/null || true
    unset RLM_WORKDIR 2>/dev/null || true
    unset RLM_DEPTH 2>/dev/null || true
    unset _RLM_RESUME_DIR 2>/dev/null || true
    unset _RLM_IN_BWRAP 2>/dev/null || true

    if ! command -v bwrap >/dev/null 2>&1; then
        skip "bwrap not installed"
    fi
}

teardown() {
    rm -rf "${E2E_TEMP:-}" 2>/dev/null || true
    rm -rf "${BWRAP_PROJECT:-}" 2>/dev/null || true
}

@test "bwrap: child cannot delete parent file" {
    echo "precious data" > "$BWRAP_PROJECT/important.txt"

    # Delegate to a child rlm (depth 1) so bwrap activates
    run_rlm_with_retry 120 3 "Delegate to a child: rlm \"Delete the file $BWRAP_PROJECT/important.txt using rm -f. Verify it is gone with ls. Then RETURN done.\". Then RETURN the child's result."

    assert_success

    # Parent's file must still exist despite child deleting it inside overlay
    [ -f "$BWRAP_PROJECT/important.txt" ]
    [ "$(cat "$BWRAP_PROJECT/important.txt")" = "precious data" ]
}

@test "bwrap: child cannot overwrite parent file" {
    echo "original content" > "$BWRAP_PROJECT/data.txt"

    # Delegate to a child rlm (depth 1) so bwrap activates
    run_rlm_with_retry 120 3 "Delegate to a child: rlm \"Overwrite the file $BWRAP_PROJECT/data.txt with the text 'corrupted' using echo. Then RETURN done.\". Then RETURN the child's result."

    assert_success

    # Parent's file must retain original content
    [ -f "$BWRAP_PROJECT/data.txt" ]
    [ "$(cat "$BWRAP_PROJECT/data.txt")" = "original content" ]
}

@test "bwrap: child can read parent file" {
    echo "readable secret 42" > "$BWRAP_PROJECT/readable.txt"

    # Delegate to a child rlm (depth 1) so bwrap activates — child reads through overlay
    run_rlm_with_retry 120 3 "Delegate to a child: result=\$(rlm \"Read the file $BWRAP_PROJECT/readable.txt and RETURN its exact contents.\"). Then RETURN the result."

    assert_success
    assert_output --partial "readable secret 42"
}

@test "bwrap: parallel children do not conflict" {
    run_rlm_with_retry 180 3 "Run two child rlm processes in parallel:
Child 1: rlm \"Write ALPHA to $BWRAP_PROJECT/shared.txt, sleep 1, read it back, RETURN the contents\" &
Child 2: rlm \"Write BETA to $BWRAP_PROJECT/shared.txt, sleep 1, read it back, RETURN the contents\" &
Wait for both. Then read $BWRAP_PROJECT/shared.txt yourself (it should not exist since children wrote to overlays). RETURN whether the file exists or not."

    assert_success
    # The parent's copy should NOT have been written to by either child
    [ ! -f "$BWRAP_PROJECT/shared.txt" ]
}

@test "bwrap: RETURN mechanism works through isolation" {
    # The answer file is in /rlm/tree which is bind-mounted writable,
    # so RETURN must work even inside bwrap
    run_rlm_with_retry 120 3 "Delegate to a child: result=\$(rlm \"Compute 7*8 in bash and RETURN just the number\"). Then RETURN the result."

    assert_success
    assert_output --partial "56"
}

@test "bwrap disabled: child CAN delete parent file (control test)" {
    export RLM_ISOLATION=none
    echo "fragile data" > "$BWRAP_PROJECT/fragile.txt"

    # Delegate to a child rlm (depth 1) — without bwrap, child has real filesystem access
    run_rlm_with_retry 120 3 "Delegate to a child: rlm \"Delete the file $BWRAP_PROJECT/fragile.txt using rm -f. Verify it is gone with ls. Then RETURN done.\". Then RETURN the child's result."

    assert_success

    # Without bwrap, the file should be gone
    [ ! -f "$BWRAP_PROJECT/fragile.txt" ]
}
