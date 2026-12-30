#!/bin/bash

# Test 10: Patch Errors
# ---------------------
# Checks that make-bundelf-bundle.sh stops, and names the file, if it cannot patch a file.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Set final bundle path before sourcing utils
export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/patch-errors-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        mkdir -p /usr/lib/not-elf
        echo "This is text" >/usr/lib/not-elf/text.so

        export BUNDELF_BINARIES="bash"
        export BUNDELF_EXTRA_LIBS="/usr/lib/not-elf"

        status=0
        output=$("$BUNDELF_PATH/make-bundelf-bundle.sh" --bundle 2>&1) || status=$?
        echo "$output"
        assert "build stops" "[ $status -ne 0 ]"
        assert "error names the file" "grep -q \"Cannot patch '$BUNDELF_CODE_PATH/usr/lib/not-elf/text.so'\" <<< ${output@Q}"
        assert "error includes patchelf's message" "grep -q 'patchelf exit status [1-9][0-9]*: patchelf: ' <<< ${output@Q}"

        print_test_summary
        ;;

    verify)
        # The build phase does all the checks
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
