# BundELF - all the benefits of statically-linked binaries, without the faff

## What is BundELF?

BundELF (pron. 'Bundle-f') is a Linux ELF dynamically-linked binary executable patcher and bundler. It creates distribution-independent executable package bundles, for any tool, utility, or application. Its bundled packages, consisting of patched binaries and dynamic libraries, provide much the same benefits as statically-linked binaries but without the recompilation faff.

Compared to statically-linked binaries, BundELF-generated binaries make a much simpler and more generalised alternative, because statically-linked binaries:
1. are not always (or even often) readily available;
2. can be hard and costly to compile manually;
3. cannot be generated for certain applications and tools which inherently rely on being able to load dynamic libaries.

BundELF can patch and bundle _any_ existing ELF binary, together with its dynamic library dependencies. The binary can be a tool, a utility or an application. With relative library paths, you can copy the bundle to any filesystem location. The bundle is independent of the source distribution.

You can also use containers or namespaces to isolate binaries that have different or conflicting library dependencies. A BundELF bundle does not need a container or a namespace. Thus you can run a bundle inside an existing container.

## Why use BundELF?

BundELF use cases:
- Bundling Alpine binaries for running within, but completely independently of, any arbitrary distribution (including GLIBC-based distributions)
- Bundling GLIBC-based applications for running within Alpine (or indeed any other distribution)

BundELF is a core technology component of:
- https://github.com/newsnowlabs/dockside -- to allow running complex Node-based IDE applications and container-setup processes inside containers running an unknown arbitrary Linux distribution
- https://github.com/newsnowlabs/runcvm -- to allow running QEMU, virtiofsd, dnsmasq and other tools inside a container (and indeed a VM) running an unknown arbitrary Linux distribution

## Types of BundELF bundle

BundELF can create bundles with either relative or absolute dynamic library paths:
- absolute library paths require the execution filesystem path to be predefined, but support hard-linked binaries and libraries;
- relative library paths allow the bundle to be copied or mounted to any desired filesystem path, and binaries may still be executed by prefacing the call with the source distribution's dynamic linker/interpreter (which BundELF helpfully packages in).

Relative library paths are the most flexible, so this is the default.

You can move a bundle that has relative library paths away from `BUNDELF_EXEC_PATH`, under these conditions:

- Start each binary with the dynamic linker in the bundle, e.g. `/moved/lib/ld /moved/usr/bin/git`.
- Do not give the dynamic linker a symlink to a binary in another directory, because the binary can then use the libraries of the host. Give the real path of the binary.
- A binary that starts other binaries from the bundle, such as git, can fail. To prevent this, make a symlink at `BUNDELF_EXEC_PATH` that leads to the bundle. It is then not necessary to use `lib/ld`.

## How does BundELF work?

In short, BundELF works by modifying the interpreter RPATH records inside the ELF headers of your needed binaries and their dynamic library dependendies. This avoid the need to set the `LD_LIBRARY_PATH` to override the linker's search path as well as issues that can arise when using that approach.

In practice, the process is a little more involved. Here's what BundELF does:

