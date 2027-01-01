#!/bin/bash

# Test 14: Unusual Filenames
# --------------------------
# A directory in BUNDELF_DYNAMIC_PATHS contains programs and a library whose paths contain spaces or percent signs.
# The path of the bundle contains characters that are special in regular expressions and sed commands.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/unusual!|&(+)-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        # Each program finds the library beside it, in the directory whose name contains a space
        app="/usr/src/names/my app"
        mkdir -p "$app"
        cp "$(command -v file)" "$app/my file"
        patchelf --set-rpath '$ORIGIN' "$app/my file"
        cp "$app/my file" "$app/100%s"
        cp -L "$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')" "$app/libmagic.so.1"

        log_versions file
        # The programs with unusual names are copies of one program
        PERMITTED_COPIES='usr/src/names/my app/(my file|100%s)|(usr/src|bin)/dotted|words/dynamically linked/(prog.o|static)|(usr/src|bin)/static'
        export BUNDELF_DYNAMIC_PATHS="/usr/src/names"
        make_bundle || exit 1

        # A second bundle, of files whose names contain the words that 'file' uses for a program, or the ending of an
        # object file. The first program is static, so it needs no patch.
        words="/usr/src/words/dynamically linked"
        mkdir -p "$words"
        echo '.globl _start; _start: ret' | as -o /tmp/static.o -
        ld -o "$words/static" /tmp/static.o
        cp "$(command -v file)" "$words/prog.o"

        # A static program in BUNDELF_BINARIES
        cp "$words/static" /usr/src/static

        # The paths of these files contain '..' and '.'. The script's verification finds a wrong RPATH.
        cp "$(command -v file)" /usr/src/dotted
        cd /usr/src
        BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-2" BUNDELF_BINARIES="/usr/lib/../src/dotted /usr/src/static" BUNDELF_DYNAMIC_PATHS="./words" make_bundle || exit 1
        static="$BUNDELF_CODE_PATH-2/usr/src/static"
        [ -z "$BUNDELF_MERGE_BINDIRS" ] || static="$BUNDELF_CODE_PATH-2/bin/static"
        assert "static program is unchanged" "cmp /usr/src/static \"$static\""

        # A bundle with a static program and a library, but no program that needs a patch
        BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-3" BUNDELF_BINARIES="/usr/src/static" BUNDELF_DYNAMIC_PATHS="" BUNDELF_EXTRA_LIBS="$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')" make_bundle || exit 1
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        # The target images do not contain 'file' or its library
        app="$BUNDELF_CODE_PATH/usr/src/names/my app"
        for name in 'my file' '100%s'; do
            run_bundled "$app/$name" --version
            assert "'$name' runs" "grep -q '^$name-' <<< ${OUTPUT@Q}"

            status=0
            list=$("$BUNDELF_CODE_PATH/lib/ld" --list "$app/$name" 2>&1) || status=$?
            echo "$list"
            assert "the dynamic linker loads '$name'" "[ $status -eq 0 ]"
            assert "'$name' uses the library beside it" "grep -q 'libmagic.so.1 => .*/unusual!|&(+)-bundle/.*usr/src/names/my app/libmagic.so.1 ' <<< ${list@Q}"
        done

        # From here, inspect the second bundle
        BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-2"
        run_bundled "$BUNDELF_CODE_PATH/words/dynamically linked/prog.o" --version
        [ -n "$BUNDELF_MERGE_BINDIRS" ] && dotted=bin/dotted || dotted=usr/src/dotted
        run_bundled "$BUNDELF_CODE_PATH/$dotted" --version

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
