#!/bin/bash

# Test 11: A Separate Exec Path
# -----------------------------
# BUNDELF_EXEC_PATH differs from BUNDELF_CODE_PATH. BUNDELF_CODE_PATH does not exist where the bundle runs, so
# the bundle cannot use the files in it by accident. A second bundle, whose BUNDELF_EXEC_PATH is /, runs as a root
# directory. A bundle with relative library paths also runs at a path that is not its BUNDELF_EXEC_PATH.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

BUNDLE="${BUNDELF_BUNDLES_PATH}/exec-path-bundle"
export BUNDELF_CODE_PATH="/opt/bundelf-made/bundle"
export BUNDELF_EXEC_PATH="/opt/bundelf-guest"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        # The target images do not contain 'file' or its library
        export BUNDELF_BINARIES="file"

        log_versions file
        make_bundle || exit 1
        cp -a "$BUNDELF_CODE_PATH" "$BUNDLE"

        # A bundle to be used as a root directory
        BUNDELF_CODE_PATH="$BUNDLE-root" BUNDELF_EXEC_PATH="/" make_bundle || exit 1

        # Relative paths
        for name in BUNDELF_CODE_PATH BUNDELF_EXEC_PATH; do
            output=$(export "$name=relative-bundle"; cd /opt && make_bundle 2>&1) && status=0 || status=$?
            echo "$output"
            assert "relative $name is refused" "[ $status -ne 0 ] && grep 'ERROR: $name must be an absolute path' <<< ${output@Q} >/dev/null"
        done

        # Tell the verify phase which files to check
        cp "$BUNDELF_CODE_PATH/.binelfs" "$BUNDLE.files"

        if [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ]; then
            mkdir "$BUNDELF_EXEC_PATH"
            output=$("$BUNDELF_PATH/make-bundelf-bundle.sh" --verify 2>&1) || true
            echo "$output"
            assert "warning names an exec path that exists" "grep -q \"WARNING: '$BUNDELF_EXEC_PATH' exists\" <<< ${output@Q}"
        fi

        print_test_summary
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        assert "the path where the bundle was made does not exist" "[ ! -e \"$BUNDELF_CODE_PATH\" ]"
        cp -a "$BUNDLE" "$BUNDELF_EXEC_PATH"

        rel_path=usr/bin/file
        [ -n "$BUNDELF_MERGE_BINDIRS" ] && rel_path=bin/file

        status=0
        root_output=$(chroot "$BUNDLE-root" "/$rel_path" --version 2>&1) || status=$?
        echo "$root_output"
        assert "program in the root directory exits with status 0" "[ $status -eq 0 ]"
        assert "bundle runs as a root directory" "grep -q '^file-' <<< ${root_output@Q}"

        files=$(sed "s|^$BUNDELF_CODE_PATH/||" "$BUNDLE.files")

        if [ "$BUNDELF_LIBPATH_TYPE" = "relative" ]; then
            # The dynamic linker of the program is not at the path that the program names
            mv "$BUNDELF_EXEC_PATH" /opt/moved
            moved_output=$(/opt/moved/lib/ld "/opt/moved/$rel_path" --version 2>&1) || true
            echo "$moved_output"
            assert "moved bundle runs with its dynamic linker" "grep '^file-' <<< ${moved_output@Q} >/dev/null"
            outside=$(/opt/moved/lib/ld --list "/opt/moved/$rel_path" | grep 'libmagic' | grep -v '=> /opt/moved/' || true)
            assert "moved program uses the library in the bundle" "[ -z ${outside@Q} ]"

            ln -s /opt/moved "$BUNDELF_EXEC_PATH"
            moved_output=$("/opt/moved/$rel_path" --version 2>&1) || true
            echo "$moved_output"
            assert "moved bundle runs with a symlink at the exec path" "grep '^file-' <<< ${moved_output@Q} >/dev/null"
            rm "$BUNDELF_EXEC_PATH"
            mv /opt/moved "$BUNDELF_EXEC_PATH"
        fi

        # From here, inspect the bundle where it runs
        BUNDELF_CODE_PATH="$BUNDELF_EXEC_PATH"
        if ! run_bundled "$BUNDELF_EXEC_PATH/$rel_path" --version; then
            # The volume holds the same file, for tests/run-tests.sh to read
            echo "FAILED-BINARY: $BUNDLE/$rel_path"
            exit 1
        fi
        assert "bundle runs from the exec path" "grep -q '^file-' <<< ${OUTPUT@Q}"

        for f in $files; do
            assert "$f exists" "[ -e \"$BUNDELF_EXEC_PATH/$f\" ]"
            list=$("$BUNDELF_EXEC_PATH/lib/ld" --list "$BUNDELF_EXEC_PATH/$f" 2>&1) || true
            echo "$list"
            assert "$f finds all its libraries" "! grep -E 'Error loading|not found' <<< ${list@Q} | grep -v 'symbol not found'"
            assert "$f loads libmagic" "grep -q 'libmagic.so.1 => /' <<< ${list@Q}"
            outside=$(sed -n 's/.*=> *//p' <<< "$list" | grep -v "^$BUNDELF_EXEC_PATH/" || true)
            assert "$f uses only libraries in the exec path" "[ -z ${outside@Q} ]"
        done

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
