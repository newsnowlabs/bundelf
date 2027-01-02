#!/bin/bash

# BundELF - ELF binary and dynamic library patcher/bundler for making portable/relocatable executables
# ----------------------------------------------------------------------------------------------------
#
# Licence: Apache 2.0
# Authors: Struan Bartlett, NewsNow Labs, NewsNow Publishing Ltd
# Copyright: (c) authors 2025-2026
# Version: 1.2.0
# Git: https://github.com/newsnowlabs/bundelf

# make-bundelf-bundle.sh is used to prepare and package ELF binaries and their
# dynamic library dependencies for relocation to (and execution from) a new
# location, making them completely portable and independent of the original
# distribution.
#
# It can be used to package Linux binaries sourced from one distribution,
# so that they run within, but completely independently of, any other
# distribution.
#
# Example BundELF use cases:
# - Bundling Alpine binaries for running within, but completely independently
#   of, any arbitrary distribution (including GLIBC-based distributions)
# - Bundling GLIBC-based applications for running within Alpine (or indeed any
#   other distribution)
#
# BundELF is a core technology component of:
# - https://github.com/newsnowlabs/dockside
#   - to allow running complex Node-based IDE applications and container-setup
#     processes inside containers running an unknown arbitrary Linux
#     distribution
# - https://github.com/newsnowlabs/runcvm
#   - to allow running QEMU, virtiofsd, dnsmasq and other tools inside a
#     container (and indeed a VM) running an unknown arbitrary Linux
#     distribution
#
# Environment variable inputs:
# - BUNDELF_BINARIES - list required binaries to be scanned and copied
# - BUNDELF_DYNAMIC_PATHS - list optional paths to be scanned and copied
# - BUNDELF_EXTRA_LIBS - list extra libraries to be scanned and copied
# - BUNDELF_CODE_PATH - path where binaries and libraries will be copied to
# - BUNDELF_EXEC_PATH - path where binaries and libraries will be executed from
# - BUNDELF_MERGE_BINDIRS - non-empty if all specified binaries should be copied to $BUNDELF_CODE_PATH/bin
# - BUNDELF_LIBPATH_TYPE - whether to use absolute or relative paths (the default) for RPATH
# - BUNDELF_EXTRA_SYSTEM_LIB_PATHS - [optional] list of extra system library paths to be added to the RPATH
#
# See README.md for full details.

