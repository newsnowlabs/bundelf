#!/bin/bash

# Test 08: Globs And Multi-line Values
# ------------------------------------
# BUNDELF_EXTRA_LIBS holds a glob, and a second line

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

BUNDLE_NAME="globs-bundle"
PRIMARY_BIN="bash"

# Set final bundle path before sourcing utils
export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/${BUNDLE_NAME}"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        # Make libraries that no bundled binary depends on
        lib=$(ldd "$(command -v bash)" | awk '$3 ~ /^\// { lib = $3 } END { print lib }')
        mkdir -p /usr/lib/globbed /usr/lib/second-line
        cp -L "$lib" /usr/lib/globbed/one.so
        cp -L "$lib" /usr/lib/globbed/two.so
        cp -L "$lib" /usr/lib/second-line/three.so

        export BUNDELF_BINARIES="$PRIMARY_BIN"
        export BUNDELF_EXTRA_LIBS="/usr/lib/globbed/*.so
/usr/lib/second-line"

        record_binary_path "$PRIMARY_BIN"
        log_versions bash
        # The libraries above are copies of one library
        PERMITTED_COPIES="usr/lib/(globbed|second-line)/.*|.*/$(basename "$(realpath "$lib")")"
        make_bundle || exit 1
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        verify_bundle_structure "$PRIMARY_BIN"

        for lib in globbed/one.so globbed/two.so second-line/three.so; do
            assert "$lib is bundled" "[ -f \"$BUNDELF_CODE_PATH/usr/lib/$lib\" ]"
        done

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
