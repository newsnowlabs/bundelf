#!/bin/bash

# Test 08: Globs, Multi-line Values And A Separate Exec Path
# ----------------------------------------------------------
# - BUNDELF_EXTRA_LIBS holds a glob, and a second line
# - BUNDELF_EXEC_PATH differs from BUNDELF_CODE_PATH

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

BUNDLE_NAME="globs-exec-path-bundle"
PRIMARY_BIN="bash"

# Set final bundle path before sourcing utils
export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/${BUNDLE_NAME}"
export BUNDELF_EXEC_PATH="/opt/bundelf-guest"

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

        log_versions bash
        make_bundle || exit 1
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        verify_bundle_structure "$PRIMARY_BIN" "$BUNDELF_MERGE_BINDIRS"

        for lib in globbed/one.so globbed/two.so second-line/three.so; do
            assert "$lib is bundled" "[ -f \"$BUNDELF_CODE_PATH/usr/lib/$lib\" ]"
        done

        # Run the bundle from BUNDELF_EXEC_PATH
        rel_path=$(find_binary_path "$PRIMARY_BIN" "$BUNDELF_MERGE_BINDIRS") || exit 1
        assert "bundle does not run before it is at the exec path" "! \"$BUNDELF_CODE_PATH/$rel_path\" -c true 2>/dev/null"
        cp -a "$BUNDELF_CODE_PATH" "$BUNDELF_EXEC_PATH"
        run_bundled "$BUNDELF_EXEC_PATH/$rel_path" -c 'echo ok' || true
        assert "bundle runs from the exec path" "[ ${OUTPUT@Q} = ok ]"

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
