#!/bin/bash

# Test 07: Simple Git Test with helper tools
# ------------------------------------------
# Bundles and verifies git and required off-PATH helper binaries.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TEST_NAME="simple-git"
BUNDLE_NAME="git"
PRIMARY_BIN="git"

# Set final bundle path before sourcing utils
export BUNDELF_CODE_PATH="${BUNDELF_BUNDLES_PATH}/${BUNDLE_NAME}"

source "$SCRIPT_DIR/../common/test-utils.sh"

# Initialise test environment (with validation)
init_test_env

case "${TEST_PHASE:-build}" in
    build)
        echo "Phase: Building bundle..."
        
        # Install required packages for bundle creation
        if command -v apk >/dev/null; then
            apk add --no-cache git
        elif command -v apt-get >/dev/null; then
            apt-get update && apt-get install -y git
        else
            echo "Unsupported package manager"
            exit 1
        fi

        # Create bundle directory if it doesn't exist
        mkdir -p "$BUNDELF_CODE_PATH"
        
        if [ -n "$BUNDELF_MERGE_BINDIRS" ]; then
          # BUNDELF_MERGE_BINDIRS does not keep the original paths, so list each binary (see README.md)
          export BUNDELF_BINARIES="git $(git --exec-path)/git-remote-http"
        else
          export BUNDELF_BINARIES="git"
          export BUNDELF_DYNAMIC_PATHS="/usr/libexec/git-core /usr/lib/git-core"
        fi

        echo "Creating $PRIMARY_BIN bundle in $BUNDELF_CODE_PATH..."
        log_versions git
        make_bundle || exit 1

        if [ -n "$BUNDELF_MERGE_BINDIRS" ]; then
          # Make the necessary links in the merged directory
          ln -s git-remote-http "$BUNDELF_CODE_PATH/bin/git-remote-https"
        fi
        ;;

    verify)
        echo "Phase: Verifying bundle..."
        
        # List bundle contents for debugging
        find "$BUNDELF_CODE_PATH" -type f

        # 1. Verify bundle structure
        verify_bundle_structure "$PRIMARY_BIN" "$BUNDELF_MERGE_BINDIRS"

        # 2. Test basic git functionality
        verify_bundle_execution "$PRIMARY_BIN" "--version" "git version" "$BUNDELF_MERGE_BINDIRS"

        # 3. Create a repository and commit a file
        rel_path=$(find_binary_path "$PRIMARY_BIN" "$BUNDELF_MERGE_BINDIRS") || exit 1
        git_bin="$BUNDELF_CODE_PATH/$rel_path"
        tmpd=$(mktemp -d)
        pushd "$tmpd" >/dev/null
        TESTS_TOTAL=$((TESTS_TOTAL + 1)); echo -n "Testing git init and commit ... "
        if run_bundled "$git_bin" init -q \
           && echo ok > f.txt \
           && run_bundled "$git_bin" add f.txt \
           && GIT_AUTHOR_NAME=a GIT_AUTHOR_EMAIL=a@a GIT_COMMITTER_NAME=a GIT_COMMITTER_EMAIL=a@a run_bundled "$git_bin" commit -qm msg; then
          echo -e "${GREEN}PASS${NC}"; TESTS_PASSED=$((TESTS_PASSED + 1));
        else
          echo -e "${RED}FAIL${NC}"; TESTS_FAILED=$((TESTS_FAILED + 1));
        fi
        popd >/dev/null
        rm -rf "$tmpd"

        # 4. Run an off-PATH helper: the connection must fail, but git must find and start git-remote-https
        helper=$(find "$BUNDELF_CODE_PATH" -name git-remote-https -print -quit)
        output=$(GIT_EXEC_PATH="$(dirname "$helper")" "$git_bin" ls-remote https://127.0.0.1:1/ 2>&1) || true
        echo "$output"
        assert "git starts git-remote-https" "grep -q 'unable to access' <<< ${output@Q}"

        # Print in-container summary and return its status
        status=0
        print_test_summary || status=$?
        cleanup_test_env
        exit $status
        ;;

    *)
        echo "Error: Unknown test phase '${TEST_PHASE}'"
        exit 1
        ;;
 esac

# Clean up
cleanup_test_env
