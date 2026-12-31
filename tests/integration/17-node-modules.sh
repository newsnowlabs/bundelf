#!/bin/bash

# Test 17: Node Modules
# ---------------------
# Bundles Node with native modules ('.node' files), which node loads at run time:
# - In Debian, OpenVSCode, whose own node needs glibc
# - In Alpine, the musl build of node, whose executable patchelf corrupts if the interpreter is set twice, and an npm
#   package that includes files for several processor architectures

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

OPENVSCODE_VERSION="1.109.5"
NODE_VERSION="22.24.0"
APP="/usr/src/node-app"

# Set final bundle path before sourcing utils
export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/node-modules-bundle"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."

        case "$(uname -m)" in
            x86_64) arch="x64" ;;
            aarch64) arch="arm64" ;;
            *) echo "Unsupported architecture"; exit 1 ;;
        esac

        mkdir -p "$APP"
        if command -v apk >/dev/null; then
            apk add --no-cache curl libstdc++ xz
            mkdir /tmp/node
            curl -fsSL --retry 3 "https://unofficial-builds.nodejs.org/download/release/v$NODE_VERSION/node-v$NODE_VERSION-linux-$arch-musl.tar.xz" |
                tar xJ -C /tmp/node --strip-components=1
            cp /tmp/node/bin/node "$APP/node"
            # argon2 includes its musl builds for amd64 and arm64. Without install scripts, npm cannot compile it instead.
            (cd "$APP" && echo '{}' >package.json && PATH="/tmp/node/bin:$PATH" npm install --no-audit --no-fund --ignore-scripts argon2@0.45.3)
        else
            apt-get update
            apt-get install -y --no-install-recommends curl ca-certificates
            curl -fsSL --retry 3 "https://github.com/gitpod-io/openvscode-server/releases/download/openvscode-server-v$OPENVSCODE_VERSION/openvscode-server-v$OPENVSCODE_VERSION-linux-$arch.tar.gz" |
                tar xz -C "$APP" --strip-components=1

            # kerberos.node opens this library by name at run time, so ldd does not report it
            apt-get install -y --no-install-recommends libgssapi-krb5-2
            export BUNDELF_EXTRA_LIBS="/usr/lib/*-linux-gnu/libgssapi_krb5.so.2"
        fi

        # List the native modules that load without a bundle: others are for another architecture or operating system
        find "$APP" -name '*.node' | while IFS= read -r module; do
            if "$APP/node" -e "require('$module')" >/dev/null 2>&1; then echo "$module"; fi
        done >"$BUNDELF_CODE_PATH.modules"
        cat "$BUNDELF_CODE_PATH.modules"
        assert "native modules load without a bundle" "[ -s \"$BUNDELF_CODE_PATH.modules\" ]"

        log_versions patchelf
        export BUNDELF_DYNAMIC_PATHS="$APP" BUNDELF_NODE_PATH="$APP/node"
        # OpenVSCode contains some files twice. On Debian, /lib and /usr/lib are one directory, but not in the bundle, so
        # the script copies a library that is found by both paths to each of them.
        PERMITTED_COPIES="${APP#/}/.*/(apply-seccomp|kerberos.node)|(usr/)?lib/[^/]*/libgssapi_krb5.so.[0-9.]*"
        make_bundle || exit 1
        assert "BUNDELF_NODE_PATH gives a warning" "grep 'WARNING: BUNDELF_NODE_PATH is ignored' /tmp/make-bundle.log >/dev/null"

        print_test_summary
        ;;

    verify)
        echo "Phase: Verifying bundle..."

        node="$BUNDELF_CODE_PATH$APP/node"
        assert "node runs" "run_bundled \"$node\" --version"
        while IFS= read -r module; do
            assert "node loads ${module##*/}" "run_bundled \"$node\" -e \"require('$BUNDELF_CODE_PATH$module')\""
        done <"$BUNDELF_CODE_PATH.modules"

        if [ -f "$BUNDELF_CODE_PATH$APP/out/server-main.js" ]; then
            assert "OpenVSCode starts" "run_bundled \"$node\" \"$BUNDELF_CODE_PATH$APP/out/server-main.js\" --version"
        fi

        print_test_summary
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
esac