1. Copy your needed binary executables to the bundle location. If fully-qualified filepaths are given, they will be used, otherwise the binary will be located on the `PATH` using `which`.
2. Copy any specifically needed application folders (e.g. Node apps) to the bundle location, and scan them for any contained executable binaries or dynamic libraries. If a symlink there leads to a binary or library that is not in the bundle, BundELF includes that file and prints a message. If an absolute symlink leads to another file or to a directory in `BUNDELF_DYNAMIC_PATHS`, BundELF makes it lead to the copy in the bundle. If a symlink leads to anything else outside the bundle, BundELF keeps the symlink and prints a warning. If such a symlink is relative, it is broken in the bundle, and verification fails. Verification also fails if the symlink leads to a directory that contains a binary or library. To prevent this, also list the directory that it leads to.
3. Detect the dynamic library dependencies of each binary.
4. Scan any specifically-needed extra dynamic library folders for additional libraries to bundle.
5. Copy all needed dynamic libraries (dependencies plus extras specified) to the bundle location. If a library is a symlink that leads to another directory, BundELF copies the file that the symlink leads to. BundELF keeps a symlink in `BUNDELF_DYNAMIC_PATHS` to a library that is in the bundle, if the library is in the same directory or library paths are absolute.
6. Generate a comprehensive set of 'system' library paths for the bundle, adding any specifically-needed extra extra library paths.
7. Detect the dynamic linker (e.g. `/lib/ld-musl-x86_64.so.1` or `/lib/x86_64-linux-gnu/ld-linux-x86-64.so.2`), copy it to the bundle and patch all bundled binaries to use it.
8. Generate a suitable absolute or relative library path (`RPATH`) and patch (using [`patchelf`](https://github.com/droidian/patchelf)) all bundled binaries and dynamic libraries to use it.
9. Test every bundled binary and dynamic library to check that the linker's resolution of dynamic library dependencies will _only_ use files from inside the bundle, and not inadvertently (due to bug or misconfiguration) attempt to load any libraries from the source system.

N.B. `BUNDELF_CODE_PATH` can be different to `BUNDELF_EXEC_PATH`, to allow for
     mounting the former at `BUNDELF_EXEC_PATH`.

### Inputs

BundELF is controlled through the following environment variables:

- `BUNDELF_CODE_PATH` - [mandatory] the bundle location, a path where binaries and libraries will be copied to e.g. `/opt/bundle/mybundle`. The path must be absolute, and cannot be `/`. The directory must be empty, or not exist. If it contains a file, such as an earlier bundle, BundELF stops with an error.
- `BUNDELF_EXEC_PATH` - [optional] the path where binaries and libraries will be _executed from_ (defaults to `BUNDELF_CODE_PATH`) - useful where you are building the bundle at one location and intend to copy or mount it at another location (`BUNDELF_EXEC_PATH`) before executing. The path must be absolute.
- `BUNDELF_BINARIES` - [optional] list of specific binaries to be scanned and copied e.g. `"busybox ip bash /path/to/myapp"`. If a binary does not exist, BundELF stops with an error. If a path is not an executable file, BundELF skips it with a warning. If a binary is also in `BUNDELF_DYNAMIC_PATHS`, list its real path, and not a path through a symlink. BundELF copies a statically-linked binary unchanged.
- `BUNDELF_DYNAMIC_PATHS` - [optional] list optional additional paths (e.g. Node application trees) to be scanned and copied e.g. `/usr/src/myapp`. If a path is not a directory, BundELF skips it with a warning.
- `BUNDELF_EXTRA_LIBS` - [optional] list extra library paths to be scanned and copied (e.g. `/usr/lib/xtables /usr/libexec/coreutils /usr/lib/qemu/*.so`). If a path does not exist, or is a broken symlink, BundELF skips it with a warning. If a pattern matches a symlink to a directory, BundELF also skips the symlink with a warning. To include that directory, list its path.
- `BUNDELF_MERGE_BINDIRS` - [optional] set to non-empty, makes specified binaries be copied to `$BUNDELF_CODE_PATH/bin`. For the limitations, see [Merged binary directories](#merged-binary-directories).
- `BUNDELF_LIBPATH_TYPE` - [optional] set to `absolute` or `relative` (the default) to determine how ELF RPATHs are calculated
- `BUNDELF_EXTRA_SYSTEM_LIB_PATHS` - [optional] list of extra system library paths to be added to the RPATH, before the other paths. See [Applications with their own libraries](#applications-with-their-own-libraries).

N.B. `BUNDELF_BINARIES`, `BUNDELF_DYNAMIC_PATHS`, `BUNDELF_EXTRA_LIBS` and `BUNDELF_EXTRA_SYSTEM_LIB_PATHS` are lists, separated by spaces or newlines. An item can be a pattern, such as `/usr/lib/qemu/*.so`. Use a full path in a pattern. BundELF does not search the `PATH` for a pattern such as `bash*`.

N.B. If `BUNDELF_LIBPATH_TYPE` is `absolute` and `BUNDELF_EXEC_PATH` differs from `BUNDELF_CODE_PATH`, make the bundle on a system where `BUNDELF_EXEC_PATH` does not exist. With glibc, verification can otherwise use the libraries there, instead of those in the new bundle.

N.B. A `BUNDELF_EXEC_PATH` of `/` is for a bundle that is used as a root directory, e.g. with `chroot`. Use relative library paths for such a bundle, because this path always exists. If you must use absolute library paths, verification with glibc can fail to detect a wrong library.

N.B. Do not use a colon or a non-ASCII character in the name of a binary or library in `BUNDELF_DYNAMIC_PATHS`, because BundELF can then stop with an error. Spaces are permitted.

N.B. At least one of `BUNDELF_BINARIES` or `BUNDELF_DYNAMIC_PATHS` must be provided. If the bundle would be empty, BundELF stops with an error. If the bundle contains files, but no binaries or libraries to patch, BundELF prints a warning.

### Applications with their own libraries

Some applications keep their own libraries in a directory beside their binaries, e.g. `/opt/myapp/lib` for `/opt/myapp/bin/myapp`. To bundle such an application, list its directory and its library directory:

```
export BUNDELF_DYNAMIC_PATHS="/opt/myapp" BUNDELF_EXTRA_SYSTEM_LIB_PATHS="/opt/myapp/lib" BUNDELF_CODE_PATH="/opt/bundelf/myapp"
make-bundelf-bundle.sh --bundle
```

Give the real path of each directory, and not a path through a symlink. If a launcher of the application sets `LD_LIBRARY_PATH`, set the same value when you make the bundle. Otherwise, verification can fail, because BundELF does not know which libraries the application uses.

If the application is in `/usr` or `/lib`, `BUNDELF_EXTRA_SYSTEM_LIB_PATHS` is usually not necessary. If the application has a library directory that you must add, verification prints its name. If a program does not find its libraries, verification fails. If a plugin does not find its libraries, verification only gives a warning.

Each binary in the bundle searches the directories in `BUNDELF_EXTRA_SYSTEM_LIB_PATHS` first. If two programs need different libraries with the same name, verification fails. In that case, make a bundle for each program. If a program and its own plugin need different libraries with the same name, BundELF cannot bundle them.

### Merged binary directories

By default, a bundle keeps the original path of each file. For example, BundELF copies `/usr/bin/git` to `$BUNDELF_CODE_PATH/usr/bin/git`.

If `BUNDELF_MERGE_BINDIRS` is set, BundELF copies each binary in `BUNDELF_BINARIES` to `$BUNDELF_CODE_PATH/bin`, and puts nothing at its original path. Files from `BUNDELF_DYNAMIC_PATHS` and `BUNDELF_EXTRA_LIBS` still keep their original paths. As a result:

- If a symlink in `BUNDELF_DYNAMIC_PATHS` leads to a binary in `BUNDELF_BINARIES`, BundELF makes the symlink lead to the binary in `$BUNDELF_CODE_PATH/bin`.
- If an application starts a binary by its original path, it does not find the binary in the bundle. Configure the application to use the merged directory. If you cannot, do not set `BUNDELF_MERGE_BINDIRS`.
- If two binaries have the same filename, the bundle contains only the last one.

Some applications look for their helper programs in a fixed directory. When you run such an application, tell it where the directory is in the bundle. For example, for git on Alpine:

```
export BUNDELF_BINARIES="git" BUNDELF_DYNAMIC_PATHS="/usr/libexec/git-core" BUNDELF_CODE_PATH="/opt/bundelf/git" BUNDELF_MERGE_BINDIRS=1
make-bundelf-bundle.sh --bundle

# When you run git from the bundle
GIT_EXEC_PATH=/opt/bundelf/git/usr/libexec/git-core /opt/bundelf/git/bin/git clone https://...
```

### Verification

After BundELF makes a bundle, it verifies the bundle. To verify a bundle again, run `make-bundelf-bundle.sh --verify` with the same environment variables. Do this in the distribution that made the bundle, and with the bundle still at `BUNDELF_CODE_PATH`. `--verify` does not support any other distribution or location.

BundELF does not patch or verify a file for another processor architecture. It copies the file unchanged, and prints a message that starts with `SKIPPED` when it makes the bundle.

BundELF prints one of these results for each other file:

- `GOOD`: BundELF found no problem.
- `BAD`: The bundle has a fault, and verification fails. For example, a library that a program needs is missing, a binary loads a library outside the bundle, a program loads another library than its original does, or a symlink is broken.
- `WARNING`: A library might not work. The dynamic linker cannot load it, or it loads another library than its original does. Verification does not fail, because BundELF does not know if a program uses the library, or which libraries that program provides.

If there are warnings, verification prints the number of libraries at the end. If your application uses one of these libraries:

- If verification prints directories to add to `BUNDELF_EXTRA_SYSTEM_LIB_PATHS`, add them and make the bundle again.
- If a library is missing from the build system, install it and make the bundle again.
- Test the application in the bundle.

Verification does not run the binaries, and it has these limits:

- Verification does not report a symbol that is missing from a library. If a library has the correct name but the wrong contents, a binary can pass verification and still fail to start. To test a binary, run it in each distribution where you will use it.
- If `BUNDELF_DYNAMIC_PATHS` contains a symlink that is broken on the build system, verification fails, even if your application does not use the symlink. To prevent this, install the file that the symlink leads to, or remove the symlink before you make the bundle.
- If you run `--verify` separately, BundELF does not compare these files with their originals: a binary in a merged binary directory, and a file from a relative path in `BUNDELF_DYNAMIC_PATHS`. `--bundle` compares them.
- If a binary loads a library by its name while it runs, verification does not check that the library is in the bundle. If the library is not there, the dynamic linker searches the library directories of the host. If the host has the library, the binary uses it, and can fail. To prevent this, add the library to `BUNDELF_EXTRA_LIBS`.

If a bundle was made on a distribution that uses musl, such as Alpine, unset `LD_LIBRARY_PATH` before you run a binary from the bundle. The dynamic linker of musl searches the directories in `LD_LIBRARY_PATH` before those in the bundle, so the binary can otherwise use a library of the host.

## Examples

```
# Run this in the directory that contains make-bundelf-bundle.sh
docker run --rm -it -v "$PWD:/bundelf:ro" alpine

# Run these in the container
apk add nodejs busybox bash git curl file patchelf
export BUNDELF_BINARIES="node busybox curl bash git" BUNDELF_DYNAMIC_PATHS="/usr/libexec/git-core" BUNDELF_CODE_PATH="/opt/bundelf/myappbundle"
/bundelf/make-bundelf-bundle.sh --bundle
```

## See also

- [Linux dynamic linker](https://en.wikipedia.org/wiki/Dynamic_linker)
- [ld.so(8) — Linux manual page](https://man7.org/linux/man-pages/man8/ld.so.8.html)
- [Shared Library (Wikipedia)](https://en.wikipedia.org/wiki/Shared_library)
- [Dynamic Libraries (IBM)](https://developer.ibm.com/tutorials/l-dynamic-libraries/)