# The script compares BUNDELF_CODE_PATH with absolute paths, and sets the interpreter from BUNDELF_EXEC_PATH. The kernel would
# look for a relative interpreter in the current directory of each process.
for name in BUNDELF_CODE_PATH BUNDELF_EXEC_PATH
do
  if [[ -n "${!name}" && "${!name}" != /* ]]; then
    echo "ERROR: $name must be an absolute path, and not '${!name}'" >&2
    exit 1
  fi
done

# Remove any trailing slash, because the script adds a path that starts with a slash. Keep a BUNDELF_EXEC_PATH of '/',
# which is for a bundle that is used as a root directory, because an empty value means the default.
BUNDELF_CODE_PATH="${BUNDELF_CODE_PATH%/}"
[ "$BUNDELF_EXEC_PATH" = "/" ] || BUNDELF_EXEC_PATH="${BUNDELF_EXEC_PATH%/}"

# BUNDELF_EXEC_PATH defaults to BUNDELF_CODE_PATH
BUNDELF_EXEC_PATH="${BUNDELF_EXEC_PATH:-$BUNDELF_CODE_PATH}"

# For programs and libraries that can be at another path in the bundle than on the build system, the resolved path on the
# build system and the path in the bundle
declare -A COPIED_FILES

# For each file from BUNDELF_BINARIES or BUNDELF_DYNAMIC_PATHS, the path that it was copied from. The key is its path in the
# bundle, without BUNDELF_CODE_PATH.
declare -A ORIGINALS

# Whether to use absolute or relative paths for RPATH
BUNDELF_LIBPATH_TYPE="${BUNDELF_LIBPATH_TYPE:-relative}"

# The resolved BUNDELF_CODE_PATH, which is_in_bundle() sets. Ignore any value from the environment.
BUNDELF_CODE_REALPATH=

# Directories for the libraries of the system, and not for those of one application
SYSTEM_LIB_DIR='^/(usr/(local/)?)?lib(64)?(/[^/]*-linux-[^/]*)?$'

# Match the description that 'file' prints after the colon, and not the filename
DYNAMICALLY_LINKED='^[^:]*:.*dynamically linked'

is_elf() {
  local magic
  # With '-d ""', read stops at a NUL character. It would otherwise skip them, and read all of a large file of NULs.
  LC_ALL=C IFS= read -r -d '' -n 4 magic <"$1" 2>/dev/null
  [ "$magic" = $'\x7fELF' ]
}

append() {
  while read line; do echo "${line}${1}"; done
}

# Check that a path is in the bundle after all symlinks are resolved: a symlink in the bundle can lead out of it.
# Set REPLY to the resolved path.
is_in_bundle() {
  # Keep the resolved BUNDELF_CODE_PATH, because the script calls this function for each file
  [ -n "$BUNDELF_CODE_REALPATH" ] || BUNDELF_CODE_REALPATH=$(realpath "$BUNDELF_CODE_PATH")
  REPLY=$(realpath "$1" 2>/dev/null) || REPLY="$1"
  [[ "$REPLY/" = "$BUNDELF_CODE_REALPATH"/* ]]
}

# Tell whether a file is a program or library, and not another ELF file, such as an object file or a core dump
is_program_or_library() {
  is_elf "$1" || return 1
  # The type of the file is ET_EXEC (2) or ET_DYN (3), in either byte order
  case "$(od -An -tx1 -j16 -N2 "$1" | tr -d ' \n')" in
    0[23]00 | 000[23]) return 0 ;;
    *) return 1 ;;
  esac
}

# Set REPLY to the first program or library in a directory or its subdirectories. Fail if there is none.
find_program_or_library() {
  # Omit empty files, such as those in /proc, because some of them block a process that reads them
  while IFS= read -r -d '' REPLY
  do
    [ -f "$REPLY" ] && is_program_or_library "$REPLY" && return 0
  done < <(find "$(realpath "$1")" \( -type f -o -type l \) -size +0 -print0 2>/dev/null)
  return 1
}

# Make a directory in the bundle. Stop if its path leads out of the bundle, because the script would otherwise write to
# the build system.
make_bundle_dir() {
  local dir="$BUNDELF_CODE_PATH$1"

  # Make what comes before a '..' first, because a path can be resolved only if that exists
  case "$1/" in */../*) make_bundle_dir "${1%/..*}" ;; esac

  # A directory that does not exist yet is in the bundle if its nearest existing parent is
  while ! [ -e "$dir" ] && ! [ -L "$dir" ]; do dir=$(dirname "$dir"); done

  if ! is_in_bundle "$dir"; then
    echo "ERROR: Cannot write to '$BUNDELF_CODE_PATH$1': it leads out of the bundle, to '$REPLY'" >&2
    exit 1
  fi

  mkdir -p "$BUNDELF_CODE_PATH$1" || exit 1
}

# Copy a file to a path in the bundle: copy_to_bundle <cp options> <file> <path>
# Remove any file that is at the path already, because cp would write through a symlink or a hard link. Copy first, because
# the file to copy can be a link at the path. Stop on failure.
copy_to_bundle() {
  local dest="$BUNDELF_CODE_PATH$3"
  local dir

  make_bundle_dir "$(dirname "$3")"
  if ! dir=$(mktemp -d "$(dirname "$dest")/.bundelf.XXXXXXXXXX") || ! cp "$1" "$2" "$dir/file" ||
     ! rm -f "$dest" || ! mv "$dir/file" "$dest" || ! rmdir "$dir"; then
    echo "ERROR: Cannot copy '$2' to '$dest'" >&2
    exit 1
  fi
}

# Make BUNDELF_CODE_PATH. Stop if it cannot hold a new bundle.
prepare_code_path() {
  local files

  if [ -z "$BUNDELF_CODE_PATH" ] || ! mkdir -p "$BUNDELF_CODE_PATH" || [ "$(realpath "$BUNDELF_CODE_PATH")" = "/" ]; then
    echo "ERROR: BUNDELF_CODE_PATH must be a directory for the bundle, and cannot be '/'" >&2
    exit 1
  fi

  # Files that are there already, such as an earlier bundle, could become part of the bundle, or be links out of it
  if ! files=$(ls -A "$BUNDELF_CODE_PATH/") || [ -n "$files" ]; then
    echo "ERROR: BUNDELF_CODE_PATH must be an empty directory, or not exist, but '$BUNDELF_CODE_PATH' contains files" >&2
    exit 1
  fi

  # Make this list now. With 'set -C', this fails if another build has just made the list.
  (set -C; : >"$BUNDELF_CODE_PATH/.binelfs") || exit 1
}

_verify_lists() {
  # Find the programs and libraries in the bundle that .libelfs omits, because the other checks would not cover them
  # Returns 0 if all OK, 1 if any problems found
  local status=0 architecture file
  local -A listed
  echo "Verifying the list of programs and libraries..." >&2

  is_in_bundle "$BUNDELF_CODE_PATH$LD_PATH"
  listed["$REPLY"]=1
  architecture=$(elf_architecture "$REPLY")
  while IFS= read -r file; do is_in_bundle "$file"; listed["$REPLY"]=1; done <"$BUNDELF_CODE_PATH/.libelfs"

  while IFS= read -r -d '' file
  do
    [ -z "${listed["$file"]}" ] && is_program_or_library "$file" && [ "$(elf_architecture "$file")" = "$architecture" ] || continue

    # A static program has no interpreter and needs no library. Omit also a library that needs no other library, because its
    # RPATH has no effect.
    if [ -n "$(patchelf --print-interpreter "$file" 2>/dev/null; patchelf --print-needed "$file" 2>/dev/null)" ]; then
      echo "- list: $file ... BAD (not in .libelfs, so it is not verified)" >&2
      status=1
    fi
  done < <(find "$BUNDELF_CODE_REALPATH/" -type f -size +0 -print0)
  return $status
}

_verify_interpreter_paths() {
  # Verify interpreter path is correctly set in all ELF binaries
  # Returns 0 if all OK, 1 if any problems found
  local status=0
  echo "Verifying interpreter paths..." >&2

  while IFS= read -r bin; do
    echo -n "- interp: $bin ... " >&2
    local interpreter
    interpreter=$(patchelf --print-interpreter "$bin" 2>/dev/null)
    if [ "$interpreter" != "$BUNDELF_EXEC_PATH$LD_PATH" ]; then
      echo "BAD (interpreter: $interpreter)" >&2
      status=1
    else
      echo "GOOD" >&2
    fi
  done < "$BUNDELF_CODE_PATH/.binelfs"
  return $status
}

_verify_rpath_settings() {
  # Verify that each directory of each RPATH is in the bundle, and starts as expected for relative/absolute mode
  # Returns 0 if all OK, 1 if any problems found

  local status=0
  local prefix='$ORIGIN' result
  [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] && prefix="$BUNDELF_EXEC_PATH"
  echo "Verifying RPATH settings..." >&2

  while IFS= read -r file; do
    echo -n "- RPATH: $file ... " >&2
    local rpath dir path origin="$BUNDELF_CODE_PATH"
    rpath=$(patchelf --print-rpath "$file" 2>/dev/null)
    [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] || origin=$(dirname "$(realpath "$file")")

    # The RPATH can be empty, should no dynamic libraries be referenced by any bundled binaries
    result="GOOD"
    rpath="$rpath${rpath:+:}"
    while [ -n "$rpath" ]
    do
      dir="${rpath%%:*}"
      rpath="${rpath#*:}"
      if [[ "$dir/" = "$prefix"/* ]]; then
        # The path can still lead out of the bundle, through '..' or a symlink. If the directory does not exist, check the
        # last directory of the path that exists.
        path="$origin${dir#"$prefix"}"
        while ! [ -e "$path" ]; do path=$(dirname "$path"); done
        is_in_bundle "$path" && continue
      fi
      result="BAD (expected only paths in the bundle, that start with $prefix, and not '$dir')"
    done

    echo "$result" >&2
    [ "$result" = "GOOD" ] || status=1
  done < <(cat "$BUNDELF_CODE_PATH/.binelfs" "$BUNDELF_CODE_PATH/.libelfs")
  return $status
}

_verify_symlinks() {
  # Check for broken symlinks within the bundle, and for symlinks to programs and libraries outside it, or to directories
  # outside it that contain them
  # Returns 0 if all OK, 1 if any problems found
  local status=0
  echo "Verifying symlinks..." >&2

  while IFS= read -r link; do
    echo -n "- symlink: $link ... " >&2
    if ! [ -e "$link" ]; then
      echo "BAD (broken link)" >&2
      status=1
    elif [ -f "$link" ] && is_program_or_library "$link" && ! is_in_bundle "$link"; then
      echo "BAD (leads out of the bundle, to '$REPLY')" >&2
      status=1
    elif [ -d "$link" ] && ! is_in_bundle "$link" && find_program_or_library "$link"; then
      echo "BAD (leads out of the bundle, to a directory that contains '$REPLY'. Add the directory to BUNDELF_DYNAMIC_PATHS.)" >&2
      status=1
    else
      echo "GOOD" >&2
    fi
  done < <(find "$BUNDELF_CODE_PATH/" -type l) # The slash is needed if BUNDELF_CODE_PATH is a symlink

  return $status
}

# Set LD_PATH to the dynamic linker to copy, which is architecture-dependent:
# e.g. ld-musl-aarch64.so.1 (linux/arm64), ld-musl-armhf.so.1 (linux/arm/v7), ld-musl-x86_64.so.1 (linux/amd64)
#   or ld-linux-aarch64.so.1 (linux/arm64), ld-linux-armhf.so.3 (linux/arm/v7), ld-linux-x86-64.so.2 (linux/amd64)
# A system can have several, e.g. from Debian's 'musl' package or for another architecture. Use the one that bash uses, if
# bash is not static.
find_dynamic_linker() {
  local interpreter path
  local -a paths=()

  interpreter=$(patchelf --print-interpreter "$BASH" 2>/dev/null)

  for path in /lib/ld-musl-* /lib/*-linux-*/ld-linux-*.so.*
  do
    [ -e "$path" ] || continue
    paths+=("$path")
    if [ "${path##*/}" = "${interpreter##*/}" ]; then
      LD_PATH="$path"
      return 0
    fi
  done

  if [ ${#paths[@]} -ne 1 ]; then
    echo "ERROR: Cannot tell which dynamic linker to use. '$BASH' uses '$interpreter', and /lib contains: ${paths[*]:-none}" >&2
    return 1
  fi
  LD_PATH="${paths[0]}"
}

# Output the class, byte order and processor architecture in the header of an ELF file
elf_architecture() {
  od -An -tx1 -N20 "$1" 2>/dev/null | tr -d ' \n' | cut -c9-12,37-40
}

# Remove files for another processor architecture from the lists of files to patch and verify, because the dynamic linker
# cannot load them. An application can include such files, e.g. the prebuilt files of a Node module.
remove_foreign_files() {
  local architecture file
  architecture=$(elf_architecture "$LD_PATH")

  while IFS= read -r file
  do
    if ! is_elf "$file" || [ "$(elf_architecture "$file")" = "$architecture" ]; then
      echo "$file"
    else
      echo "SKIPPED: '$file' is for another processor architecture, so it is not patched" >&2
    fi
  done < <(sort -u "$TMP/libs-copied-final") >"$TMP/native"
  mv "$TMP/native" "$TMP/libs-copied-final"

  # 'libs-copied-final' includes the files in 'bins-copied'
  # BusyBox's 'grep -f' outputs every line if 'bins-copied' is empty, e.g. for a static program with plugins
  : >"$TMP/native"
  [ ! -s "$TMP/bins-copied" ] || grep -xFf "$TMP/bins-copied" "$TMP/libs-copied-final" >"$TMP/native"
  mv "$TMP/native" "$TMP/bins-copied"
}

# Set REPLY to the file in BUNDELF_CODE_PATH that a path in BUNDELF_EXEC_PATH stands for. Any other path is unchanged.
to_code_path() {
  REPLY="$1"
  case "$1" in
    "$BUNDELF_EXEC_PATH"/*)
      if [ -e "$BUNDELF_CODE_PATH${1#"$BUNDELF_EXEC_PATH"}" ]; then
        REPLY="$BUNDELF_CODE_PATH${1#"$BUNDELF_EXEC_PATH"}"
      fi
      ;;
  esac
}

# As is_in_bundle, for a path that the loader reports. Many files have the same dependencies, so keep each result.
is_dependency_in_bundle() {
  if [ -z "${dependencies[$1]}" ]; then
    to_code_path "$1"
    if [[ "$REPLY" = /* ]] && is_in_bundle "$REPLY"; then
      dependencies[$1]="in-bundle"
    else
      dependencies[$1]="$REPLY"
    fi
  fi
  REPLY="${dependencies[$1]}"
  [ "$REPLY" = "in-bundle" ]
}

# Set REPLY to an absolute path without the '.', '..' and repeated slashes that an input variable can contain
clean_path() {
  local component
  local -a components

  REPLY=
  IFS=/ read -r -d '' -a components < <(printf '%s/\0' "$1")
  for component in "${components[@]}"; do
    case "$component" in
      "" | .) ;;
      ..) REPLY="${REPLY%/*}" ;;
      *) REPLY="$REPLY/$component" ;;
    esac
  done
}

# Set REPLY to the path on the build system that a file in the bundle was copied from, or to nothing if it is not known
find_original() {
  clean_path "${1#"$BUNDELF_CODE_PATH"}"
  if [ -n "${ORIGINALS["$REPLY"]}" ]; then
    REPLY="${ORIGINALS["$REPLY"]}"
  elif [ -n "$BUNDELF_MERGE_BINDIRS" ] && [ "$(dirname "$REPLY")" = /bin ]; then
    REPLY= # With --verify, the original of a program in a merged directory is not known
  fi
  [ -f "$REPLY" ] || REPLY=
}

# Run the dynamic linker of the build system on a file, and set these variables of the caller:
# - originals: for each library that the linker finds, its path
# - original_status: the exit status of the linker
load_original() {
  local line
  local -a options=()

  # If the linker does not find all the libraries, glibc's '--list' outputs none, but LD_TRACE_LOADED_OBJECTS outputs the
  # others. musl's linker ignores that variable, and would run a program if it did not have the option.
  [[ "$LD_PATH" = */ld-musl-* ]] && options=(--list)

  # Resolve the path first, because $ORIGIN in an RPATH is the directory of the path that the dynamic linker is given
  {
    LD_TRACE_LOADED_OBJECTS=1 "$LD_PATH" "${options[@]}" "$(realpath "$1")" >"$TMP/original-output"
    original_status=$?
  } 2>/dev/null

  while IFS= read -r line; do
    originals["${line%% => *}"]="${line#* => }"
  done < <(sed -nr 's/^\s*(.* => \/.*) \(0x[0-9a-f]+\)$/\1/p' "$TMP/original-output")
}

# Tell whether a file in the bundle is a program. Some libraries also have an interpreter, e.g. those of glibc.
is_program() {
  ! [[ "$1" =~ \.so(\.[^/]*)?$ ]] &&
    { grep -qxF -- "$1" "$BUNDELF_CODE_PATH/.binelfs" || patchelf --print-interpreter "$1" >/dev/null 2>&1; }
}

# Add the directory of a library on the build system to 'library_dirs' of the caller, if it is a directory of an application
# that BUNDELF_EXTRA_SYSTEM_LIB_PATHS does not contain
add_library_dir() {
  local dir extra

  dir=$(realpath "$(dirname "$1")")
  [[ "$dir" =~ $SYSTEM_LIB_DIR ]] && return
  for extra in $BUNDELF_EXTRA_SYSTEM_LIB_PATHS; do
    [ "$(realpath "$extra" 2>/dev/null)" = "$dir" ] && return
  done
  library_dirs["$dir"]=1
}

# Set REPLY to the path of a library in the bundle, if it is not a copy of a library on the build system, and otherwise to
# nothing. Compare the files of the build system, because patchelf changes those in the bundle.
# This uses and sets 'comparisons' of the caller, because many files need the same libraries.
find_difference() {
  local path key="$1|$2"

  if [ -z "${comparisons["$key"]}" ]; then
    comparisons["$key"]="same"
    to_code_path "$1"
    if is_in_bundle "$REPLY"; then
      path="$REPLY"
      find_original "$BUNDELF_CODE_PATH${path#"$BUNDELF_CODE_REALPATH"}"
      if [ -n "$REPLY" ] && ! cmp -s "$REPLY" "$2"; then comparisons["$key"]="$path"; fi
    fi
  fi
  REPLY="${comparisons["$key"]}"
  [ "$REPLY" != "same" ] || REPLY=
}

_verify_library_resolution() {
  # Check that all dynamic library dependencies are correctly being resolved to versions stored within BUNDELF_CODE_PATH.
  # Compare each file with its original. A program must find the same libraries as its original. A library gives a warning only,
  # because the dynamic linker does not know the program that loads it: the program can find other libraries through its own
  # RPATH, or not use the library, e.g. an optional plugin whose dependencies the build system does not have.
  # Count the warnings in 'library_warnings' of the caller.
  # Returns 0 if all OK, 1 if any problems found
  local status=0
  local lib list_status name path line unresolved_symbols original original_status different
  local dir library_path
  local -a problems unloadable differences rpath_dirs loader_options
  local -A dependencies originals comparisons
  echo "Verifying library resolution..." >&2

  # bash runs a file that is not a program, e.g. an empty file, as a script, which can exit with status 0
  if ! is_elf "$BUNDELF_CODE_PATH$LD_PATH"; then
    echo "BAD: The dynamic linker '$BUNDELF_CODE_PATH$LD_PATH' is missing or damaged" >&2
    return 1
  fi

  while IFS= read -r lib; do
    echo -n "- lib: $lib ... " >&2
    problems=()
    unloadable=()
    unresolved_symbols=
    loader_options=()

    # An absolute RPATH names directories in BUNDELF_EXEC_PATH, which might not exist where the bundle is made.
    # Give the loader the same directories in BUNDELF_CODE_PATH.
    if [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] && [ "$BUNDELF_EXEC_PATH" != "$BUNDELF_CODE_PATH" ]; then
      library_path=
      IFS=: read -ra rpath_dirs <<< "$(patchelf --print-rpath "$lib" 2>/dev/null)"
      for dir in "${rpath_dirs[@]}"; do
        to_code_path "$dir"
        library_path="$library_path${library_path:+:}$REPLY"
      done
      loader_options=(--library-path "$library_path")
    fi

    # Keep the two streams apart: stdout lists the dependencies, and stderr holds the errors
    # The outer redirection discards the message that bash prints if the loader crashes.
    {
      # An application's launcher on the build system can need LD_LIBRARY_PATH, but the bundle must not
      LD_LIBRARY_PATH='' "$BUNDELF_CODE_PATH$LD_PATH" "${loader_options[@]}" --list "$lib" >"$TMP/loader-output" 2>"$TMP/loader-errors"
      list_status=$?
    } 2>/dev/null

    is_in_bundle "$lib" || problems+=("- $REPLY is outside the bundle")

    originals=()
    original_status=0
    differences=()
    find_original "$lib"
    original="$REPLY"
    [ -z "$original" ] || load_original "$original"

    # Dependencies that resolve to a path outside the bundle, from lines such as 'libz.so.1 => /lib/libz.so.1 (0x7f...)'.
    # glibc's loader prints only the path, with no arrow, if a file names its dependency by a path.
    while IFS= read -r line; do
      line=${line#"${line%%[![:space:]]*}"}
      case "$line" in
        *" => "*) name=${line%% => *}; path=${line#* => } ;;
        */*) name=; path=$line ;;
        *) continue ;;
      esac
      path=${path% (0x*}
      is_dependency_in_bundle "$path" || problems+=("- $REPLY${name:+ $name}")

      # The file must load a copy of the library that its original loads, and not another one with the same name
      if [ -n "$name" ] && [ -n "${originals["$name"]}" ]; then
        find_difference "$path" "${originals["$name"]}"
        different="$REPLY"
        if [ -n "$different" ]; then
          differences+=("- $name is '$different', but the original file loads '${originals["$name"]}'")
          add_library_dir "${originals["$name"]}"
        fi
      fi
    done <"$TMP/loader-output"

    # Libraries and symbol versions that the loader cannot find. musl's loader names every missing library, and glibc's
    # only the first. glibc's loader exits with status 0 if a symbol version is missing.
    # musl's loader reports both missing symbols and other failures as errors in relocation.
    while IFS= read -r line; do
      case "$line" in
        "Error relocating"*": symbol not found" | *"undefined symbol"*) unresolved_symbols=1 ;;
        "Error loading shared library"* | "Error relocating"* | *": version \`"*"' not found"* | \
          *"error while loading shared libraries: "*": cannot open shared object file"*) unloadable+=("- $line") ;;
      esac
    done <"$TMP/loader-errors"

    # Any other loader failure. Unresolved symbols are permitted, because plugins (e.g. '.node' files and
    # QEMU modules) use symbols that the program that loads them provides.
    if [ "$list_status" -ne 0 ] && [ ${#problems[@]} -eq 0 ] && [ ${#unloadable[@]} -eq 0 ] && [ -z "$unresolved_symbols" ]; then
      line="- loader exit status $list_status: $(cat "$TMP/loader-output" "$TMP/loader-errors")"
      # The loader can also refuse the original, e.g. a file that contains only debugging information
      if [ "$original_status" -ne 0 ]; then unloadable+=("$line"); else problems+=("$line"); fi
    fi

    if [ ${#unloadable[@]} -gt 0 ]; then
      for path in "${originals[@]}"; do add_library_dir "$path"; done
    fi
    if [ $((${#unloadable[@]} + ${#differences[@]})) -gt 0 ] && is_program "$lib"; then
      problems+=("${unloadable[@]}" "${differences[@]}")
    fi

    if [ ${#problems[@]} -gt 0 ]; then
      status=1
      echo "BAD" >&2
      printf '%s\n' "${problems[@]}"
    elif [ ${#unloadable[@]} -gt 0 ]; then
      library_warnings=$((library_warnings + 1))
      echo "WARNING: this library cannot be loaded" >&2
      printf '%s\n' "${unloadable[@]}" >&2
    elif [ ${#differences[@]} -gt 0 ]; then
      library_warnings=$((library_warnings + 1))
      echo "WARNING: this library can load another library than its original does" >&2
      printf '%s\n' "${differences[@]}" >&2
    else
      echo "GOOD" >&2
    fi
  done < <(sort -u "$BUNDELF_CODE_PATH/.binelfs" "$BUNDELF_CODE_PATH/.libelfs")
  return $status
}

verify() {
  local final_status=0 library_warnings=0
  local -A library_dirs

  # Deduce BUNDELF_CODE_PATH from this script's execution path, when needed.
  [ -z "$BUNDELF_CODE_PATH" ] && BUNDELF_CODE_PATH=$(realpath "$(dirname "$0")/..")
  BUNDELF_EXEC_PATH="${BUNDELF_EXEC_PATH:-$BUNDELF_CODE_PATH}"

  if [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] && [ -e "$BUNDELF_EXEC_PATH" ] &&
     [ "$(realpath "$BUNDELF_EXEC_PATH")" != "$(realpath "$BUNDELF_CODE_PATH")" ]; then
    echo "WARNING: '$BUNDELF_EXEC_PATH' exists, so verification can use libraries in it instead of those in '$BUNDELF_CODE_PATH'" >&2
  fi

  # A failed build can leave .binelfs, but not .libelfs
  if ! [ -f "$BUNDELF_CODE_PATH/.binelfs" ] || ! [ -f "$BUNDELF_CODE_PATH/.libelfs" ]; then
    echo "ERROR: No complete bundle found at '$BUNDELF_CODE_PATH'" >&2
    exit 1
  fi
  if ! [ -s "$BUNDELF_CODE_PATH/.binelfs" ] && ! [ -s "$BUNDELF_CODE_PATH/.libelfs" ]; then
    # A bundle can hold only files that need no patch, e.g. static programs. The dynamic linker is in every bundle.
    if [ -z "$(find "$BUNDELF_CODE_PATH/" ! -type d ! -path "*$LD_PATH" ! -path '*/lib/ld' ! -name .binelfs ! -name .libelfs | head -n 1)" ]; then
      echo "ERROR: The bundle at '$BUNDELF_CODE_PATH' is empty" >&2
      exit 1
    fi
    echo "WARNING: The bundle at '$BUNDELF_CODE_PATH' contains no binaries or libraries that BundELF has patched" >&2
  fi

  # Fast verifications
  _verify_lists || final_status=1
  _verify_interpreter_paths || final_status=1
  _verify_symlinks || final_status=1
  _verify_rpath_settings || final_status=1
  _verify_library_resolution || final_status=1

  if [ $final_status -eq 0 ]; then
    echo "All verifications passed successfully." >&2
  fi
  if [ $library_warnings -gt 0 ]; then
    echo "WARNING: $library_warnings of the libraries might not work. See 'Verification' in README.md." >&2
  fi
  if [ ${#library_dirs[@]} -gt 0 ]; then
    echo "The bundle does not find all the libraries of the application. Add these directories to" \
      "BUNDELF_EXTRA_SYSTEM_LIB_PATHS: ${!library_dirs[*]}" >&2
  fi
  exit $final_status
}

copy_binaries() {
  # Copy any binaries we require to the install location, outputting the new paths of those to patch.

  local missing=
  for bin in "$@"
  do
    local file
    file="$(which "$bin")"
    if [[ -z "$file" && "$bin" = */* && -e "$bin" ]]; then
      echo "WARNING: Path '$bin' in BUNDELF_BINARIES is not an executable file, and is skipped" >&2
      continue
    fi

    if [ -z "$file" ]; then
      echo "ERROR: Binary '$bin' in BUNDELF_BINARIES not found" >&2
      missing=1
      continue
    fi

    local basename
    basename="$(basename "$file")"

    local path
    if [ -z "$BUNDELF_MERGE_BINDIRS" ]; then
      path="$file"
      copy_to_bundle -aL "$file" "$path"
    else
      path="/bin/$basename"
      copy_to_bundle -pL "$file" "$path"
    fi
    # A static program needs no patch. Any other file that is not dynamically linked makes patchelf fail, which names it.
    if ! is_elf "$file" || [[ "$(file -bL "$file")" = *"dynamically linked"* ]]; then
      echo "$BUNDELF_CODE_PATH$path"
    fi
    COPIED_FILES["$(realpath "$file")"]="$path"
    ORIGINALS["$path"]="$file"
  done

  [ -z "$missing" ]
}

scan_extra_libs() {
  local p file

  for p in "$@"
  do
    if ! [ -e "$p" ]; then
      echo "WARNING: Path '$p' in BUNDELF_EXTRA_LIBS does not exist, and is skipped" >&2
      continue
    fi

    # Enter a directory that '$p' is a symlink to (find -H) only if the value names '$p': a pattern can match it by accident
    # With a trailing slash, -L would test what the symlink leads to
    if [ -L "${p%"${p##*[!/]}"}" ] && [ -d "$p" ] && [[ " $BUNDELF_EXTRA_LIBS " != *[[:space:]]"$p"[[:space:]]* ]]; then
      echo "WARNING: Path '$p' in BUNDELF_EXTRA_LIBS is a symlink to a directory, and is skipped" >&2
      continue
    fi

    # Use a file, and not '< <(find ...)': bash can discard the exit status of that find before 'wait' can read it
    if ! find -H "$p" ! -type d -print0 >"$TMP/found"; then
      echo "ERROR: Cannot read all of '$p' in BUNDELF_EXTRA_LIBS" >&2
      exit 1
    fi

    while IFS= read -r -d '' file
    do
      if [ -f "$file" ]; then
        echo "$file"
      else
        echo "WARNING: Path '$file' in BUNDELF_EXTRA_LIBS does not lead to a file, and is skipped" >&2
      fi
    done <"$TMP/found"
  done
}

# Using ldd, generate list of resolved library filepaths for each ELF binary and library, e.g.
# /usr/lib/libaio.so.1
# /lib/libblkid.so.1
# The input is a list with no duplicates.
find_lib_deps() {
  # Use ldd to find library dependencies. The sed regex requires the resolved path to start with '/'
  # to exclude ldd's "not found" output (e.g. "libfoo.so => not found") which would otherwise
  # cause the word "not" to be captured as a path.
  #
  # The ldd processes run in parallel, and each writes a line in several parts, so each needs its own output file.
  local dir
  dir=$(mktemp -d -p "$TMP") || return 1

  tr '\n' '\0' <"$1" | xargs -0 -r -P "$(nproc)" -I '{}' \
    sh -c 'ldd "$1" >"$(mktemp -p "$2")" 2>/dev/null' sh '{}' "$dir"

  find "$dir" -type f -exec cat {} + | sed -nr 's/^\s*(.*)=>\s*(\/.*)\s\(0x[0-9a-f]+\)$/\2/p'
  rm -rf "$dir"
}

copy_libs() {
  local file target

  # For each resolved library filepath, copy $file to the install location.
  #
  # N.B. These steps are all needed to ensure the Alpine dynamic linker can resolve library filepaths as required.
  #      For more, see https://www.musl-libc.org/doc/1.0.0/manual.html
  #
  sort -u "$@" | while IFS= read -r file
  do
    # A path that is in BUNDELF_CODE_PATH already (e.g. a .node file from BUNDELF_DYNAMIC_PATHS) needs no copy, but
    # output it, so that callers have a complete set of destination paths for RPATH patching.
    if [[ "$file" = "$BUNDELF_CODE_PATH"/* ]]; then
      echo "$file"
      continue
    fi

    # Copy $file; and while it is a symlink within its own directory, also copy its target, as the target might not
    # otherwise be copied. Copy any other symlink as the file that it leads to: the symlink could lead out of the bundle
    # (e.g. to /etc/alternatives on Debian), or to a directory that needs a different relative RPATH.
    # This could result in duplicate copy operations if multiple symlinks point to the same target,
    # but has the advantage of simplicity.
    # N.B. copy_to_bundle uses mkdir -p + cp rather than cp --parents, to avoid failures on usrmerge systems
    # where /lib is a symlink to usr/lib: cp -a --parents would copy /lib as a symlink, and
    # subsequent directory creation through it would fail.
    target="$file"
    # -e fails for a symlink that is broken or part of a cycle, so each chain that this loop follows has an end
    while [ -L "$target" ] && [ -e "$target" ] && [[ "$(readlink "$target")" != */* ]]
    do
      copy_to_bundle -a "$target" "$target"
      target="$(dirname "$target")/$(readlink "$target")"
    done

    if [ -e "$target" ]; then
      copy_to_bundle -pL "$target" "$target"
    else
      echo "ERROR: Cannot copy '$file': '$target' is a broken symlink" >&2
      exit 1
    fi

    if [ "$file" != "$LD_PATH" ]; then
      echo "$BUNDELF_CODE_PATH$file"
    fi
  done
}

# Run patchelf, whose last argument must be the file to patch, and log the command and its output.
run_patchelf() {
  local output status

  # patchelf follows symlinks, so it could otherwise change a file of the build system
  if ! is_in_bundle "${*: -1}"; then
    echo "ERROR: Cannot patch '${*: -1}': it leads out of the bundle, to '$REPLY'" >&2
    return 1
  fi

  echo "patchelf ${*@Q}" >>"$TMP/patchelf.log"
  output=$(patchelf "$@" 2>&1)
  status=$?
  [ -n "$output" ] && echo "$output" >>"$TMP/patchelf.log"

  if [ "$status" -ne 0 ]; then
    echo "ERROR: Cannot patch '${*: -1}': patchelf exit status $status: $output"
    echo "- command: patchelf ${*@Q}"
    echo "- file type: $(file -b "${*: -1}")"
  fi >&2

  return $status
}

patch_binary() {
  run_patchelf --set-interpreter "$BUNDELF_EXEC_PATH$LD_PATH" "$1"
}

# For relative RPATHs, replace a link whose source and target are in different directories with a copy, because each needs its
# own RPATH.
replace_link() {
  local file="$1"
  local file_dir linked_file

  # ldd can report a library through a symlink to a directory outside the bundle
  if ! is_in_bundle "$(dirname "$file")"; then
    echo "ERROR: Cannot patch '$file': it leads out of the bundle, to '$REPLY'" >&2
    return 1
  fi
  file_dir="$REPLY"

  [ "$BUNDELF_LIBPATH_TYPE" = "relative" ] || return 0

  if [ -L "$file" ]; then
    if [ "$file_dir" != "$(dirname "$(realpath "$file")")" ]; then
      copy_to_bundle -pL "$file" "${file#"$BUNDELF_CODE_PATH"}"
    fi
  elif [ "$(stat -c %h "$file")" -gt 1 ]; then
    # Find a hard link to this file in another directory. BusyBox's find has no '-samefile'.
    while IFS= read -r -d '' linked_file; do
      if [ "$(dirname "$linked_file")" != "$file_dir" ]; then
        copy_to_bundle -p "$file" "${file#"$BUNDELF_CODE_PATH"}"
        break
      fi
    done < <(find "$BUNDELF_CODE_REALPATH/" -inum "$(stat -c %i "$file")" -print0)
  fi
}

patch_interpreters() {
  # For all ELF files that have an interpreter, set the interpreter to our own. A few libraries have one, e.g. /usr/lib/libcap.so.2.
  #
  # Set it only once for each file, although several paths can lead to one file: patchelf 0.18.0 corrupts some executables,
  # such as Alpine's node, if the interpreter is set twice after the RPATH.
  local interpreter

  while IFS= read -r file
  do
    interpreter=$(patchelf --print-interpreter "$file" 2>/dev/null) || continue
    [ "$interpreter" = "$BUNDELF_EXEC_PATH$LD_PATH" ] || patch_binary "$file" || exit 1
  done < <(sort -u "$@")
}

generate_extra_system_lib_paths() {
  for p in "$@"
  do
    echo "$p"
  done
}

generate_system_lib_paths() {
  # Generate a list of system library paths
  # - This will be used to set the RPATH for all binaries and libraries to an absolute or relative path.
  # This list is generated by:
  # - Extracting the path to each library, relative to $BUNDELF_CODE_PATH; add leading '/' if missing.
  local lib

  cat "$@" | \
    grep -E '\.so(\.[0-9]+)*$' | \
    while IFS= read -r lib; do echo "${lib#"$BUNDELF_CODE_PATH"}"; done | \
    sed -r "s|/[^/]+$||; s|^[^/]|/|;" | \
    grep -E '^(/usr|/lib)(/|$)' | \
    sort -u
}

generate_unique_rpath() {
  local prefix="$1"; shift

  local abs_syspaths s
  local -A seen
  while IFS= read -r s
  do
    # Keep the order of the paths, because it decides which of two libraries with the same name a program loads
    [ -z "${seen["$prefix$s"]}" ] || continue
    seen["$prefix$s"]=1

    # Append each system path, prefixed with $prefix, and suffixed with a colon
    abs_syspaths="$abs_syspaths$(echo "$prefix${s}:")"
  done < <(cat "$@")

  # Remove trailing colon
  echo "$abs_syspaths" | sed 's/:$//'
}

patch_binaries_and_libs_rpath() {
  # For all ELF binaries and libs, set the RPATH to our own, and force RPATH use.
  local p dir
  local rpath
  local rpath_template

  if [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ]; then
    rpath_template=$(generate_unique_rpath "$BUNDELF_EXEC_PATH" "$TMP/system-lib-paths")
  else
    rpath_template=$(generate_unique_rpath "\$ORIGIN" "$TMP/system-lib-paths")
  fi

  echo "BUNDELF_CODE_PATH: $BUNDELF_CODE_PATH" >>$TMP/patchelf.log
  echo "RPATH template: ${rpath_template@Q}" >>$TMP/patchelf.log

  while IFS= read -r lib
  do
    # If $lib is linked in different parts of the file hierarchy, then setting a relative RPATH on one file would break the correct RPATH set on another.
    # To prevent this, we un-hardlink any hardlinked files before we patch them.
    replace_link "$lib" || exit 1

    if [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ]; then
      rpath="$rpath_template"
    else
      # Each directory of the path needs one '..'. Resolve the path first, because it can contain '.', '..' or a symlink.
      is_in_bundle "$(dirname "$lib")"
      dir="${REPLY#"$BUNDELF_CODE_REALPATH"}"

      p=$(echo "$dir" | sed -r 's|^/+||; s|[^/]+|..|g')
      # rpath="\$ORIGIN/$p/lib:\$ORIGIN/$p/usr/lib:\$ORIGIN/$p/usr/lib/xtables"
      rpath="$(echo "$rpath_template" | sed "s|\$ORIGIN|\$ORIGIN${p:+/$p}|g")"
    fi

    run_patchelf --force-rpath --set-rpath "$rpath" "$lib" || exit 1
  done < <(sort -u "$@")
}

# Replace a symlink in the bundle with a relative one: set_symlink <symlink> <its resolved directory> <path in the bundle>
set_symlink() {
  local up
  up=$(echo "${2#"$BUNDELF_CODE_REALPATH"}" | sed -r 's|^/+||; s|[^/]+|..|g')
  if ! rm "$1" || ! ln -s "${up:-.}$3" "$1"; then
    echo "ERROR: Cannot make the symlink '$1'" >&2
    exit 1
  fi
}

# Make each symlink that tar has copied work on any system:
# - If it leads to a program that is in the bundle, make it lead there: many symlinks can lead to one program, e.g. to
#   busybox. The bundle can have the program at another path than the build system, e.g. for BUNDELF_MERGE_BINDIRS.
# - If it leads to a library that is in the bundle, make it lead there, if the library is in the same directory or RPATHs are
#   absolute. With relative RPATHs, a library in another directory needs a copy: the dynamic linker applies the RPATH to the
#   directory of the symlink, so the library could otherwise load others from the host.
# - If it leads to any other program or library, replace it with a copy of the file, so that the file is in the bundle.
#   Output its type, as 'file' does, if it is dynamically linked.
# - If it leads to any other file or to a directory in one of the paths, make it lead to the copy in the bundle: an absolute
#   symlink would otherwise lead to the host.
# - If it leads to anything else outside the bundle, give a warning, because it can be intended, e.g. for a file in /etc.
#   verify() fails if this is a directory that contains a program or library.
# A symlink that is still broken after this makes verify() fail.
replace_symlinks() {
  local q link dest target path root in_bundle any_dir type dir

  for q in "$@"
  do
    while IFS= read -r -d '' link
    do
      dest="$BUNDELF_CODE_PATH/$link"
      [ -L "$dest" ] && [ -e "$link" ] || continue

      # With BUNDELF_MERGE_BINDIRS, bin/ can have a different program of the same name
      in_bundle=
      [ -e "$dest" ] && is_in_bundle "$dest" && { ! is_program_or_library "$link" || cmp -s "$link" "$dest"; } && in_bundle=1

      # Most symlinks need no change
      if [ -n "$in_bundle" ] && { [ "$BUNDELF_LIBPATH_TYPE" = "absolute" ] || [[ "$(readlink "$link")" != */* ]]; }; then
        continue
      fi

      # Leave a path that itself leads out of the bundle
      is_in_bundle "$(dirname "$dest")" || continue
      dir="$REPLY"

      target=$(realpath "$link")
      if ! [ -f "$link" ] || ! is_program_or_library "$link"; then
        [ -z "$in_bundle" ] && [ -e "$dest" ] || continue
        for path in "$@"
        do
          root=$(realpath "$path")
          [[ "$target/" = "$root"/* ]] || continue
          path="/${path#/}${target#"$root"}"
          if [ -e "$BUNDELF_CODE_PATH$path" ] && is_in_bundle "$BUNDELF_CODE_PATH$path"; then
            set_symlink "$dest" "$dir" "$path"
            continue 2
          fi
        done
        echo "WARNING: Symlink '$link' leads out of the bundle, to '$target'" >&2
        continue
      fi

      # Whether the symlink can lead to any directory: always for a program, and for a library if RPATHs are absolute
      type=$(file -bL "$link")
      any_dir=1
      if [[ "$type" = *"dynamically linked"* && "$type" != *", interpreter "* ]] && [ "$BUNDELF_LIBPATH_TYPE" = "relative" ]; then
        any_dir=
      fi

      if [ -n "$in_bundle" ]; then
        [ -z "$any_dir" ] && [ "$(dirname "$target")" != "$(realpath "$(dirname "$link")")" ] || continue
      else
        for path in "$target" "${COPIED_FILES["$target"]}"
        do
          if [ -n "$path" ] && is_in_bundle "$BUNDELF_CODE_PATH$path" && cmp -s "$target" "$REPLY" &&
             { [ -n "$any_dir" ] || [ "$(dirname "$REPLY")" = "$dir" ]; }; then
            set_symlink "$dest" "$dir" "$path"
            continue 2
          fi
        done
      fi

      [ -n "$in_bundle" ] || echo "Including '$target' in the bundle, because the symlink '$link' leads to it" >&2
      copy_to_bundle -pL "$link" "/$link"
      COPIED_FILES["$target"]="/${link#/}" # Other symlinks can lead to this copy
      file -L "$link" | grep "$DYNAMICALLY_LINKED"
    done < <(find "$q" -type l -print0 2>/dev/null)
  done
}

# Tell whether each file and symlink of a directory is in the bundle. Set REPLY to the first that is not, or to the
# directory if it cannot be read completely.
is_tree_copied() {
  local path copy
  local -a paths

  # As in scan_extra_libs(), use a file, so that the exit status of find is certain
  find "$1" \( -type f -o -type l \) -print0 >"$TMP/found" || { REPLY="$1"; return 1; }
  mapfile -d '' paths <"$TMP/found"

  for path in "${paths[@]}"
  do
    REPLY="$path"
    copy="$BUNDELF_CODE_PATH/$path"
    if ! [ -L "$path" ]; then
      cmp -s "$path" "$copy" || return 1
    elif [ -d "$path" ] && [ -d "$copy" ] && ! [ -L "$copy" ]; then
      # A directory can be in place of a symlink to it, if another input leads through the symlink. It can contain only
      # some of the files, e.g. only a program in BUNDELF_BINARIES.
      is_tree_copied "$path/" || return 1
    else
      [ "$(readlink "$path")" = "$(readlink "$copy")" ] || return 1
    fi
  done
}

copy_and_scan_for_dynamics() {
  # Find all ELF files that are dynamically linked.
  # - This should include all Theia .node files and spawn-helper, but not statically-linked binaries like 'rg'
  # - The only way to tell if a file is an ELF binary (or library) is to check the first 4 bytes for the magic byte sequence.

  local dir file

  for q in "$@"
  do
    # Skip anything that is not a directory
    if ! [ -d "$q" ]; then
      echo "WARNING: Path '$q' in BUNDELF_DYNAMIC_PATHS is not a directory, and is skipped" >&2
      continue
    fi

    make_bundle_dir "$(dirname "/$q")"

    # tar replaces a file, but it can write through a symlink to a directory
    while IFS= read -r -d '' dir
    do
      dir=${dir%"${dir##*[!/]}"} # With a trailing slash, -L would test what the symlink leads to
      [ -L "$BUNDELF_CODE_PATH/$dir" ] && make_bundle_dir "/$dir"
    done < <(find "$q" -type d -print0)

    # tar also fails if two of the paths overlap through a symlink, although all the files are then in the bundle
    if ! (set -o pipefail; tar c "$q" | tar x -C "$BUNDELF_CODE_PATH/") 2>"$TMP/tar-errors" && ! is_tree_copied "$q"; then
      cat "$TMP/tar-errors" >&2
      echo "ERROR: Cannot copy '$REPLY' to the bundle" >&2
      exit 1
    fi

    # The filenames are separated by NUL characters, because a filename can contain a space
    while IFS= read -r -d '' file
    do
      is_elf "$file" && printf '%s\0' "$file"
    done < <(find "$q" -type f -print0) | xargs -0 -r file | grep "$DYNAMICALLY_LINKED"
  done

  # All the files must be in the bundle first, so that a symlink can lead to any of them
  replace_symlinks "$@"
}

# Add each file that 'file' has described to 'bins-copied' if it has an interpreter, and otherwise to 'libs-copied'.
# Match the description after the colon, not a filename such as Python's '_interpreters.*.so'.
classify_dynamics() {
  local line path

  while IFS= read -r line
  do
    path="${line%%:*}"
    clean_path "/$path"
    ORIGINALS["$REPLY"]="$path"
    path="$BUNDELF_CODE_PATH/${path#/}"
    if [[ "$line" = *:*", interpreter "* ]]; then
      echo "$path" >>"$TMP/bins-copied"
    else
      echo "$path"
    fi
  done <"$TMP/scanned-dynamics" >"$TMP/libs-copied"
}

write_digest() {
  # Prepare full and unique list of ELF binaries and libs for reference purposes and for checking
  write_list "$TMP/bins-copied" "$BUNDELF_CODE_PATH/.binelfs" &&
    write_list "$TMP/libs-copied-final" "$BUNDELF_CODE_PATH/.libelfs"
}

# Sort a list into a file in the bundle: write_list <list> <file>
# Remove what is at the path already, because an application can have a symlink there. Give the file its name last, so that
# a list with that name is always complete.
write_list() {
  rm -f "$2.new" "$2" && sort -u "$1" >"$2.new" && mv "$2.new" "$2"
}

init() {
  for dep in file xargs patchelf ldd realpath
  do
    if ! [ -x "$(which $dep)" ]; then
      depsmissing=1
      echo "ERROR: Command '$dep' not found in PATH '$PATH'" >&2
    fi
  done

  [ -n "$depsmissing" ] && return 1

  # Initialise. The name of the directory must be hard to guess, because another user could put symlinks at a known path.
  TMP=$(mktemp -d /tmp/bundelf.XXXXXXXXXX) || return 1

  find_dynamic_linker
}

all() {
  # Split whitespace-separated env vars into arrays, and expand globs (e.g. /usr/lib/qemu/*.so).
  # shellcheck disable=SC2206 # Word splitting and glob expansion are intended
  {
    _bins=($BUNDELF_BINARIES)
    _dynpaths=($BUNDELF_DYNAMIC_PATHS)
    _extra_libs=($BUNDELF_EXTRA_LIBS)
    _extra_syslibpaths=($BUNDELF_EXTRA_SYSTEM_LIB_PATHS)
  }

  if [ -n "$BUNDELF_NODE_PATH" ]; then
    echo "WARNING: BUNDELF_NODE_PATH is ignored, because '.node' files do not need it" >&2
  fi

  prepare_code_path

  # Copy elf binaries to BUNDELF_CODE_PATH and generate 'bins-copied' list of ELF binaries
  copy_binaries "${_bins[@]}" >>"$TMP/bins-copied" || exit 1

  # Scan for additional dynamic binaries and libs
  copy_and_scan_for_dynamics "${_dynpaths[@]}" >>"$TMP/scanned-dynamics"

  # Add the dynamics to 'bins-copied' and 'libs-copied'
  classify_dynamics

  # Scan for extra libraries not formally declared as dependencies
  scan_extra_libs "${_extra_libs[@]}" >>"$TMP/libs-extra"

  # Generate unique list of dynamic binaries and libs
  sort -u "$TMP/bins-copied" "$TMP/libs-copied" "$TMP/libs-extra" >>"$TMP/libs"

  # Iteratively find all library dependencies of libraries in 'libs', until no new libraries are found
  while true
  do
    # Add the library dependencies of libraries in 'libs'
    find_lib_deps "$TMP/libs" | sort -u "$TMP/libs" - >"$TMP/libs-new"

    if diff -q "$TMP/libs" "$TMP/libs-new" >/dev/null 2>&1; then
      break
    fi

    mv "$TMP/libs-new" "$TMP/libs"
  done

  # Copy system libraries from 'libs' to BUNDELF_CODE_PATH and write the complete set of destination
  # paths (newly copied + pre-existing) to 'libs-copied-final', for use by patch_binaries_and_libs_rpath.
  copy_libs "$TMP/libs" >"$TMP/libs-copied-final" || exit 1

  remove_foreign_files

  # Generate non-unique list of system library paths:
  # The paths that the user lists come first, so that an application can use its own library if the bundle also has one of the
  # system with the same name.
  generate_extra_system_lib_paths "${_extra_syslibpaths[@]}" >>"$TMP/system-lib-paths"
  generate_system_lib_paths "$TMP/libs-copied-final" >>"$TMP/system-lib-paths"

  # Patch RPATH on all binaries in 'bins-copied' and libs in 'libs-copied-final'
  patch_binaries_and_libs_rpath "$TMP/bins-copied" "$TMP/libs-copied-final"

  # Patch the interpreters of the same files, and stop on any failure.
  # The RPATH must be set first: patchelf (seen with 0.17.2 and 0.18.0) corrupts non-PIE executables if the
  # RPATH is set after the interpreter, because it extends a segment over the one that follows it in memory.
  patch_interpreters "$TMP/bins-copied" "$TMP/libs-copied-final"

  # Copy LD and create convenience symlink to ld
  copy_to_bundle -L "$LD_PATH" "$LD_PATH"
  make_bundle_dir "/lib"
  rm -f "$BUNDELF_CODE_PATH/lib/ld" # 'ln -f' would make the symlink inside a directory that this leads to
  ln -s "$(echo "$LD_PATH" | sed -r 's|^/lib/|./|')" "$BUNDELF_CODE_PATH/lib/ld" || exit 1

  # Write a summary of binaries and libraries to BUNDELF_CODE_PATH. Do this last, because it shows that the bundle is
  # complete.
  write_digest || exit 1
}

# Run with --verify in the distribution that made the bundle, and with the bundle at the path where it was made, to check
# that all dynamic library dependencies are correctly being resolved to versions stored within BUNDELF_CODE_PATH.
if [ "$1" = "--verify" ]; then
  # Check the full list for any library dependencies being inadvertently resolved outside the install location.
  # Exits 0 if OK, 1 on any problems.
  init || exit 1
  verify
elif [ "$1" = "--bundle" ]; then
  init || exit 1
  all
  verify
fi
