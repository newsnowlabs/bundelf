#!/bin/bash

# Common test utilities for BundELF tests
# --------------------------------------

# Set strict error handling
set -euo pipefail

# Test result tracking
TESTS_PASSED=0
TESTS_FAILED=0
TESTS_TOTAL=0

# Colour codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Initialise test environment
init_test_env() {
    if [ -z "${BUNDELF_CODE_PATH:-}" ]; then
        echo "Error: BUNDELF_CODE_PATH must be set"
        exit 1
    fi
}

# Clean up test environment
cleanup_test_env() {
    # No-op in container environment
    :
}

# Assert function for tests
assert() {
    local message="$1"
    local command="$2"
    
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    
    echo -n "Testing $message ... "
    if eval "$command"; then
        echo -e "${GREEN}PASS${NC}"
        TESTS_PASSED=$((TESTS_PASSED + 1))
        return 0
    else
        echo -e "${RED}FAIL${NC}"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

# Record where the script must put a binary, in the build phase: the bundle's own list of files cannot show that a
# binary is in the wrong place, and the target distribution can have the binary at another path
record_binary_path() {
    local binary="$1"

    if [ -n "$BUNDELF_MERGE_BINDIRS" ]; then
        echo "bin/$binary" >"$BUNDELF_CODE_PATH.$binary.path"
    else
        which "$binary" | sed 's|^/||' >"$BUNDELF_CODE_PATH.$binary.path"
    fi
}

# Output the path of a binary in the bundle
find_binary_path() {
    cat "$BUNDELF_CODE_PATH.$1.path"
}

# Verify that a binary is where the script must put it
verify_bundle_structure() {
    local binary="$1"
    
    local rel_path
    rel_path=$(find_binary_path "$binary") || return 1
    assert "binary in expected location" "[ -f \"$BUNDELF_CODE_PATH/$rel_path\" ]"
}

# Verify bundle execution
verify_bundle_execution() {
    local binary="$1"
    local test_command="$2"
    local expected_output="$3"

    local rel_path
    rel_path=$(find_binary_path "$binary") || return 1
    local binary_path="$BUNDELF_CODE_PATH/$rel_path"

    # Execute the test command and capture output
    local actual_output
    if ! actual_output=$($binary_path $test_command 2>&1); then
        echo "'$binary_path $test_command' failed: $actual_output"
        assert "command execution" false
    fi
    echo "Output of '$binary_path $test_command': $actual_output"

    # Use a here-string: with pipefail, 'echo | grep -q' fails at random, because grep can exit before echo completes
    assert "command execution" "grep -q ${expected_output@Q} <<< ${actual_output@Q}"
}

# Print test summary
print_test_summary() {
    echo
    echo "Test Summary:"
    echo "-------------"
    echo "Total tests:  $TESTS_TOTAL"
    echo -e "${GREEN}Tests passed: $TESTS_PASSED${NC}"
    if [ $TESTS_FAILED -gt 0 ]; then
        echo -e "${RED}Tests failed: $TESTS_FAILED${NC}"
        return 1
    fi
    return 0
}

# Export functions
export -f init_test_env
export -f cleanup_test_env
export -f assert
export -f record_binary_path
export -f find_binary_path
export -f verify_bundle_structure
export -f verify_bundle_execution
export -f print_test_summary