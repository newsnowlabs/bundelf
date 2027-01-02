#!/bin/bash

# Test 13: Libraries And Programs That Symlinks Lead To
# -----------------------------------------------------
# - A library is an absolute symlink, as Debian's alternatives system makes, e.g. for libblas.so.3
# - A library is a chain of relative symlinks
# - A directory in BUNDELF_DYNAMIC_PATHS contains symlinks to libraries, programs and directories

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/library-symlinks-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        # Make: libmagic.so.1 -> /etc/alternatives/libmagic.so.1 -> <libdir>/magic/libmagic.so.1.0.0
        lib=$(ldd "$(command -v file)" | awk '$1 == "libmagic.so.1" { print $3 }')
        libdir=$(dirname "$lib")
        real=$(realpath "$lib")
        mkdir -p "$libdir/magic" /etc/alternatives
        mv "$real" "$libdir/magic/"
        ln -s "$libdir/magic/$(basename "$real")" /etc/alternatives/libmagic.so.1
        ln -sfn /etc/alternatives/libmagic.so.1 "$lib"

        # A chain of relative symlinks, whose last step leads to another directory
        extra=/usr/lib/extra
        mkdir -p "$extra/deep"
        cp "$libdir/magic/$(basename "$real")" "$extra/deep/chain.so.1.0"
        ln -s deep/chain.so.1.0 "$extra/chain.so.1.0"
        ln -s chain.so.1.0 "$extra/chain.so.1"
        ln -s chain.so.1 "$extra/chain.so"

        # A program whose library is an absolute symlink beside it, and a plugin that no program names
        app=/usr/src/app
        mkdir -p "$app" /usr/src/host
        cp "$(command -v file)" "$app/prog"
        patchelf --set-rpath '$ORIGIN' "$app/prog"
        cp "$libdir/magic/$(basename "$real")" /usr/src/host/lib.so
        ln -s /usr/src/host/lib.so "$app/libmagic.so.1"
        ln -s /usr/src/host/lib.so "$app/plugin.so"

        # Symlinks to a program, and a symlink to a directory
        mkdir "$app/bin"
        ln -s "$app/prog" "$app/bin/prog-link"
        ln -s app /usr/src/current
        # The same directory by two paths, one of them through a symlink, with a symlink to a program outside it
        mkdir -p /usr/src/v1/sub
        ln -s v1 /usr/src/latest
        ln -s /usr/src/host/tool /usr/src/v1/sub/tool
        cp "$(command -v file)" /usr/src/host/tool

        # Relative symlinks to a program and a library that are not listed, and a symlink to a text file
        mkdir -p /usr/src/tools /usr/src/user
        cp "$(command -v file)" /usr/src/tools/tool
        cp /usr/src/host/lib.so /usr/src/tools/lib.so
        echo "echo script" >/usr/src/tools/script
        ln -s ../tools/tool ../tools/lib.so /usr/src/user/
        ln -s /usr/src/tools/script /usr/src/user/script
        checksum=$(sha256sum /usr/src/host/lib.so)

        # A plugin that a symlink in another directory leads to, and that needs a library
        plugins=/usr/src/plugins
        mkdir -p "$plugins/x/y"
        cp /usr/src/host/lib.so "$plugins/x/y/plugin.so"
        patchelf --add-needed libmagic.so.1 --set-soname plugin.so "$plugins/x/y/plugin.so"
        ln -s x/y/plugin.so "$plugins/plugin.so"

        # A symlink to an object file, which is not a program or library
        echo '.globl _start; _start: ret' | as -o /usr/src/host/object.o -
        ln -s /usr/src/host/object.o /usr/src/user/object.o

        # A symlink to a program, and a listed program with the same name. With BUNDELF_MERGE_BINDIRS, the listed program is
        # in the bundle at the path that the symlink leads to.
        mkdir -p /usr/src/listed
        cp "$(command -v patchelf)" /usr/src/listed/clash
        cp "$(command -v file)" /bin/clash
        ln -s ../../../bin/clash /usr/src/user/clash

        # A program that finds its library in a symlink to a directory, which has another depth than the symlink. The name of
        # the symlink sorts after the directory.
        two=/usr/src/two
        mkdir -p "$two/bin" "$two/arch/x/lib"
        ln -s arch/x/lib "$two/lib"
        cp "$plugins/x/y/plugin.so" "$two/arch/x/lib/libtwo.so"
        patchelf --set-soname libtwo.so "$two/arch/x/lib/libtwo.so"
        cp "$(command -v file)" "$two/bin/prog"
        patchelf --add-needed libtwo.so --set-rpath "$two/lib" "$two/bin/prog"

        # Absolute symlinks to a directory and to a text file in the same application
        ln -s "$two/arch" "$two/current"
        echo text >"$two/arch/config"
        ln -s "$two/arch/config" "$two/bin/config"

        # Absolute symlinks to a library in the same directory, and to one program that is not listed
        mkdir -p /usr/src/same
        cp "$plugins/x/y/plugin.so" /usr/src/same/libsame.so.1
        patchelf --set-soname libsame.so.1 /usr/src/same/libsame.so.1
        ln -s /usr/src/same/libsame.so.1 /usr/src/same/libsame.so
        cp "$(command -v file)" /usr/src/host/many
        ln -s /usr/src/host/many /usr/src/same/many1
        ln -s /usr/src/host/many /usr/src/same/many2

        # Symlinks to a program in BUNDELF_BINARIES
        ln -s "$(command -v file)" /usr/src/user/file-link

        record_binary_path "file"
        log_versions file
        export BUNDELF_BINARIES="file /usr/src/listed/clash" BUNDELF_EXTRA_LIBS="$extra/chain.so"
        export BUNDELF_DYNAMIC_PATHS="$app/bin $app $plugins /usr/src/current /usr/src/user /usr/src/latest/sub /usr/src/v1 /usr/src/latest $two /usr/src/same"
        # The files above are copies of a few programs and libraries, and each must stay at its path
        PERMITTED_COPIES='(usr/)?bin/file|usr/src/(app|two/bin)/prog|usr/src/(latest|v1)/sub/tool|usr/src/user/(tool|clash)|usr/src/same/many[12]'
        PERMITTED_COPIES+='|.*/libmagic.so.1|usr/lib/extra/chain.so.1.0|usr/src/app/plugin.so|usr/src/user/lib.so'
        PERMITTED_COPIES+='|usr/src/plugins/x/y/plugin.so'
        # A library that a symlink in another directory leads to needs a copy there, if RPATHs are relative
        [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] || PERMITTED_COPIES+='|usr/src/plugins/plugin.so'
        make_bundle || exit 1
        assert "the library of the build system is unchanged" "[ \"$checksum\" = \"$(sha256sum /usr/src/host/lib.so)\" ]"
        assert "message names a program that is included" "grep \"Including '/usr/src/tools/tool' in the bundle, because the symlink '/usr/src/user/tool'\" /tmp/make-bundle.log >/dev/null"
        assert "object file is not included" "[ -L \"$BUNDELF_CODE_PATH/usr/src/user/object.o\" ]"
        assert "warning names a symlink out of the bundle" "grep \"WARNING: Symlink '/usr/src/user/script' leads out of the bundle, to '/usr/src/tools/script'\" /tmp/make-bundle.log >/dev/null"

        # Absolute symlinks to directories that are not in the bundle: one with a library, and one with only a text file
        mkdir -p /usr/src/outside/lib /usr/src/outside/text /usr/src/holder
        cp /usr/src/host/lib.so /usr/src/outside/lib/
        echo text >/usr/src/outside/text/file
        ln -s /usr/src/outside/text /usr/src/holder/text
        (
            export BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-outside" BUNDELF_BINARIES="" BUNDELF_EXTRA_LIBS="" BUNDELF_DYNAMIC_PATHS=/usr/src/holder
            make_bundle || exit 1
            assert "warning names a symlink to a directory of text files" "grep \"WARNING: Symlink '/usr/src/holder/text' leads out of the bundle\" /tmp/make-bundle.log >/dev/null" || exit 1
            rm -rf "$BUNDELF_CODE_PATH"
            ln -s /usr/src/outside/lib /usr/src/holder/lib
            ! make_bundle || exit 1
            assert "symlink to a directory of libraries is reported" "grep \"symlink: .*/holder/lib ... BAD .*/outside/lib/lib.so'\" /tmp/make-bundle.log >/dev/null"
        ) || exit 1

        # Hard links to a program in directories of different depths. Run the script with the find of BusyBox, if the system
        # has it. make_bundle() itself needs the find of GNU.
        mkdir -p /usr/src/links/a/b /tmp/busybox
        cp "$(command -v file)" /usr/src/links/a/b/linked
        ln /usr/src/links/a/b/linked /usr/src/links/linked
        [ ! -e /bin/busybox ] || ln -s /bin/busybox /tmp/busybox/find
        (
            export BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-links" BUNDELF_BINARIES="" BUNDELF_EXTRA_LIBS="" BUNDELF_DYNAMIC_PATHS=/usr/src/links
            PATH="/tmp/busybox:$PATH" bash "$BUNDELF_PATH/make-bundelf-bundle.sh" --bundle
        ) || exit 1

        # Make the bundled library a symlink out of the bundle
        cp -p "$BUNDELF_CODE_PATH$lib" /tmp/bundled-lib
        ln -sf "$lib" "$BUNDELF_CODE_PATH$lib"
        output=$("$BUNDELF_PATH/make-bundelf-bundle.sh" --verify 2>&1) && status=0 || status=$?
        echo "$output"
        assert "verification fails" "[ $status -ne 0 ]"
        assert "symlink out of the bundle is reported" "grep -qE 'symlink: .*libmagic.so.1 .*leads out of the bundle' <<< ${output@Q}"
        assert "dependency outside the bundle is reported" "grep -qE '^- /.* libmagic.so.1$' <<< ${output@Q}"
        assert "library outside the bundle is reported" "grep -q 'is outside the bundle' <<< ${output@Q}"
        rm "$BUNDELF_CODE_PATH$lib"
        cp -p /tmp/bundled-lib "$BUNDELF_CODE_PATH$lib"

        print_test_summary
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        # The target images do not contain 'file' or its library
        verify_bundle_structure "file"
        verify_bundle_execution "file" "--version" "^file-"

        run_bundled "$BUNDELF_CODE_PATH/usr/src/app/prog" --version
        assert "program with a symlink to a library beside it runs" "grep -q '^prog-' <<< ${OUTPUT@Q}"

        for name in linked a/b/linked; do
            run_bundled "$BUNDELF_CODE_PATH-links/usr/src/links/$name" --version
            assert "hard link '$name' runs" "grep '^linked-' <<< ${OUTPUT@Q} >/dev/null"
        done

        app="$BUNDELF_CODE_PATH/usr/src/app"
        run_bundled "$app/bin/prog-link" --version
        assert "symlink to a program runs" "grep -qE '^prog(-link)?-[0-9]' <<< ${OUTPUT@Q}"
        assert "symlink to a program is not a copy" "[ -L \"$app/bin/prog-link\" ]"
        run_bundled "$BUNDELF_CODE_PATH/usr/src/user/tool" --version
        assert "program that a relative symlink leads to runs" "grep -qE '^tool-' <<< ${OUTPUT@Q}"
        run_bundled "$BUNDELF_CODE_PATH/usr/src/user/clash" --version
        assert "symlink leads to its program, and not to a listed program with the same name" "grep -q 'magic file from' <<< ${OUTPUT@Q}"
        run_bundled "$BUNDELF_CODE_PATH/usr/src/two/bin/prog" --version
        assert "program with a library in a symlink to a directory runs" "grep -q '^prog-' <<< ${OUTPUT@Q}"
        assert "absolute symlink to a directory leads to the copy in the bundle" "[ \"$(realpath "$BUNDELF_CODE_PATH/usr/src/two/current")\" = \"$BUNDELF_CODE_PATH/usr/src/two/arch\" ]"
        assert "absolute symlink to a text file leads to the copy in the bundle" "[ \"$(realpath "$BUNDELF_CODE_PATH/usr/src/two/bin/config")\" = \"$BUNDELF_CODE_PATH/usr/src/two/arch/config\" ]"
        for name in libsame.so many2 many1; do
            [ -L "$BUNDELF_CODE_PATH/usr/src/same/$name" ] && links="${links:-}$name "
        done
        echo "Symlinks: $links"
        assert "symlink to a library in the same directory stays a symlink" "[[ '$links' = libsame.so* ]]"
        assert "one of two symlinks to a program leads to the copy at the other" "[ $(wc -w <<< "$links") -eq 2 ]"
        run_bundled "$BUNDELF_CODE_PATH/usr/src/same/many1" --version
        run_bundled "$BUNDELF_CODE_PATH/usr/src/same/many2" --version
        run_bundled "$BUNDELF_CODE_PATH/usr/src/user/file-link" --version
        file_path="$BUNDELF_CODE_PATH/$(find_binary_path file)"
        assert "symlink leads to the copy of a listed program" "[ \"$(realpath "$BUNDELF_CODE_PATH/usr/src/user/file-link")\" = \"$(realpath "$file_path")\" ]"
        run_bundled "$BUNDELF_CODE_PATH/usr/src/latest/sub/tool" --version
        assert "program in overlapping paths runs" "grep -qE '^tool-' <<< ${OUTPUT@Q}"
        assert "symlink to a directory leads to its files" "[ -f \"$BUNDELF_CODE_PATH/usr/src/current/prog\" ]"

        extra="$BUNDELF_CODE_PATH/usr/lib/extra"
        assert "symlinks in one directory stay symlinks" "[ -L \"$extra/chain.so\" ] && [ -L \"$extra/chain.so.1\" ]"
        assert "last symlink of the chain is a file" "[ -f \"$extra/chain.so.1.0\" ] && [ ! -L \"$extra/chain.so.1.0\" ]"

        for lib in usr/src/app/libmagic.so.1 usr/src/app/plugin.so usr/src/plugins/plugin.so usr/src/plugins/x/y/plugin.so usr/src/user/lib.so usr/src/two/lib/libtwo.so usr/src/two/arch/x/lib/libtwo.so usr/src/two/current/x/lib/libtwo.so usr/src/same/libsame.so usr/lib/extra/chain.so; do
            path=$(realpath "$BUNDELF_CODE_PATH/$lib") || true
            assert "$lib is in the bundle" "[[ -f \"$path\" && \"$path\" = \"$BUNDELF_CODE_PATH\"/* ]]"
            status=0
            list=$("$BUNDELF_CODE_PATH/lib/ld" --list "$BUNDELF_CODE_PATH/$lib" 2>&1) || status=$?
            echo "$list"
            assert "the dynamic linker loads $lib" "[ $status -eq 0 ]"
            outside=$(sed -n 's/.*=> *//p' <<< "$list" | grep -v "^$BUNDELF_CODE_PATH/" || true)
            assert "$lib uses only libraries in the bundle" "[ -z ${outside@Q} ]"
        done

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
