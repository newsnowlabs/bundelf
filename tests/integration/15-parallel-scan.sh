#!/bin/bash

# Test 15: Parallel Scan
# ----------------------
# The script runs several ldd processes at the same time, and must not mix their output

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/parallel-scan-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        # An ldd that writes each line in two parts, with a delay between them
        real_ldd=$(command -v ldd)
        mkdir -p /tmp/slow
        cat >/tmp/slow/ldd <<END
#!/bin/bash
$real_ldd "\$@" | while IFS= read -r line; do
    printf '%s' "\${line:0:20}"
    sleep 0.02
    printf '%s\n' "\${line:20}"
done
END
        chmod +x /tmp/slow/ldd

        mkdir -p /usr/src/app
        # Each program needs a library that no other program needs
        lib=$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')
        for i in {1..8}; do
            cp "$(realpath "$lib")" "$(dirname "$lib")/libscan$i.so"
            patchelf --set-soname "libscan$i.so" "$(dirname "$lib")/libscan$i.so"
            cp "$(command -v file)" "/usr/src/app/prog$i"
            patchelf --add-needed "libscan$i.so" "/usr/src/app/prog$i"
        done

        log_versions file
        export BUNDELF_DYNAMIC_PATHS="/usr/src/app"
        # The programs are copies of one program
        PERMITTED_COPIES='usr/src/app/prog[1-8]'
        PATH="/tmp/slow:$PATH" make_bundle || exit 1

        print_test_summary
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        # The target images do not contain 'file' or its library
        for i in {1..8}; do
            run_bundled "$BUNDELF_CODE_PATH/usr/src/app/prog$i" --version
            assert "program $i runs" "grep -q '^prog$i-' <<< ${OUTPUT@Q}"
        done

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
