#!/usr/bin/env bash
#
# mayhem/build.sh — build this repo's fuzz harness(es). EDIT per repo.
#
# Runs inside the commit image (mayhem/Dockerfile) as `mayhem` in /mayhem. The base image
# (ghcr.io/savantenvs/base) already exports the build contract — use these, don't redefine:
#   CC, CXX             stock clang / clang++
#   LIB_FUZZING_ENGINE  -fsanitize=fuzzer   (link into each harness that has a LLVMFuzzer entry)
#   SANITIZER_FLAGS     -fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer
#                       (ASan + UBSan, both set to HALT — so Mayhem catches memory AND UB defects)
#   DEBUG_FLAGS         -g -gdwarf-3   (DWARF debug info — always on for fuzz/standalone builds,
#                       independent of the sanitizer off-switch; DWARF version must be < 4)
#   RUST_DEBUG_FLAGS    -C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3
#                       (thread through RUSTFLAGS on every cargo-fuzz build)
#   GO_DEBUG_FLAGS      -gcflags=all=-N -l
#                       (thread through go build / go-fuzz-build so the linked ELF keeps symbols)
#   SRC                 /mayhem (the repo source)
#
# Contract: build EVERYTHING here — one runnable binary per fuzz harness, AND the project's test
# suite (so mayhem/test.sh only has to RUN it, never compile). Keep it ADDITIVE (build upstream as
# upstream documents; don't edit upstream files). IMPORTANT: build the PROJECT ITSELF with
# $SANITIZER_FLAGS and $DEBUG_FLAGS (not just the harness) so the fuzzed code is instrumented
# AND carries DWARF < 4 symbols — otherwise ASan/UBSan only see the harness, not the library
# you're trying to find bugs in, and backtraces won't resolve project source lines. Build the TEST
# suite with the project's NORMAL flags (a clean, independent build) so test.sh stays an honest
# functional oracle and won't false-fail on benign UB. Leave the test binary/runner where test.sh
# expects it.
set -euo pipefail

# clang rejects SOURCE_DATE_EPOCH='' (empty) — it must be unset or a valid integer.
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH

# Build knobs come from the ENVIRONMENT (overridable), with sane defaults — no if-statements,
# just parameter-expansion fallbacks. Default sanitizers are the base's ASan+UBSan (halting); override
# per build via the Dockerfile's `--build-arg SANITIZER_FLAGS="..."`.
# NB: SANITIZER_FLAGS uses `=` (no colon) on purpose — `=` only fills when the var is UNSET, so an
# explicit EMPTY value (`--build-arg SANITIZER_FLAGS=`) is honored and builds with NO sanitizers
# (useful when you want the program's natural crash / full backtrace, not an ASan report). The other
# knobs use `:=` (default on empty too). MAYHEM_JOBS sets build parallelism (falls back to nproc).
: "${SANITIZER_FLAGS=-fsanitize=address,undefined -fno-sanitize-recover=all -fno-omit-frame-pointer}"
# DEBUG_FLAGS carries DWARF debug info INDEPENDENTLY of the sanitizer off-switch (so an empty
# SANITIZER_FLAGS still yields DWARF symbols). DWARF MUST be < 4 (Mayhem triage can't read >=4); clang-19's
# plain `-g` emits DWARF-5, so `-gdwarf-3` is explicit. Apply $DEBUG_FLAGS to the fuzz/harness/standalone
# builds (NOT the test/oracle build). Rust/Go carry the same intent via their language flags below.
: "${DEBUG_FLAGS:=-g -gdwarf-3}"
: "${RUST_DEBUG_FLAGS:=-C debuginfo=2 -C force-frame-pointers=yes -C llvm-args=-gdwarf-3}"
: "${GO_DEBUG_FLAGS:=-gcflags=all=-N -l}"
: "${CC:=clang}" ; : "${CXX:=clang++}" ; : "${LIB_FUZZING_ENGINE:=-fsanitize=fuzzer}"
: "${MAYHEM_JOBS:=$(nproc)}"
# COVERAGE_FLAGS: empty by default → no effect on the normal oracle build. Set it via the Dockerfile's
# `--build-arg COVERAGE_FLAGS="-fprofile-instr-generate -fcoverage-mapping"` to instrument the TEST
# build for source-coverage measurement (how much of the project the test suite actually exercises —
# a quality signal for the oracle; complements the anti-reward-hack sabotage check). APPEND it to the
# test build's compile+link flags in step 3 (NOT the fuzz build); after `test.sh` runs, merge with
# `llvm-profdata` and report with `llvm-cov`. Empty value is honored (`=`, not `:=`).
: "${COVERAGE_FLAGS=}"
export SANITIZER_FLAGS DEBUG_FLAGS RUST_DEBUG_FLAGS GO_DEBUG_FLAGS CC CXX LIB_FUZZING_ENGINE MAYHEM_JOBS COVERAGE_FLAGS

cd "$SRC"

# Upstream checks in the generated autotools files; a git checkout gives them arbitrary mtimes, so
# make would try to re-run aclocal/automake (not installed at upstream's version). Mark them current.
touch aclocal.m4 configure config.h.in
find . -path ./mayhem -prune -o -name Makefile.in -exec touch {} +

