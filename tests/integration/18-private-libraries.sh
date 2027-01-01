#!/bin/bash

# Test 18: An Application With Its Own Libraries
# ----------------------------------------------
# An application in /opt has its own library, and the system has another library with the same name. The program is also
# listed through a symlink in /usr/bin.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/private-libraries-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

app=/opt/private-app

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        mkdir -p "$app/bin" "$app/lib"
        cp "$(command -v file)" "$app/bin/prog"
        patchelf --set-rpath '$ORIGIN/../lib' "$app/bin/prog"
        cp -L "$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')" "$app/lib/libmagic.so.1"
        # Make the library differ from that of the system
        echo private >>"$app/lib/libmagic.so.1"
        ln -s "$app/bin/prog" /usr/bin/prog

        log_versions file
        export BUNDELF_BINARIES="prog" BUNDELF_DYNAMIC_PATHS="$app" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="$app/lib"
        # The program is at the path of the symlink and in the application, and the bundle has the libraries of both
        PERMITTED_COPIES='(usr/)?bin/prog|opt/private-app/bin/prog|.*/libmagic.so.1[0-9.]*'
        make_bundle || exit 1

        print_test_summary
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        [ -n "$BUNDELF_MERGE_BINDIRS" ] && prog=bin/prog || prog=usr/bin/prog
        for path in "$prog" "${app#/}/bin/prog"; do
            run_bundled "$BUNDELF_CODE_PATH/$path" --version
            list=$("$BUNDELF_CODE_PATH/lib/ld" --list "$BUNDELF_CODE_PATH/$path" 2>&1) || true
            echo "$list"
            assert "$path uses the library of the application" "grep 'libmagic.so.1 => $BUNDELF_CODE_PATH/.*$app/lib/libmagic.so.1 \|libmagic.so.1 => $BUNDELF_CODE_PATH$app/lib/libmagic.so.1 ' <<< ${list@Q} >/dev/null"
        done

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
