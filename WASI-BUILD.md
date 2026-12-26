# WASI build

This branch builds GNU gzip 1.15 as a WebAssembly component for WASI Preview 2
(`wasm32-wasip2`), for the Lodebear sandbox. It is upstream gzip plus a small
support layer in `wasi/` and two short changes in `gzip.c`. The same component
is `gzip`, `gunzip` and `zcat`.

## Toolchain

Set `WASI_SDK_PATH` to wasi-sdk 35. Check out `lodebear/wasi-libc` alongside
this repository and build its Preview 2 sysroot:

```sh
../wasi-libc/build-wasi-libc.sh
```

The sysroot defaults to `../wasi-libc/sysroot-wasip2`. Export an absolute
`WASI_SYSROOT` to use a different one.

A git checkout has no `configure` script. The first build fetches the pinned
gnulib submodule and runs `./bootstrap`, which needs the programs that
`bootstrap.conf` lists under `buildreq` (autoconf, automake, gettext, texinfo
and others). Delete `configure` to run this step again.

## Build

```sh
WASI_SDK_PATH=/path/to/wasi-sdk ./build-gzip-wasi.sh
```

The result is `build-wasip2/gzip`. Other settings:

| Variable | Default | Meaning |
| --- | --- | --- |
| `WASI_SYSROOT` | `../wasi-libc/sysroot-wasip2` | Preview 2 sysroot |
| `GZIP_BUILD_DIR` | `build-wasip2` | Out-of-tree build directory |
| `JOBS` | `8` | Parallel make jobs |
| `CFLAGS` | `-O2` | Compiler flags |

The configure step runs once per build directory. Delete the directory after
changing the toolchain, the compiler flags or the configure options.

## What is changed

- `gzip.c` installs no signal handlers on WASI. No signal reaches a guest, and
  wasi-libc has no `sigaction()`.
- `gzip.c` keeps its messages in a buffer until it ends. The sandbox stops a
  program as soon as the reader of its output is gone. For
  `gzip -v * 2>&1 | head -1` this is after the first message, and an incomplete
  `.gz` file would stay. With `-c`, `-l` and `-t` there is no output file to
  protect, and each message leaves at once.
- `wasi/compat.c`: a wrapper for `fchmod()`. The build script lists the wrapped
  functions in `WRAP` and gives them to the linker with `--wrap`. Without the
  wrapper gzip prints a warning and returns status 2 for every file, because
  WASI cannot set permission bits.
- `wasi/include/stdlib.h` declares `qsort_r()`, which wasi-libc contains but
  does not declare. gnulib needs it for `gzip -r`.
- The build script sets `GNU_STANDARD=0`. gzip then decompresses when its name
  is `gunzip`, and `zcat` also writes to standard output. Upstream has shell
  scripts with these names.
- The build script leaves out these scripts, the manual pages and the gnulib
  replacement for `sigaction()`, which is for Windows. It reserves a stack of
  1 MiB, because `gzip -r` calls itself for each directory level.

## Runtime contract

The component imports only standard WASI 0.2 interfaces: `wasi:cli`,
`wasi:io`, `wasi:clocks` and `wasi:filesystem`. It needs:

- the name of the command in the first argument (`argv[0]`), for `gunzip` and
  `zcat`;
- write access to the directory of each file, because gzip creates the new file
  there and then deletes the original;
- a host that supports `wasi:cli/exit.exit-with-code` for status 2 (warning).
  Status 1 is an error.

gzip deletes the original only after all writes to the new file were
successful. After an error it deletes the incomplete new file and keeps the
original. When the host stops gzip, for example at a time limit, the incomplete
file stays beside the original. `gzip -f` replaces it.

The compressed data is the same as from a native gzip 1.15. gzip stores the
name and the time of the original, and `gunzip -N` restores them.

Not available in this build:

- `zgrep`, `zdiff`, `zcmp`, `zless`, `zmore`, `zforce`, `znew` and `gzexe`: they
  are shell scripts that start other programs. Use `zcat file.gz | grep ...`;
- the question before gzip replaces an existing file: there is no terminal.
  gzip keeps the file, prints a message and returns status 2, like a native gzip
  without a terminal. Use `-f`;
- file permissions: the new file gets the default permissions of the host. An
  executable script loses its executable bit on the host;
- the time of a file on standard input: `gzip < file` stores no time, because a
  WASI stream has none. `gzip file` and `gzip -c file` store it;
- status 2 in two rare cases: the original has more than one hard link, or a
  directory has the name of the new file. The sandbox reports its own error for
  both. gzip prints that error, keeps all files and returns status 1. In the
  second case it also ends before the files that follow;
- a separate `--help` for gunzip and zcat: both print the help of gzip. Their
  messages start with their own name, not with `gzip:`.

## Test

`wasi/test-gzip-wasi.sh` runs the component under the wasmtime CLI in a
temporary directory. It checks files, pipes, names and time stamps, the levels,
a 20 MB file, directories, existing targets, damaged data, the formats of
compress and pack, messages and exit statuses. It also checks that the original
stays when the disk is full or the directory is read-only. The test needs a
gzip program on the host.

```sh
WASMTIME=/path/to/wasmtime ./wasi/test-gzip-wasi.sh
```

The upstream test suite can check the component as well. Configure and build
gzip natively in another directory, replace its `gzip` with a script that starts
the component under wasmtime, and run `make -C tests check`. One test fails:
`pipe-output` expects the SIGPIPE signal, which WASI does not have.
