# BundELF Test Plan

## Test matrix

`tests/run-tests.sh` makes a bundle for each combination of these values:

- Distributions: `alpine:latest`, `debian:stable-slim`
- Architectures: `amd64`, `arm64`
- `BUNDELF_MERGE_BINDIRS`: empty, `1`
- `BUNDELF_LIBPATH_TYPE`: `relative`, `absolute`

This gives 2 × 2 × 2 × 2 = 16 configurations. The runner tests each bundle in containers of both distributions, with the architecture that the bundle was made for. An architecture that is not the host's needs QEMU user-mode emulation.

The options `--dist`, `--arch` and `--test` select part of the matrix.

## Directory structure

```
tests/
├── common/
│   └── test-utils.sh                  # Common test functions
├── integration/
│   ├── 01-simple-busybox.sh           # One binary with few dependencies
│   ├── 02-simple-bash.sh              # A shell
│   ├── 03-simple-curl.sh              # A client with TLS libraries
│   ├── 04-simple-wget.sh              # A second client with TLS libraries
│   ├── 05-simple-imagemagick.sh       # A binary with many libraries
│   ├── 06-simple-python3.sh           # Standard library with extension modules
│   ├── 07-simple-git.sh               # Helper binaries that are not on the PATH
│   ├── 08-globs.sh                    # Globs and multi-line values
│   ├── 09-verify-detects-faults.sh    # Faults that --verify must report
│   ├── 10-patch-errors.sh             # Errors when a file cannot be patched
│   ├── 11-exec-path.sh                # A separate exec path
│   ├── 12-build-system-unchanged.sh   # No changes to files outside the bundle
│   ├── 13-library-symlinks.sh         # Libraries and programs that symlinks lead to
│   ├── 14-unusual-filenames.sh        # Paths with spaces, percent signs or punctuation
│   ├── 15-parallel-scan.sh            # Several ldd processes at the same time
│   ├── 16-missing-inputs.sh           # Inputs that do not exist
│   ├── 17-node-modules.sh             # Node, with native modules
│   └── 18-private-libraries.sh        # An application with its own libraries
└── run-tests.sh                       # Main test runner
```

## What the script verifies

`make-bundelf-bundle.sh --verify` checks a bundle, and `--bundle` runs the same checks after it makes one:

- The dynamic linker is in the bundle, and is an ELF file.
- The lists of files that the script patched include each program and library in the bundle, except a static program, a library that needs no other library, or a file for another processor architecture.
- The interpreter of each binary is the bundled dynamic linker.
- Each directory in the RPATH of each file is correct for `BUNDELF_LIBPATH_TYPE`.
- No symlink in the bundle is broken, or leads to a program or library outside the bundle.
- Each library dependency resolves to a file in the bundle.
- Each program loads copies of the libraries that its original loads on the build system. If a library does not, the script gives a warning.

## What the tests check

