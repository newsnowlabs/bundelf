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
        
        export BUNDELF_BINARIES="git"
        export BUNDELF_DYNAMIC_PATHS="$(git --exec-path)"

        echo "Creating $PRIMARY_BIN bundle in $BUNDELF_CODE_PATH..."
        record_binary_path "$PRIMARY_BIN"
        log_versions git
        # Debian's git package contains two copies of git
        PERMITTED_COPIES='(usr/)?bin/git|usr/lib/git-core/git'
        make_bundle || exit 1

        # The check of the bundle's files must find a symlink that has become a copy
        helpers="$BUNDELF_CODE_PATH$(git --exec-path)"
        cp "$helpers/git-remote-http" "$helpers/copy"
        assert "check finds a copy" "! check_duplicates"
        rm "$helpers/copy"
        assert "bundle without the copy passes" "check_duplicates"

        # A bundle of the helpers, whose symlinks lead to a git that is not listed
        PERMITTED_COPIES=
        BUNDELF_BINARIES="" BUNDELF_CODE_PATH="$BUNDELF_CODE_PATH-helpers" make_bundle || exit 1
        ;;

    verify)
        echo "Phase: Verifying bundle..."
        
        # List bundle contents for debugging
        find "$BUNDELF_CODE_PATH" -type f

        # 1. Verify bundle structure
        verify_bundle_structure "$PRIMARY_BIN"

        # 2. Test basic git functionality
        verify_bundle_execution "$PRIMARY_BIN" "--version" "git version"

        # 3. Create a repository and commit a file
        rel_path=$(find_binary_path "$PRIMARY_BIN") || exit 1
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

        # 5. The helpers include many symlinks to git
        helpers=$(dirname "$helper")
        assert "symlink to git stays a symlink" "[ -L \"$helpers/git-add\" ]"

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
