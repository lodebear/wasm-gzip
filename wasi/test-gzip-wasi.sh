#!/usr/bin/env bash
# Smoke test for the WASI gzip component under the wasmtime CLI.
#
# Runs typical command lines on files in a temporary directory and compares the
# output, the exit status and the files that remain. The gzip program of the
# host reads and writes files for the component.
#
# Environment:
#   GZIP_WASM  component to test (default: build-wasip2/gzip)
#   WASMTIME   wasmtime CLI (default: wasmtime on PATH)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
GZIP_WASM="$(realpath "${GZIP_WASM:-$ROOT/build-wasip2/gzip}")"
WASMTIME="${WASMTIME:-wasmtime}"

for tool in "$WASMTIME" gzip; do
  command -v "$tool" >/dev/null || { echo "Missing $tool"; exit 1; }
done
[[ -f "$GZIP_WASM" ]] || { echo "Missing $GZIP_WASM; run ./build-gzip-wasi.sh"; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir "$T/work"
cd "$T/work"

failures=0
pass() { echo "PASS $*"; }
fail() { echo "FAIL $*"; failures=$((failures + 1)); }

# The time limit turns a hang into a failed check. The component acts on the
# name in argv[0].
wasm() { timeout 120 "$WASMTIME" run --argv0 "$1" --dir . --env TZ=UTC0 "$GZIP_WASM" "${@:2}"; }
gzip_wasm() { wasm gzip "$@"; }
gunzip_wasm() { wasm gunzip "$@"; }
zcat_wasm() { wasm zcat "$@"; }

# same NAME ACTUAL EXPECTED
same() {
  if [[ "$2" == "$3" ]]; then pass "$1"; else fail "$1: got '$2', want '$3'"; fi
}

# check NAME STATUS OUTPUT PROGRAM ARGUMENT... : run a program and compare the
# status and the output. OUTPUT has the messages after the data.
check() {
  local name="$1" want="status $2: $3" status=0 out
  shift 3
  out="$("$@" 2>"$T/err")" || status=$?
  same "$name" "status $status: $out$(cat "$T/err")" "$want"
}

# files NAME EXPECTED : compare the names of all files in this directory.
files() { same "$1" "$(find . -type f | sort | tr '\n' ' ')" "$2 "; }
# start NAME : use a new empty directory.
start() { mkdir "$T/work/$1"; cd "$T/work/$1"; }

start replace
printf 'one\ntwo\n' >a.txt
touch -d '2024-01-02 03:04:05.5 UTC' a.txt
check "compress" 0 "" gzip_wasm a.txt
files "the .gz file replaces the original" "./a.txt.gz"
same "the host reads the file" "$(gzip -dc a.txt.gz)" $'one\ntwo'
same "time of the .gz file" "$(stat -c %.1Y a.txt.gz)" 1704164645.5
mv a.txt.gz b.gz
touch -d '2025-06-07 08:09:10 UTC' b.gz
check "stored name and time" 0 "" gunzip_wasm -kN b.gz
same "restored time" "$(cat a.txt; stat -c %Y a.txt)" $'one\ntwo\n1704164645'
check "decompress" 0 "" gunzip_wasm b.gz
files "the new file replaces the .gz file" "./a.txt ./b"
same "time of the .gz file for the new file" "$(stat -c %Y b)" 1749283750

start options
printf 'one\ntwo\n' >a.txt
printf 'three\n' >b.txt
check "keep, several files, verbose" 0 $'a.txt:\t-25.0% -- created a.txt.gz
b.txt:\t-33.3% -- created b.txt.gz' gzip_wasm -kv a.txt b.txt
files "originals stay" "./a.txt ./a.txt.gz ./b.txt ./b.txt.gz"
check "list" 0 '         compressed        uncompressed  ratio uncompressed_name
                 34                   8 -25.0% a.txt' gzip_wasm -l a.txt.gz
check "zcat" 0 $'one\ntwo\nthree' zcat_wasm a.txt.gz b.txt.gz
check "suffix" 0 "" gzip_wasm -S .pressed b.txt
check "suffix for decompression" 0 "three" gzip_wasm -dc -S .pressed b.txt.pressed
check "other suffix is refused" 2 "gunzip: b.txt.pressed: unknown suffix -- ignored" gunzip_wasm b.txt.pressed
version="$(gzip_wasm --version)"
same "release number" "${version%%$'\n'*}" "gzip 1.15"

# An existing target stays, and gzip does not wait for an answer.
printf 'old\n' | gzip >c.txt.gz
printf 'new\n' >c.txt
check "existing target" 2 $'gzip: c.txt.gz already exists;\tnot overwritten' gzip_wasm c.txt
same "existing target is unchanged" "$(cat c.txt; gzip -dc c.txt.gz)" $'new\nold'
check "existing target with -f" 0 "" gzip_wasm -f c.txt
same "existing target is replaced" "$(ls c.*; gzip -dc c.txt.gz)" $'c.txt.gz\nnew'

start data
head -c 300000 /dev/urandom >random
seq 1 3000000 >big.txt
sums="$(cksum random big.txt)"
for level in 1 6 9; do
  gzip_wasm -"$level" -c random | gzip -dc | cmp - random && pass "level $level, binary data"
  gzip -"$level" -c random | gzip_wasm -dc | cmp - random && pass "level $level from the host"
done
gzip_wasm --rsyncable <random | gunzip_wasm | cmp - random && pass "pipes and --rsyncable"
check "20 MB file" 0 "" gzip_wasm random big.txt
gzip -t big.txt.gz && pass "the host tests the 20 MB file"
check "test" 0 "" gzip_wasm -t big.txt.gz random.gz
check "decompress the 20 MB file" 0 "" gunzip_wasm random.gz big.txt.gz
same "20 MB file is the same" "$(cksum random big.txt)" "$sums"

start tree
mkdir -p d/sub/deep
printf '1\n' >d/one
printf '2\n' >d/sub/two
printf '3\n' >d/sub/deep/three
printf '4\n' | gzip >d/sub/four.gz
check "recursion" 0 "" gzip_wasm -r d
files "each file is compressed once" "./d/one.gz ./d/sub/deep/three.gz ./d/sub/four.gz ./d/sub/two.gz"
check "recursive decompression" 0 "" gunzip_wasm -r d
files "each file is decompressed" "./d/one ./d/sub/deep/three ./d/sub/four ./d/sub/two"
check "directory without -r" 2 "gzip: d is a directory -- ignored" gzip_wasm d

# Several members, data after the last one, damaged data.
start damaged
{ printf 'one\n' | gzip; printf 'two\n' | gzip; } >two.gz
{ cat two.gz; printf 'garbage'; } >trail.gz
{ cat two.gz; head -c 512 /dev/zero; } >zeros.gz
seq 1 20000 | gzip >whole.gz
head -c 5000 whole.gz >short.gz
{ head -c -8 whole.gz; printf '\1\2\3\4'; tail -c 4 whole.gz; } >crc.gz
printf 'plain text\n' >text.gz
check "members" 0 $'one\ntwo' gunzip_wasm -c two.gz
check "garbage after a member" 2 $'one\ntwo\ngzip: trail.gz: decompression OK, trailing garbage ignored' gzip_wasm -dc trail.gz
check "zero bytes after a member" 0 $'one\ntwo' gzip_wasm -dc zeros.gz
check "wrong checksum" 1 $'\ngzip: crc.gz: invalid compressed data--crc error' gzip_wasm -t crc.gz
check "short file" 1 $'\ngunzip: short.gz: unexpected end of file' gunzip_wasm short.gz
check "no gzip format" 1 $'\ngzip: text.gz: not in gzip format' gzip_wasm -d text.gz
files "input files with errors stay" "./crc.gz ./short.gz ./text.gz ./trail.gz ./two.gz ./whole.gz ./zeros.gz"
check "missing file" 1 "gzip: missing: No such file or directory" gzip_wasm missing
check "missing .gz file" 1 "gunzip: missing.gz: No such file or directory" gunzip_wasm missing

# Formats of compress and pack.
printf '\x1f\x9d\x90\x68\xca\xb0\x61\xf3\x06\x44\xc0\x81\x05\x0f\x12\x54\x00' >hello.Z
printf '\x1f\x1e\x00\x00\x00\x06\x03\x01\x01\x00\x61\x6e\x62\x16\xc8' >banana.z
check "compress format" 0 "hello hello hello" zcat_wasm hello.Z
check "pack format" 0 "banana" zcat_wasm banana.z

# The original must stay when gzip cannot write the complete new file. A limit
# on the file size works like a full disk.
start full
head -c 300000 /dev/urandom >random
limited() { (trap '' XFSZ; ulimit -f 100; gzip_wasm "$@"); }
check "full disk" 1 $'\ngzip: random.gz: File too large' limited random
files "the original stays, the incomplete file does not" "./random"
if [[ "$(id -u)" != 0 ]]; then
  mkdir locked
  printf 'x\n' >locked/x
  chmod 555 locked
  check "read-only directory" 1 $'\ngzip: locked/x.gz: Permission denied' gzip_wasm locked/x
  files "the original stays in a read-only directory" "./locked/x ./random"
  chmod 755 locked
fi

if [[ $failures -ne 0 ]]; then
  echo "$failures check(s) failed"
  exit 1
fi
echo "All checks passed"
