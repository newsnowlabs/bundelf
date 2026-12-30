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

escape_regex() {
  local s=$1 d=${2:-/}
  printf '%s' "$s" | sed -e "s/[][(){}.^\$*+?|\\\\$d]/\\\\&/g"
}

# Initialise test environment
init_test_env() {
    if [ -z "${BUNDELF_CODE_PATH:-}" ]; then
        echo "Error: BUNDELF_CODE_PATH must be set"
        exit 1
    fi

  BUNDELF_CODE_PATH_REGEX=$(escape_regex "$BUNDELF_CODE_PATH")

  echo "Distribution: $(. /etc/os-release && echo "$PRETTY_NAME") ($(uname -m))"
}

# Print the versions of patchelf and of the packages under test
log_versions() {
    patchelf --version
    if command -v apk >/dev/null; then
        apk list --installed "$@" 2>/dev/null
    else
        dpkg-query -W "$@"
    fi
}

# Make the bundle. If this fails, print what explains the failure.
make_bundle() {
    local log=/tmp/make-bundle.log
    bash "$BUNDELF_PATH/make-bundelf-bundle.sh" --bundle 2>&1 | tee "$log" && return 0

    echo "make-bundelf-bundle.sh --bundle failed. The last lines of patchelf.log:"
    tail -n 20 /tmp/bundelf.*/patchelf.log
    # tests/run-tests.sh finds these lines, and prints the ELF headers of the binaries. Three are sufficient.
    sed -n 's/^- lib: \(.*\) \.\.\. BAD$/FAILED-BINARY: \1/p' "$log" | awk 'NR <= 3'
    return 1
}

# Run a bundled binary, put its output in OUTPUT, and print it.
# If the binary fails, print what explains the failure.
run_bundled() {
    local status=0
    OUTPUT=$("$@" 2>&1) || status=$?
    echo "Output of '$*': $OUTPUT"
    [ "$status" -eq 0 ] && return 0

    echo "Exit status: $status"
    echo "Dynamic linker's --list output for '$1':"
    "$BUNDELF_CODE_PATH/lib/ld" --list "$1" 2>&1 || echo "Dynamic linker's exit status: $?"
    # tests/run-tests.sh finds this line, and prints the ELF headers of the binary
    echo "FAILED-BINARY: $1"
    return "$status"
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
        echo "Failed check: $command"
        TESTS_FAILED=$((TESTS_FAILED + 1))
        return 1
    fi
}

# Find binary path in bundle
find_binary_path() {
    local binary="$1"
    local merge_bindirs="$2"
    
    if [ -n "$merge_bindirs" ]; then
        echo "bin/$binary"
        return 0
    fi
    
    # Search .binelfs for the binary path
    if [ ! -f "$BUNDELF_CODE_PATH/.binelfs" ]; then
        echo "Error: .binelfs not found in bundle" >&2
        return 1
    fi
    
    local binary_regex="$(escape_regex "$binary")"

    # Extract path from .binelfs, removing BUNDELF_CODE_PATH prefix
    local path=$(grep -m1 "/$binary_regex\$" "$BUNDELF_CODE_PATH/.binelfs" | sed "s|^$BUNDELF_CODE_PATH_REGEX/||")
    if [ -z "$path" ]; then
        echo "Error: Binary '$binary' not found in .binelfs" >&2
        return 1
    fi
    
    echo "$path"
}

# Verify bundle structure based on BUNDELF_MERGE_BINDIRS setting
verify_bundle_structure() {
    local binary="$1"
    local merge_bindirs="$2"
    
    local rel_path=$(find_binary_path "$binary" "$merge_bindirs") || return 1
    assert "binary in expected location" "[ -f \"$BUNDELF_CODE_PATH/$rel_path\" ]"
}

# Verify bundle execution
verify_bundle_execution() {
    local binary="$1"
    local test_command="$2"
    local expected_output="$3"
    local merge_bindirs="$4"

    # Use find_binary_path to determine the binary path
    local rel_path=$(find_binary_path "$binary" "$merge_bindirs") || return 1
    local binary_path="$BUNDELF_CODE_PATH/$rel_path"

    if ! run_bundled "$binary_path" $test_command; then
        assert "command execution" false
    fi

    # Use a here-string: with pipefail, 'echo | grep -q' fails at random, because grep can exit before echo completes
    assert "command execution" "grep -q ${expected_output@Q} <<< ${OUTPUT@Q}"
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
export -f verify_bundle_structure
export -f verify_bundle_execution
export -f print_test_summary