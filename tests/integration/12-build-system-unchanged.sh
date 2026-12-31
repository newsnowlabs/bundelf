#!/bin/bash

# Test 12: The Build System Is Unchanged
# --------------------------------------
# The script must not write to files outside the bundle

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/build-system-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

# Make a bundle in place of any earlier one
make_new_bundle() {
    rm -rf "$BUNDELF_CODE_PATH"
    make_bundle
}

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        log_versions file
        lib=$(realpath "$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')")

        # A directory beside BUNDELF_CODE_PATH, whose name starts with the same characters
        src="$BUNDELF_CODE_PATH-src"
        mkdir -p "$src/lib"
        cp "$(command -v file)" "$src/prog"
        cp "$lib" "$src/lib/libother.so.1"
        patchelf --set-soname libother.so.1 "$src/lib/libother.so.1"
        patchelf --set-rpath "$src/lib" --replace-needed libmagic.so.1 libother.so.1 "$src/prog"
        before=$(sha256sum "$src/lib/libother.so.1")
        export BUNDELF_BINARIES="$src/prog" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="$src/lib"
        make_bundle || exit 1
        assert "library beside the bundle is unchanged" "[ \"$before\" = \"$(sha256sum "$src/lib/libother.so.1")\" ]"
        assert "library is copied" "[ -f \"$BUNDELF_CODE_PATH$src/lib/libother.so.1\" ]"
        rm -rf "$src"

        # A symlink to a directory outside the bundle, and a library that the script would copy through it
        mkdir -p /usr/src/host /usr/src/app
        cp "$lib" /usr/src/host/real.so
        ln -s /usr/src/host/real.so /usr/src/host/lib.so
        ln -s /usr/src/host /usr/src/app/link
        before=$(ls -lR /usr/src/host; sha256sum /usr/src/host/*)
        export BUNDELF_BINARIES="file" BUNDELF_DYNAMIC_PATHS="/usr/src/app" BUNDELF_EXTRA_LIBS="/usr/src/app/link/*.so"
        export BUNDELF_EXTRA_SYSTEM_LIB_PATHS=""
        status=0
        output=$(make_new_bundle 2>&1) || status=$?
        echo "$output"
        after=$(ls -lR /usr/src/host; sha256sum /usr/src/host/*)
        assert "directory outside the bundle is unchanged" "[ ${before@Q} = ${after@Q} ]"
        assert "build stops" "[ $status -ne 0 ]"
        assert "error names the symlink's target" "grep -q \"ERROR: .*leads out of the bundle, to '/usr/src/host\" <<< ${output@Q}"

        # A program that finds its library through a symlink to a directory outside the bundle
        rm -rf /usr/src/app /usr/src/host
        mkdir -p /usr/src/app /usr/src/host /usr/src/lib
        cp "$(command -v file)" /usr/src/app/prog
        patchelf --set-rpath '$ORIGIN/lib' /usr/src/app/prog
        cp "$lib" /usr/src/lib/libmagic.so.1
        ln -s ../lib/libmagic.so.1 /usr/src/host/libmagic.so.1
        ln -s /usr/src/host /usr/src/app/lib
        before=$(ls -lR /usr/src/host /usr/src/lib; sha256sum /usr/src/lib/*)
        export BUNDELF_BINARIES="" BUNDELF_DYNAMIC_PATHS="/usr/src/app" BUNDELF_EXTRA_LIBS=""
        status=0
        output=$(make_new_bundle 2>&1) || status=$?
        echo "$output"
        after=$(ls -lR /usr/src/host /usr/src/lib; sha256sum /usr/src/lib/*)
        assert "library behind a symlink to a directory is unchanged" "[ ${before@Q} = ${after@Q} ]"
        assert "build stops for that library" "[ $status -ne 0 ]"

        # A path with a trailing slash, which is a symlink to a directory outside the bundle
        rm -rf /usr/src/app /usr/src/host
        mkdir -p /usr/src/app /usr/src/host
        ln -s /usr/src/host /usr/src/app/dir
        ln -s config /usr/src/host/config-link
        ln -s no-such-file /usr/src/host/broken-link
        before=$(ls -lR /usr/src/host)
        for paths in "/usr/src/app /usr/src/app/dir/" "/usr/src/app/dir// /usr/src/app"; do
            BUNDELF_DYNAMIC_PATHS="$paths" make_new_bundle || true
            after=$(ls -lR /usr/src/host)
            assert "symlinks outside the bundle are unchanged for '$paths'" "[ ${before@Q} = ${after@Q} ]"
        done

        mkdir -p /usr/src/other
        export BUNDELF_DYNAMIC_PATHS="" BUNDELF_BINARIES="file"

        # An application that contains symlinks with the names of the script's own files
        mkdir -p /usr/src/lists
        echo host >/usr/src/other/list
        ln -s /usr/src/other/list /usr/src/lists/.binelfs
        ln -s /usr/src/other/list /usr/src/lists/.libelfs
        (cd /usr/src/lists && BUNDELF_DYNAMIC_PATHS="." make_new_bundle) || exit 1
        assert "lists are not written through symlinks" "[ \"$(cat /usr/src/other/list)\" = host ]"
        rm /usr/src/other/list

        # The directory of the convenience symlink leads out of the bundle. An internal variable from the environment does not
        # change the checks.
        mkdir -p /usr/src/root
        ln -s /usr/src/other /usr/src/root/lib
        echo host >/usr/src/other/ld
        before=$(ls -lR /usr/src/other)
        for realpath in "" /usr/src/other; do
            ! (cd /usr/src/root && BUNDELF_CODE_REALPATH="$realpath" BUNDELF_DYNAMIC_PATHS="." BUNDELF_BINARIES="" make_new_bundle) || exit 1
            after=$(ls -lR /usr/src/other)
            assert "nothing is written through a symlink to lib (BUNDELF_CODE_REALPATH='$realpath')" "[ ${before@Q} = ${after@Q} ]"
        done

        # A path that leads out of the bundle through '..'
        file_path=$(command -v file)
        rm -rf "$BUNDELF_CODE_PATH" /usr/src/outer
        status=0
        BUNDELF_MERGE_BINDIRS="" BUNDELF_BINARIES="/usr/bin/../../..$file_path" BUNDELF_CODE_PATH=/usr/src/outer/inner make_bundle || status=$?
        assert "nothing is written outside the bundle for '..'" "[ \"$(ls /usr/src/outer)\" = inner ]"
        assert "build stops for '..'" "[ $status -ne 0 ]"

        # A BUNDELF_CODE_PATH that cannot hold a bundle
        ln -s /usr/lib /usr/src/link
        for code_path in "" / // /// /usr/.. /usr/src/link/../..; do
            status=0
            output=$(BUNDELF_CODE_PATH="$code_path" make_bundle 2>&1) || status=$?
            echo "$output"
            assert "BUNDELF_CODE_PATH '$code_path' is refused" "[ $status -ne 0 ] && grep 'ERROR: BUNDELF_CODE_PATH must be' <<< ${output@Q} >/dev/null"
            assert "nothing is written to '/'" "[ ! -e /.binelfs ]"
        done

        # A BUNDELF_CODE_PATH that contains files: an earlier bundle, the result of a failed build, or a hidden file
        make_new_bundle || exit 1
        output=$(make_bundle 2>&1) && status=0 || status=$?
        assert "earlier bundle is refused" "[ $status -ne 0 ] && grep 'must be an empty directory' <<< ${output@Q} >/dev/null"
        echo text >/usr/src/not-elf.so
        ! BUNDELF_EXTRA_LIBS=/usr/src/not-elf.so make_new_bundle || exit 1
        output=$(make_bundle 2>&1) && status=0 || status=$?
        assert "result of a failed build is refused" "[ $status -ne 0 ] && grep 'must be an empty directory' <<< ${output@Q} >/dev/null"
        rm -rf "$BUNDELF_CODE_PATH"
        mkdir "$BUNDELF_CODE_PATH"
        echo data >"$BUNDELF_CODE_PATH/.data"
        output=$(make_bundle 2>&1) && status=0 || status=$?
        assert "directory with a hidden file is refused" "[ $status -ne 0 ] && grep 'must be an empty directory' <<< ${output@Q} >/dev/null"
        assert "directory with a hidden file is unchanged" "[ \"$(ls -A "$BUNDELF_CODE_PATH")\" = .data ]"

        # BUNDELF_CODE_PATH is itself a symlink
        mkdir /usr/src/real
        ln -s /usr/src/real /usr/src/code
        export BUNDELF_CODE_PATH=/usr/src/code BUNDELF_BINARIES="file"
        make_bundle || exit 1
        ln -s no-such-file "$BUNDELF_CODE_PATH/broken"
        output=$("$BUNDELF_PATH/make-bundelf-bundle.sh" --verify 2>&1) && status=0 || status=$?
        echo "$output"
        assert "broken symlink is reported if the code path is a symlink" "grep -q 'broken ... BAD (broken link)' <<< ${output@Q}"

        print_test_summary
        ;;

    verify)
        # The build phase does all the checks
        :
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
