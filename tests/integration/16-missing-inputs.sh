#!/bin/bash

# Test 16: Missing Inputs
# -----------------------
# A binary that does not exist stops the build. Any other path that does not exist causes a warning.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/missing-inputs-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        log_versions bash
        # An entry of the current directory is not the binary
        mkdir -p /tmp/work/no-such-binary
        cd /tmp/work
        export BUNDELF_BINARIES="bash no-such-binary"
        status=0
        output=$(make_bundle 2>&1) || status=$?
        echo "$output"
        assert "build stops" "[ $status -ne 0 ]"
        assert "error names the binary" "grep -q \"ERROR: Binary 'no-such-binary'\" <<< ${output@Q}"

        # A directory of libraries with a broken symlink, and a symlink to another directory
        mkdir -p /usr/lib/extra
        cp -L "$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')" /usr/lib/extra/libextra.so
        ln -s no-such-lib.so /usr/lib/extra/broken.so
        ln -s /etc /usr/lib/extra/etc
        ln -s cycle2.so /usr/lib/cycle1.so
        ln -s cycle1.so /usr/lib/cycle2.so

        export BUNDELF_BINARIES="bash /etc/passwd /etc" BUNDELF_DYNAMIC_PATHS="/no-such-directory /etc/passwd" BUNDELF_EXTRA_LIBS="/no-such-lib/*.so /usr/lib/cycle1.so /usr/lib/extra"
        rm -rf "$BUNDELF_CODE_PATH"
        status=0
        output=$(make_bundle 2>&1) || status=$?
        echo "$output"
        assert "build completes" "[ $status -eq 0 ]"
        assert "warning names the directory" "grep -q \"WARNING: Path '/no-such-directory' in BUNDELF_DYNAMIC_PATHS\" <<< ${output@Q}"
        assert "warning names a file that is not a directory" "grep -q \"WARNING: Path '/etc/passwd' in BUNDELF_DYNAMIC_PATHS\" <<< ${output@Q}"
        assert "warning names a file that is not executable" "grep -q \"WARNING: Path '/etc/passwd' in BUNDELF_BINARIES\" <<< ${output@Q}"
        assert "warning names the pattern" "grep -qF \"WARNING: Path '/no-such-lib/*.so'\" <<< ${output@Q}"
        assert "warning names the cyclic symlink" "grep -q \"WARNING: Path '/usr/lib/cycle1.so'\" <<< ${output@Q}"
        assert "warning names the broken symlink in a directory" "grep -q \"WARNING: Path '/usr/lib/extra/broken.so'\" <<< ${output@Q}"
        assert "library beside the broken symlink is in the bundle" "[ -f \"$BUNDELF_CODE_PATH/usr/lib/extra/libextra.so\" ]"

        # A symlink to a directory is entered if it is listed, but not if a pattern matches it
        mkdir -p /usr/lib/linked
        cp /usr/lib/extra/libextra.so /usr/lib/linked/
        ln -s /usr/lib/linked /usr/lib/extra/linked
        for value in "/usr/lib/extra/lin*" "/usr/lib/extra/lin*/" "/usr/lib/extra/linked" "/usr/lib/extra/linked/"; do
            rm -rf "$BUNDELF_CODE_PATH"
            BUNDELF_DYNAMIC_PATHS="" BUNDELF_EXTRA_LIBS="$value" make_bundle || exit 1
            [[ "$value" = /usr/lib/extra/linked* ]] && expected=yes || expected=no
            [ -f "$BUNDELF_CODE_PATH/usr/lib/extra/linked/libextra.so" ] && found=yes || found=no
            assert "files of '$value' are in the bundle: $expected" "[ $found = $expected ]"
        done

        # Commands that fail: a tar that extracts nothing, a tar that extracts part of a file, and a cp
        mkdir -p /usr/src/app/dir
        echo data >/usr/src/app/dir/data
        fake=/tmp/fake
        mkdir -p "$fake"/{none,part,cp}
        printf '#!/bin/sh\ncase "$1" in x*) cat >/dev/null; exit 1;; esac\nexec %s "$@"\n' "$(command -v tar)" >"$fake/none/tar"
        printf '#!/bin/sh\n%s "$@" || exit\ncase "$1" in x*) printf da >"$3/usr/src/app/dir/data"; exit 1;; esac\n' "$(command -v tar)" >"$fake/part/tar"
        printf '#!/bin/sh\nexit 1\n' >"$fake/cp/cp"
        chmod +x "$fake"/*/*
        export BUNDELF_BINARIES="bash" BUNDELF_EXTRA_LIBS="" BUNDELF_DYNAMIC_PATHS="/usr/src/app"
        for command in none part cp; do
            rm -rf "$BUNDELF_CODE_PATH"
            status=0
            output=$(PATH="$fake/$command:$PATH" make_bundle 2>&1) || status=$?
            echo "$output"
            [ "$command" = "cp" ] && file=$(command -v bash) || file=/usr/src/app/dir/data
            assert "build stops for '$command'" "[ $status -ne 0 ]"
            assert "error names the file for '$command'" "grep -q \"ERROR: Cannot copy '$file'\" <<< ${output@Q}"
        done

        # An application with a symlink to a directory. A program that is listed by a path through the symlink makes a directory
        # in place of the symlink.
        mkdir -p /usr/src/versions/v1/bin /usr/src/versions/v1/plugins
        ln -s v1 /usr/src/versions/current
        cp "$(command -v file)" /usr/src/versions/v1/bin/tool
        echo data >/usr/src/versions/v1/plugins/data
        for path in /usr/src/versions/current /usr/src/versions; do
            rm -rf "$BUNDELF_CODE_PATH"
            output=$(BUNDELF_MERGE_BINDIRS="" BUNDELF_BINARIES="/usr/src/versions/current/bin/tool" BUNDELF_DYNAMIC_PATHS="$path" make_bundle 2>&1) && status=0 || status=$?
            echo "$output"
            assert "error names a file that is missing behind a symlink in '$path'" "[ $status -ne 0 ] && grep \"ERROR: Cannot copy '/usr/src/versions/current/plugins/data'\" <<< ${output@Q} >/dev/null"
        done
        rm -rf "$BUNDELF_CODE_PATH"
        # With merged directories, the program is also in /bin
        BUNDELF_BINARIES="/usr/src/versions/v1/bin/tool" BUNDELF_DYNAMIC_PATHS="/usr/src/versions" PERMITTED_COPIES="bin/tool|usr/src/versions/v1/bin/tool" make_bundle || exit 1

        # A directory that tar and find cannot read completely
        mkdir "$fake/find"
        printf '#!/bin/sh\n%s "$@" || exit\ncase "$1" in x*) exit 1;; esac\n' "$(command -v tar)" >"$fake/find/tar"
        printf '#!/bin/sh\n%s "$@"\ncase "$1" in /usr/src/app|-H) exit 1;; esac\n' "$(command -v find)" >"$fake/find/find"
        chmod +x "$fake"/find/*
        rm -rf "$BUNDELF_CODE_PATH"
        output=$(PATH="$fake/find:$PATH" make_bundle 2>&1) && status=0 || status=$?
        echo "$output"
        assert "unreadable directory stops the build" "[ $status -ne 0 ] && grep -q \"ERROR: Cannot copy '/usr/src/app'\" <<< ${output@Q}"
        rm -rf "$BUNDELF_CODE_PATH"
        output=$(PATH="$fake/find:$PATH" BUNDELF_DYNAMIC_PATHS="" BUNDELF_EXTRA_LIBS="/usr/lib/linked" make_bundle 2>&1) && status=0 || status=$?
        echo "$output"
        assert "unreadable directory of libraries stops the build" "[ $status -ne 0 ] && grep -q \"ERROR: Cannot read all of '/usr/lib/linked'\" <<< ${output@Q}"

        # A sort that fails when it writes the last list
        mkdir "$fake/sort"
        printf '#!/bin/sh\ncase "$2" in */libs-copied-final) [ -s "$BUNDELF_CODE_PATH/.binelfs" ] && exit 1;; esac\nexec %s "$@"\n' "$(command -v sort)" >"$fake/sort/sort"
        chmod +x "$fake/sort/sort"
        rm -rf "$BUNDELF_CODE_PATH"
        ! PATH="$fake/sort:$PATH" make_bundle || exit 1
        output=$("$BUNDELF_PATH/make-bundelf-bundle.sh" --verify 2>&1) && status=0 || status=$?
        echo "$output"
        assert "bundle with an incomplete list fails verification" "[ $status -ne 0 ] && grep -q 'No complete bundle' <<< ${output@Q}"

        # Files that need no patch
        rm -rf "$BUNDELF_CODE_PATH"
        output=$(BUNDELF_BINARIES="" make_bundle 2>&1) && status=0 || status=$?
        echo "$output"
        assert "bundle with nothing to patch gives a warning" "[ $status -eq 0 ] && grep -q 'WARNING: .*contains no binaries' <<< ${output@Q}"

        # Inputs that give an empty bundle
        rm -rf "$BUNDELF_CODE_PATH"
        output=$(BUNDELF_BINARIES="" BUNDELF_DYNAMIC_PATHS="/no-such-directory" make_bundle 2>&1) && status=0 || status=$?
        echo "$output"
        assert "an empty bundle stops the build" "[ $status -ne 0 ] && grep -q 'ERROR: .*is empty' <<< ${output@Q}"

        output=$(BUNDELF_CODE_PATH=/no-such-bundle "$BUNDELF_PATH/make-bundelf-bundle.sh" --verify 2>&1) && status=0 || status=$?
        echo "$output"
        assert "verification of a missing bundle fails" "[ $status -ne 0 ]"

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
