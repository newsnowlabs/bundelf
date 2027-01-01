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

        # Make a plugin: a library that no bundled binary depends on
        lib=$(ldd "$(command -v bash)" | awk '$3 ~ /^\// { lib = $3 } END { print lib }')
        mkdir -p /usr/lib/bundelf-test
        cp -L "$lib" /usr/lib/bundelf-test/plugin.so
        cp -L "$lib" /usr/lib/bundelf-test/foreign.so
        # Write the code of another processor architecture (RISC-V) into the ELF header
        printf '\363\000' | dd of=/usr/lib/bundelf-test/foreign.so bs=1 seek=18 conv=notrunc 2>/dev/null
        plugin="$BUNDELF_CODE_PATH/usr/lib/bundelf-test/plugin.so"

        # Another dynamic linker, whose name is before that of the real one in alphabetical order
        cp /usr/lib/bundelf-test/foreign.so /lib/ld-musl-a.so.1

        log_versions bash
        export BUNDELF_BINARIES="bash"
        export BUNDELF_EXTRA_LIBS="/usr/lib/bundelf-test"
        # The plugin is a copy of a library
        PERMITTED_COPIES="usr/lib/bundelf-test/plugin.so|.*/$(basename "$(realpath "$lib")")"
        make_bundle || exit 1

        assert "library for another architecture is skipped" "grep \"SKIPPED: '.*/foreign.so'\" /tmp/make-bundle.log >/dev/null"
        assert "library for another architecture is unchanged" "cmp /usr/lib/bundelf-test/foreign.so \"$BUNDELF_CODE_PATH/usr/lib/bundelf-test/foreign.so\""

        assert "only the dynamic linker that bash uses is in the bundle" "[ ! -e \"$BUNDELF_CODE_PATH/lib/ld-musl-a.so.1\" ]"

        assert "good bundle passes" "verify_bundle"

        # Remove the convenience symlink, so that only the library check can detect the missing loader
        loader=$(realpath "$BUNDELF_CODE_PATH/lib/ld")
        rm "$BUNDELF_CODE_PATH/lib/ld"
        assert "bundle without the symlink passes" "verify_bundle"
        mv "$loader" /tmp/loader
        assert "missing loader is reported" "! verify_bundle"
        for size in 0 1000; do
            head -c "$size" /tmp/loader >"$loader"
            chmod +x "$loader"
            assert "loader that is cut to $size bytes is reported" "! verify_bundle"
        done
        mv /tmp/loader "$loader"

        # Lists that omit a file, or all files
        for list in .binelfs .libelfs; do cp "$BUNDELF_CODE_PATH/$list" "/tmp/$list"; done
        for keep in 0 1; do
            for list in .binelfs .libelfs; do head -n "$keep" "/tmp/$list" >"$BUNDELF_CODE_PATH/$list"; done
            output=$(verify_bundle) && status=0 || status=$?
            echo "$output"
            assert "file that the lists omit is reported (they have $keep lines)" "[ $status -ne 0 ] && grep 'list: .*/plugin.so ... BAD' <<< ${output@Q} >/dev/null"
        done
        for list in .binelfs .libelfs; do cp "/tmp/$list" "$BUNDELF_CODE_PATH/$list"; done
        assert "bundle with the restored lists passes" "verify_bundle"

        bin=$(head -n 1 "$BUNDELF_CODE_PATH/.binelfs")

        # Add a wrong directory to the RPATH. The second and third paths have the correct start, and the third leads to a
        # directory that does not exist. The last one is not an absolute path.
        cp -p "$bin" /tmp/bin
        [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] && prefix="$BUNDELF_CODE_PATH" || prefix='$ORIGIN'
        for dir in /usr/lib "$prefix/../../../usr/lib" "$prefix/../../../no-such-directory/lib" lib; do
            patchelf --force-rpath --set-rpath "$(patchelf --print-rpath /tmp/bin):$dir" "$bin"
            output=$(verify_bundle) && status=0 || status=$?
            echo "$output"
            reported=$(grep 'RPATH: .* BAD' <<< "$output" | grep -cF "not '$dir'") || true
            assert "wrong directory '$dir' of an RPATH is reported" "[ $status -ne 0 ] && [ $reported -ge 1 ]"
            cp -p /tmp/bin "$bin"
        done

        # Require symbol versions that the bundled glibc does not have. musl ignores symbol versions.
        if grep -q 'GLIBC_2\.' "$bin"; then
            cp -p "$bin" /tmp/bin
            LC_ALL=C sed -i 's/GLIBC_2\./GLIBC_9./g' "$bin"
            assert "missing symbol version is reported" "! verify_bundle"
            cp -p /tmp/bin "$bin"
            assert "bundle with the restored program passes" "verify_bundle"
        fi

        # Write a type of relocation that does not exist into the program. glibc's loader reports this only when the program
        # runs.
        if command -v apk >/dev/null; then
            cp -p "$bin" /tmp/bin
            offset=$(readelf -SW "$bin" | sed -nr 's/.* \.rela\.dyn +RELA +[0-9a-f]+ ([0-9a-f]+) .*/\1/p')
            printf '\173' | dd of="$bin" bs=1 seek=$((0x$offset + 8)) conv=notrunc 2>/dev/null
            assert "unsupported relocation is reported" "! verify_bundle"
            cp -p /tmp/bin "$bin"
        fi

        # A plugin can need libraries that the build system does not have
        cp -p "$plugin" /tmp/plugin
        patchelf --add-needed libbundelf-missing.so.1 "$plugin"
        output=$(verify_bundle) || echo "$output"
        assert "missing library of a plugin gives a warning" "grep -A1 '/plugin.so ... WARNING' <<< ${output@Q} | grep 'libbundelf-missing.so.1' >/dev/null"
        assert "missing library of a plugin is permitted" "verify_bundle"

        # A damaged copy of a library that the loader can read on the build system
        head -c 9000 /tmp/plugin >"$plugin"
        assert "damaged plugin is reported" "! verify_bundle"

        # A file with only the debugging information of a library. glibc's loader refuses it.
        cp -p /usr/lib/bundelf-test/plugin.so /tmp/original-plugin
        objcopy --only-keep-debug "$lib" /usr/lib/bundelf-test/plugin.so
        cp /usr/lib/bundelf-test/plugin.so "$plugin"
        assert "file of debugging information is permitted" "verify_bundle"
        cp -p /tmp/original-plugin /usr/lib/bundelf-test/plugin.so

        # Libraries that the dynamic linker finds outside the bundle
        cp -L "$lib" "/usr/lib/libbundelf custom.so"
        cp -p /tmp/plugin "$plugin"
        patchelf --add-needed "libbundelf custom.so" "$plugin"
        assert "library outside the bundle, with a space in its name, is reported" "! verify_bundle"
        cp -p /tmp/plugin "$plugin"
        patchelf --add-needed "/usr/lib/libbundelf custom.so" "$plugin"
        assert "library outside the bundle, with a full path, is reported" "! verify_bundle"
        cp -p /tmp/plugin "$plugin"
        assert "restored bundle passes" "verify_bundle"

        # A dependency that is a relative path, which exists only in the current directory
        cp -p "$bin" /tmp/bin
        cp -L "$lib" /tmp/libprivate.so
        patchelf --set-soname ./libprivate.so /tmp/libprivate.so
        patchelf --add-needed ./libprivate.so "$bin"
        assert "library with a relative path is reported" "! (cd /tmp && verify_bundle)"
        cp -p /tmp/bin "$bin"

        # Add a dependency that exists nowhere
        patchelf --add-needed libbundelf-missing.so.1 "$bin"
        assert "missing library of a program is reported" "! verify_bundle"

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
