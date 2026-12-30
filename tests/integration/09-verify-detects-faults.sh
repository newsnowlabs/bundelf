#!/bin/bash

# Test 09: Verify Detects Faults
# ------------------------------
# Damages a good bundle in one way at a time, and checks that --verify reports each fault.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Set final bundle path before sourcing utils
export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/verify-faults-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

verify_bundle() {
    "$BUNDELF_PATH/make-bundelf-bundle.sh" --verify 2>&1
}

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        log_versions bash
        export BUNDELF_BINARIES="bash"
        make_bundle || exit 1

        assert "good bundle passes" "verify_bundle"

        # Remove the convenience symlink, so that only the library check can detect the missing loader
        loader=$(realpath "$BUNDELF_CODE_PATH/lib/ld")
        rm "$BUNDELF_CODE_PATH/lib/ld"
        assert "bundle without the symlink passes" "verify_bundle"
        mv "$loader" /tmp/loader
        assert "missing loader is reported" "! verify_bundle"
        mv /tmp/loader "$loader"

        bin=$(head -n 1 "$BUNDELF_CODE_PATH/.binelfs")

        # Require symbol versions that the bundled glibc does not have. musl ignores symbol versions.
        if grep -q 'GLIBC_2\.' "$bin"; then
            cp -p "$bin" /tmp/bin
            LC_ALL=C sed -i 's/GLIBC_2\./GLIBC_9./g' "$bin"
            assert "missing symbol version is reported" "! verify_bundle"
            cp -p /tmp/bin "$bin"
            assert "restored bundle passes" "verify_bundle"
        fi

        # Add a dependency that exists nowhere
        patchelf --add-needed libbundelf-missing.so.1 "$bin"
        assert "missing library is reported" "! verify_bundle"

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