- The script makes the bundle, and its own verification passes.
- Each binary is in the expected place: in `bin/` if `BUNDELF_MERGE_BINDIRS` is set, and otherwise at its original path.
- Each binary runs, and its output is as expected, in containers of both distributions.
- The bundle does not contain an unnecessary copy of a program or library. A test lists the copies that are necessary, or that the application itself contains, in `PERMITTED_COPIES`.
- The bundle runs from a read-only mount.
- Python loads extension modules from the bundle.
- Globs and multi-line values in the input variables are expanded.
- `--verify` reports a missing or damaged dynamic linker, a missing symbol version, an unsupported relocation on musl, a missing library that a program needs, and a library outside the bundle.
- `--verify` gives only a warning if the dynamic linker cannot load a library, or if a library loads another library than its original does.
- `--verify` prints the number of these warnings, and the directories to add to `BUNDELF_EXTRA_SYSTEM_LIB_PATHS`.
- `--verify` reports a damaged plugin.
- If `LD_LIBRARY_PATH` names the library directory of an application during the build, verification accepts the library.
- `--verify` reports a program or library that is not in the lists of files that the script patched.
- `--verify` reports an RPATH if any of its directories is outside the bundle.
- If the build system has several dynamic linkers, the script uses the one that bash uses.
- A library for another processor architecture is copied unchanged, with a message.
- git starts a helper binary that is not on the PATH, and the symlinks to git do not become copies of it.
- The script stops, and names the file, if patchelf cannot patch it.
- Node loads native modules from the bundle: those of OpenVSCode in a bundle from Debian, and of an npm package in a bundle from Alpine.
- A bundle runs from a `BUNDELF_EXEC_PATH` that differs from `BUNDELF_CODE_PATH`, where `BUNDELF_CODE_PATH` does not exist.
- A bundle whose `BUNDELF_EXEC_PATH` is `/` runs as a root directory.
- A bundle with relative library paths runs from another path than `BUNDELF_EXEC_PATH`, with its own dynamic linker, or with a symlink at `BUNDELF_EXEC_PATH`.
- The script refuses a relative `BUNDELF_CODE_PATH` or `BUNDELF_EXEC_PATH`.
- The script does not change files outside the bundle, and stops if a path would make it do so.
- The script refuses a `BUNDELF_CODE_PATH` that is empty, is `/`, or leads to a directory that contains files.
- A library that is a symlink is copied, and `--verify` reports a library that leads out of the bundle.
- If RPATHs are relative, a symlink to a library in another directory of the bundle is replaced with a copy.
- A symlink to a library in the same directory of the bundle stays a symlink.
- If a symlink leads to a listed program with the same name as the correct program, the script replaces the symlink with a copy of the correct program.
- If a symlink leads to a program or library that is not listed, the script includes it. Other symlinks to the program lead to the same copy. If a symlink leads to anything else outside the bundle, the script gives a warning.
- Hard links to a program in directories of different depths both run, also if the build system has only the `find` of BusyBox.
- An absolute symlink to a file or directory of the same application leads to the copy in the bundle.
- `--verify` reports a symlink to a directory outside the bundle that contains a program or library.
- Programs and libraries whose paths contain spaces or percent signs are patched, in a bundle whose path contains punctuation.
- The script identifies programs by their contents, even if their paths contain "dynamically linked" or end in `.o`.
- Paths that contain `.`, `..` or a symlink to a directory get correct RPATHs.
- A static program in `BUNDELF_BINARIES` is copied unchanged.
- A program uses the library in a directory in `BUNDELF_EXTRA_SYSTEM_LIB_PATHS`, if the bundle also has a library of the system with the same name.
- `--bundle` reports a program that loads another library than its original does, also if `BUNDELF_DYNAMIC_PATHS` contains a relative path.
- The script finds all libraries when the outputs of several ldd processes overlap in time.
- The script stops if a binary does not exist, and warns if another input does not exist.
- The script skips a broken symlink in `BUNDELF_EXTRA_LIBS`, and warns.
- A pattern in `BUNDELF_EXTRA_LIBS` does not include a directory through a symlink.
- `--verify` fails if there is no bundle, if the bundle is empty, or if a failed build left an incomplete list.
- The script gives a warning if a bundle contains nothing to patch.
- The script stops if tar or cp does not copy a file completely, or if find cannot read a directory.

## What the tests do not cover

- A library that is missing from a bundle, if Alpine installs the same library with `bash`. The runner installs `bash` in the image for the verify phase, because the tests are bash scripts. The checks of `make-bundelf-bundle.sh` find a missing library, because they accept only a library in the bundle.
- File access at run time: no library is opened from outside the bundle, e.g. as shown by strace.
- Paths that contain colons, quotes or non-ASCII characters.
- Unexpected warnings in the build log, and temporary files that are left behind.

## Test results

Each run writes its results to its own directory:

```
tests/test-results/
└── <run>/
    ├── logs/          # One log for each build, and for each distribution that a bundle is tested on
    └── report.json    # The number of builds and tests that were attempted, and that passed
```
