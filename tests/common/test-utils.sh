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

# The build phase keeps what can explain a failure in files with this prefix, for the verify phase
BUILD_RECORD="${BUNDELF_BUNDLES_PATH:-}/$(basename "$0" .sh)"

# Initialise test environment
init_test_env() {
    if [ -z "${BUNDELF_CODE_PATH:-}" ]; then
        echo "Error: BUNDELF_CODE_PATH must be set"
        exit 1
    fi

    echo "Distribution: $(. /etc/os-release && echo "$PRETTY_NAME") ($(uname -m))"
}

# Print the versions of the distribution, patchelf and the packages under test. Keep them for the verify phase, in which
# run_bundled() prints them if a binary fails.
log_versions() {
    {
        . /etc/os-release && echo "Build distribution: $PRETTY_NAME"
        patchelf --version
        if command -v apk >/dev/null; then
            apk list --installed "$@" 2>/dev/null
        else
            dpkg-query -W "$@"
        fi
    } | tee "$BUILD_RECORD.versions"
}

# Output what identifies the contents of an ELF file: its name as a library, its code and its constants. patchelf changes
# other parts of a file, so two copies of one file can differ as a whole.
fingerprint() {
    local sections=/tmp/sections
    rm -f "$sections"
    # objcopy cannot read a file for another processor architecture, but the script does not patch such a file
    objcopy -O binary -j .text -j .rodata "$1" "$sections" 2>/dev/null && [ -s "$sections" ] || cp "$1" "$sections"
    { readelf -d "$1" 2>/dev/null | grep SONAME || true; cat "$sections"; } | sha256sum | cut -d ' ' -f 1
}

# Fail if the bundle contains more than one copy of a program or library. Symlinks and hard links are not copies.
# PERMITTED_COPIES is a regular expression for the paths in the bundle whose files can be copies of each other. It must
# match the whole path. The test that sets it must give the reason.
check_duplicates() {
    local file id previous= paths= list status=0
    list=$(
        find "$BUNDELF_CODE_PATH/" -type f -printf '%i %P\n' | sort -u -k 1,1 | while read -r _ file; do
            [ "$(od -An -tx1 -N4 "$BUNDELF_CODE_PATH/$file" | tr -d ' ')" = 7f454c46 ] || continue
            echo "$(fingerprint "$BUNDELF_CODE_PATH/$file") $file"
        done | sort
    ) || return 1

    # Lines that are next to each other and have the same fingerprint are copies. The last line completes the last group.
    while read -r id file; do
        if [ "$id" = "$previous" ]; then
            paths="$paths"$'\n'"$file"
            continue
        fi
        if [[ "$paths" = *$'\n'* ]] && grep -qvxE -- "${PERMITTED_COPIES:-}" <<< "$paths"; then
            echo "ERROR: The bundle contains copies of one file:"
            (cd "$BUNDELF_CODE_PATH" && while IFS= read -r file; do ls -l "$file"; done <<< "$paths")
            status=1
        fi
        previous="$id"
        paths="$file"
    done <<< "$list"$'\nend'
    return $status
}

# Make the bundle. If this fails, print what explains the failure. Otherwise, keep patchelf.log for the verify phase.
# Exit if the bundle contains unnecessary copies, so that a test that expects the script to fail cannot pass for that reason.
make_bundle() {
    local log=/tmp/make-bundle.log
    rm -rf /tmp/bundelf.*
    if bash "$BUNDELF_PATH/make-bundelf-bundle.sh" --bundle 2>&1 | tee "$log"; then
        cat /tmp/bundelf.*/patchelf.log >>"$BUILD_RECORD.patchelf.log"
        check_duplicates || exit 1
        return 0
    fi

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
    echo "Versions when the bundle was made:"
    cat "$BUILD_RECORD.versions" || true
    echo "Lines of patchelf.log for '$(basename "$1")':"
    grep -F -A 3 -- "$(basename "$1")'" "$BUILD_RECORD.patchelf.log" || true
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
export -f record_binary_path
export -f find_binary_path
export -f verify_bundle_structure
export -f verify_bundle_execution
export -f print_test_summary