COMMON_CONF=(--enable-externalcflags --disable-mfsmount --disable-mfscgi --disable-mfsgui
             --disable-mfscli --disable-mfsbdev)
# --enable-externalcflags makes configure drop upstream's own CFLAGS, including -fwrapv (configure.ac,
# `if test "$GCC" = "yes"`). Upstream relies on wrapping signed arithmetic (e.g. liset64.c's
# `1<<(data&0x1F)`), and without -fwrapv UBSan reports shift-base/signed-overflow on code that is defined
# under upstream's flags. Keep it in every compile of upstream code.
UPSTREAM_CFLAGS="-fwrapv"

# 1) The project, sanitized + AFL-instrumented, out of tree in mayhem/build-afl. The offline tools
#    (mfsmetadump, mfsmetasearch, mfschunktool, ...) exit() on malformed input, so they are fuzzed
#    as AFL file-input targets (Mayhemfile `afl: true`, @@) rather than in-process.
$CC $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/lsan_off.c" -o "$SRC/mayhem/lsan_off.o"
mkdir -p "$SRC/mayhem/build-afl"
(
  cd "$SRC/mayhem/build-afl"
  if [ ! -f Makefile ]; then
    "$SRC/configure" "${COMMON_CONF[@]}" CC=afl-clang-fast \
      CFLAGS="-O1 $UPSTREAM_CFLAGS $SANITIZER_FLAGS $DEBUG_FLAGS" \
      LDFLAGS="$SANITIZER_FLAGS $SRC/mayhem/lsan_off.o"
  fi
  AFL_QUIET=1 make -j"$MAYHEM_JOBS"
)

# 1b) mfschunktool and `mfsmaster restore` don't read a file named by @@ as-is (mfschunktool skips
#     files not named chunk_<id>_<ver>.mfs; the master reads <DATA_PATH>/metadata.mfs). Relink each
#     program's own instrumented objects with a small staging wrapper (-Wl,--wrap=main) that copies
#     the input to where the tool reads it, then calls upstream's main. EXEEXT gives the relinked
#     binary its own name, so the stock binaries stay untouched.
for w in mfschunktool mfsmaster_restore mfsexports; do
  $CC $UPSTREAM_CFLAGS $SANITIZER_FLAGS $DEBUG_FLAGS -c "$SRC/mayhem/harnesses/${w}_wrap.c" -o "$SRC/mayhem/${w}_wrap.o"
done
(
  cd "$SRC/mayhem/build-afl"
  AFL_QUIET=1 make -C mfschunkserver mfschunktool_fuzz EXEEXT=_fuzz \
    LIBS="$SRC/mayhem/mfschunktool_wrap.o -Wl,--wrap=main"
  AFL_QUIET=1 make -C mfsmaster mfsmaster_restorefuzz EXEEXT=_restorefuzz \
    LIBS="$SRC/mayhem/mfsmaster_restore_wrap.o -Wl,--wrap=main"
  # mfsexports.cfg parser: master startup's exports_init() on @@, without the network loop.
  AFL_QUIET=1 make -C mfsmaster mfsmaster_exportsfuzz EXEEXT=_exportsfuzz \
    LIBS="$SRC/mayhem/mfsexports_wrap.o -Wl,--wrap=main"
)

# 2) libFuzzer harness for the storage-class label-expression parser (+ standalone reproducer).
#    config.h comes from the configured tree above.
mkdir -p "$SRC/mayhem/bin"
LP_SRCS=("$SRC/mayhem/harnesses/fuzz_labelparser.c" "$SRC/mfscommon/labelparser.c")
LP_INC=(-DHAVE_CONFIG_H -I"$SRC/mayhem/build-afl" -I"$SRC/mfscommon")
$CC $UPSTREAM_CFLAGS $SANITIZER_FLAGS $DEBUG_FLAGS $LIB_FUZZING_ENGINE "${LP_INC[@]}" "${LP_SRCS[@]}" \
  "$SRC/mayhem/lsan_off.o" -o "$SRC/mayhem/bin/fuzz_labelparser"
$CC $UPSTREAM_CFLAGS $SANITIZER_FLAGS $DEBUG_FLAGS "${LP_INC[@]}" "$STANDALONE_FUZZ_MAIN" "${LP_SRCS[@]}" \
  "$SRC/mayhem/lsan_off.o" -o "$SRC/mayhem/bin/fuzz_labelparser-standalone"

# 3) Test build with the project's NORMAL flags (independent of the fuzz build): upstream's mfstests
#    unit tests plus the metadata tools test.sh checks against golden output.
mkdir -p "$SRC/mayhem/build-test"
(
  cd "$SRC/mayhem/build-test"
  if [ ! -f Makefile ]; then
    env -u CFLAGS -u LDFLAGS "$SRC/configure" "${COMMON_CONF[@]}" \
      CFLAGS="-O2 $UPSTREAM_CFLAGS $COVERAGE_FLAGS" LDFLAGS="$COVERAGE_FLAGS"
  fi
  make -j"$MAYHEM_JOBS"
  make -C mfstests -j"$MAYHEM_JOBS" mfstest_datapack mfstest_crc32 mfstest_bitops
)
