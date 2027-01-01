#!/bin/bash

# Test 18: An Application With Its Own Libraries
# ----------------------------------------------
# An application in /opt has its own library, and the system has another library with the same name. The program is also
# listed through a symlink in /usr/bin. Plugins have their own libraries too.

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
        # A library without an RPATH, which finds the library of the application only if the program loads it
        cp "$app/lib/libmagic.so.1" "$app/lib/libmid.so.1"
        patchelf --remove-rpath --set-soname libmid.so.1 --add-needed libmagic.so.1 "$app/lib/libmid.so.1"

        # A plugin that finds one library through its own RPATH, and others through the RPATH of the program that loads it. On
        # the build system, the dynamic linker does not find libmid.so.1 without the program.
        # Also a library that has an interpreter.
        cp "$(command -v file)" "$app/lib/libprogram.so.1"
        mkdir -p "$app/plugins" "$app/plugin.libs"
        cp "$app/lib/libmagic.so.1" "$app/plugin.libs/libgood.so.1"
        patchelf --set-soname libgood.so.1 "$app/plugin.libs/libgood.so.1"
        cp "$app/lib/libmagic.so.1" "$app/plugins/good.so"
        patchelf --set-soname good.so --add-needed libgood.so.1 --add-needed libmid.so.1 --add-needed libmagic.so.1 --set-rpath '$ORIGIN/../plugin.libs' "$app/plugins/good.so"

        log_versions file
        export BUNDELF_BINARIES="prog" BUNDELF_DYNAMIC_PATHS="$app" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="$app/lib $app/plugin.libs"
        # The program is at the path of the symlink and in the application, and the bundle has the libraries of both
        PERMITTED_COPIES='(usr/)?bin/prog|opt/private-app/(bin/prog|lib/libprogram.so.1)|.*/libmagic.so.1[0-9.]*'
        make_bundle || exit 1
        assert "another library of a plugin, whose RPATH contains only its own libraries, gives a warning" "grep 'plugins/good.so ... WARNING' /tmp/make-bundle.log >/dev/null"
        for lib in libmid.so.1 libprogram.so.1; do
            assert "another library of $lib, which has no RPATH, gives a warning" "grep '$lib ... WARNING' /tmp/make-bundle.log >/dev/null"
        done

        # Bundles that do not have the library of the application, or in which a program finds the library of another one.
        # Run the script without make_bundle(), which also fails if the bundle has duplicate files.
        fails() {
            local message="${2:-"libmagic.so.1 is '.*', but the original file loads '"}"
            rm -rf "$BUNDELF_CODE_PATH-2"
            output=$(export BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-2"; bash "$BUNDELF_PATH/make-bundelf-bundle.sh" --bundle 2>&1) && status=0 || status=$?
            echo "$output"
            assert "$1" "[ $status -ne 0 ] && grep \"$message\" <<< ${output@Q} >/dev/null"
        }
        names_directory() {
            assert "message names the directory '$1'" "grep \"^The bundle does not find .* BUNDELF_EXTRA_SYSTEM_LIB_PATHS: $1\$\" <<< ${output@Q} >/dev/null"
        }
        BUNDELF_DYNAMIC_PATHS="" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="" fails "library of the system, in place of the application's library, is reported"
        names_directory "$app/lib"
        BUNDELF_BINARIES="file" fails "library of the application, in place of the system's library, is reported"
        cd /opt
        mkdir empty
        for dir in private-app .//empty/../private-app; do
            BUNDELF_BINARIES="file" BUNDELF_DYNAMIC_PATHS="$dir" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="" \
                fails "library of the system is reported if the path of the application is '$dir'"
            assert "program that uses the same library correctly is not reported" "grep '/file ... GOOD' <<< ${output@Q} >/dev/null"
            BUNDELF_BINARIES="file" BUNDELF_DYNAMIC_PATHS="$dir" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="/private-app/lib" \
                fails "library of the application is reported if the path of the application is '$dir'"
        done

        # A relative path that contains a copy of a library of the system. With a separate --verify, its original is not known.
        mkdir -p same/lib
        cp -L "$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')" same/lib/libmagic.so.1
        (
            export BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-2" BUNDELF_BINARIES="file" BUNDELF_DYNAMIC_PATHS="same" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="/same/lib"
            rm -rf "$BUNDELF_CODE_PATH"
            make_bundle && assert "separate verification passes" "\"$BUNDELF_PATH/make-bundelf-bundle.sh\" --verify"
        ) || exit 1
        cd - >/dev/null

        # A program in BUNDELF_EXTRA_LIBS. Its name contains the suffix of a library, but does not end with it.
        mkdir -p /usr/libexec
        cp "$(command -v file)" /usr/libexec/private.solver
        BUNDELF_BINARIES="" BUNDELF_EXTRA_LIBS=/usr/libexec/private.solver fails "wrong library of a program in BUNDELF_EXTRA_LIBS is reported"

        # A program without an RPATH, whose launcher sets LD_LIBRARY_PATH
        mkdir -p /opt/launched/lib
        cp "$(command -v file)" /opt/launched/prog
        cp "$app/lib/libmagic.so.1" /opt/launched/lib/
        export BUNDELF_BINARIES="" BUNDELF_DYNAMIC_PATHS=/opt/launched BUNDELF_EXTRA_SYSTEM_LIB_PATHS=/opt/launched/lib
        fails "library that only the launcher of a program finds is reported"
        (
            export BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-2"
            rm -rf "$BUNDELF_CODE_PATH"
            LD_LIBRARY_PATH=/opt/launched/lib make_bundle
        ) || exit 1

        # Plugins that do not work in the bundle give a warning, because the script does not know if the application uses them
        warns() {
            rm -rf "$BUNDELF_CODE_PATH-2"
            output=$(export BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-2"; make_bundle 2>&1) && status=0 || status=$?
            echo "$output"
            assert "$1" "[ $status -eq 0 ] && grep -A1 '/plugin.so ... WARNING' <<< ${output@Q} | grep \"$2\" >/dev/null"
            assert "the number of warnings is given" "grep '^WARNING: 1 of the libraries' <<< ${output@Q} >/dev/null"
        }

        # A plugin with its own library, in a directory that is after that of the system in alphabetical order
        export BUNDELF_BINARIES="file" BUNDELF_EXTRA_SYSTEM_LIB_PATHS=""
        plugins=/usr/local/private-plugins
        mkdir -p "$plugins/lib"
        cp "$app/lib/libmagic.so.1" "$plugins/lib/"
        cp "$app/lib/libmagic.so.1" "$plugins/plugin.so"
        patchelf --set-soname plugin.so --add-needed libmagic.so.1 --set-rpath '$ORIGIN/lib' "$plugins/plugin.so"
        BUNDELF_DYNAMIC_PATHS="$plugins" warns "library of the system, in place of the plugin's library, gives a warning" \
            "libmagic.so.1 is '.*', but the original file loads '"
        names_directory "$plugins/lib"

        # A plugin in /opt, whose library no directory of the RPATH contains
        mv "$plugins" /opt/plugins
        mv /opt/plugins/lib/libmagic.so.1 /opt/plugins/lib/libown.so.1
        patchelf --set-soname libown.so.1 /opt/plugins/lib/libown.so.1
        patchelf --replace-needed libmagic.so.1 libown.so.1 /opt/plugins/plugin.so
        BUNDELF_DYNAMIC_PATHS="/opt/plugins" warns "library of a plugin that the RPATH does not find gives a warning" "libown.so.1.*No such file"
        names_directory /opt/plugins/lib

        # An optional plugin that the build system cannot load, because it does not have one of the libraries
        patchelf --remove-needed libown.so.1 --add-needed libown.so.1 --add-needed libbundelf-missing.so.1 /opt/plugins/plugin.so
        BUNDELF_DYNAMIC_PATHS="/opt/plugins" warns "plugin that the build system cannot load gives a warning" "No such file"
        names_directory /opt/plugins/lib
        BUNDELF_DYNAMIC_PATHS="/opt/plugins" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="/opt/plugins/lib" warns "the plugin gives a warning if its directory is listed" "No such file"
        assert "message does not name a directory that is listed" "! grep 'Add these directories' <<< ${output@Q}"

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
