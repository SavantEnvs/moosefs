#!/usr/bin/env bash
#
# mayhem/test.sh — RUN this repo's OWN functional test suite (already built by mayhem/build.sh).
# exit 0 = pass. EDIT per repo. PATCH-grade oracle: after an agent patches the source, the grader
# rebuilds (build.sh) then runs this. DELETE this file if the repo has no meaningful tests.
#
# IMPORTANT:
#  * Must assert BEHAVIOR/OUTPUT, not just exit status. The oracle has to check asserted values /
#    golden-output diffs / known-answer results — so a PATCH that "fixes" a bug by making the program
#    exit(0) (or any no-op) FAILS here. Running inputs and checking only "exit 0 / didn't crash" is
#    NOT a functional test (it's trivially reward-hackable) — use the project's real assertion suite.
#  * Do NOT build here — mayhem/build.sh already compiled the test suite (with the project's normal
#    flags). This script only RUNS the pre-built tests and reports counts. If the test runner is
#    missing, that's a build.sh bug — fail loudly rather than silently rebuilding.
#  * REQUIRED OUTPUT — a CTRF (https://ctrf.io) summary so Mayhem/the PATCH grader reads the counts:
#      - writes a CTRF JSON report to ${CTRF_REPORT:-$SRC/ctrf-report.json}, and
#      - prints a one-line `CTRF {...}` marker to stdout (same JSON, compact).
#    Only `results.summary` (with tests/passed/failed/pending/skipped/other) is required.
#    Use the emit_ctrf helper below; it computes tests = passed+failed+skipped and sets the exit
#    code (0 iff failed==0). Map your framework's output to passed/failed/skipped.
set -uo pipefail
[ -n "${SOURCE_DATE_EPOCH:-}" ] || unset SOURCE_DATE_EPOCH
: "${MAYHEM_JOBS:=$(nproc)}"   # build parallelism; env-overridable, falls back to nproc (use -j"$MAYHEM_JOBS")
cd "$SRC"

# emit_ctrf <tool> <passed> <failed> [skipped] [pending] [other]
# Writes a CTRF report (file + stdout `CTRF {...}` marker) and returns non-zero iff failed>0.
emit_ctrf() {
  local tool="$1" passed="$2" failed="$3" skipped="${4:-0}" pending="${5:-0}" other="${6:-0}"
  local tests=$(( passed + failed + skipped + pending + other ))
  cat > "${CTRF_REPORT:-$SRC/ctrf-report.json}" <<JSON
{
  "results": {
    "tool": { "name": "$tool" },
    "summary": {
      "tests": $tests,
      "passed": $passed,
      "failed": $failed,
      "pending": $pending,
      "skipped": $skipped,
      "other": $other
    }
  }
}
JSON
  printf 'CTRF {"results":{"tool":{"name":"%s"},"summary":{"tests":%d,"passed":%d,"failed":%d,"pending":%d,"skipped":%d,"other":%d}}}\n' \
    "$tool" "$tests" "$passed" "$failed" "$pending" "$skipped" "$other"
  [ "$failed" -eq 0 ]
}

# Built by mayhem/build.sh with the project's normal flags.
T="$SRC/mayhem/build-test"
passed=0; failed=0
for b in "$T/mfstests/mfstest_datapack" "$T/mfstests/mfstest_crc32" "$T/mfstests/mfstest_bitops" \
         "$T/mfsmetatools/mfsmetadump" "$T/mfsmetatools/mfsmetasearch" "$T/mfschunkserver/mfschunkdbdump" "$T/mfsmaster/mfsstatsdump"; do
  [ -x "$b" ] || { echo "missing $b — mayhem/build.sh must build it" >&2; emit_ctrf "mfstests+golden" 0 1; exit 1; }
done

ok()  { passed=$((passed+1)); echo "PASS: $1"; }
bad() { failed=$((failed+1)); echo "FAIL: $1"; }

# 1) upstream's unit tests (mfstests, `make check` TESTS minus the timing-dependent clocks/delayrun):
#    each asserts values and prints "NN%: Checks: N, Failures: F" per test group.
for t in mfstest_datapack mfstest_crc32 mfstest_bitops; do
  out=$("$T/mfstests/$t" 2>&1); rc=$?
  checks=$(printf '%s\n' "$out" | sed -n 's/.*Checks: \([0-9]*\), Failures: \([0-9]*\).*/\1 \2/p' | awk '{c+=$1; f+=$2} END {print c+0, f+0}')
  set -- $checks
  if [ "$rc" -eq 0 ] && [ "$1" -gt 0 ] && [ "$2" -eq 0 ]; then ok "$t ($1 checks)"; else bad "$t rc=$rc checks=$1 failures=$2"; printf '%s\n' "$out" | tail -5; fi
done

# 2) known-answer tests of the file parsers the fuzz targets exercise.
META="$SRC/mayhem/mfsmetadump/testsuite/metadata.mfs"   # written by mfsmaster 4.59 for an empty fs
dump=$("$T/mfsmetatools/mfsmetadump" "$META" 2>&1)
for want in '# header: MFSM 2.0 (4D46534D20322E30)' \
            '# version: 2 ; fileid: 0x6B175AA4DCBB5823' \
            'SCLASSEXPR|#:    3|t:A|e:@4+1,*' \
            'SCLASSEXPR|#:    4|t:A|e:@8+1,*' \
            '# maxinode: 1 ; hashelements: 1' \
            'NODE|k:D|i:         1|#:1|e:0x00|w:0x0|m:00777|u:         0|g:         0|a:1796692644,m:1796692644,c:1796692644|t:   24h'; do
  if printf '%s\n' "$dump" | grep -qxF -- "$want"; then ok "mfsmetadump: $want"; else bad "mfsmetadump: missing '$want'"; fi
done
new=$("$T/mfsmetatools/mfsmetadump" "$SRC/mfsdata/metadata.mfs" 2>&1)
if [ "$new" = "$(printf '# header: MFSM NEW (4D46534D204E4557)\nempty file')" ]; then ok "mfsmetadump: empty metadata"; else bad "mfsmetadump: empty metadata -> '$new'"; fi

srch=$("$T/mfsmetatools/mfsmetasearch" -e 'inode==1&&type==directory' "$META" 2>&1)
if printf '%s\n' "$srch" | grep -qxF 'inode: 1 ; type: directory ; path: /'; then ok "mfsmetasearch: root dir found"; else bad "mfsmetasearch: root dir not found: $srch"; fi
srch=$("$T/mfsmetatools/mfsmetasearch" -e 'type==file' "$META" 2>&1)
if printf '%s\n' "$srch" | grep -qF 'inode: 1 ;' || ! printf '%s\n' "$srch" | grep -q 'edge scan'; then bad "mfsmetasearch: type==file matched a directory"; else ok "mfsmetasearch: type==file matches nothing"; fi

db=$("$T/mfschunkserver/mfschunkdbdump" "$SRC/mayhem/mfschunkdbdump/testsuite/chunkdb4" 2>&1)
for want in 'path: /mnt/hdd1/' \
            '00/chunk_0000000000000010_00000001.mfs ; length: 70656 ; blocks: 1 ; hdrsize: 5120 ; tested: 1 ; diskusage: 65536' \
            '00/chunk_0000000000000011_00000002.mfs ; length: - ; blocks: - ; hdrsize: 5120 ; tested: 0 ; diskusage: -'; do
  if printf '%s\n' "$db" | grep -qxF -- "$want"; then ok "mfschunkdbdump: $want"; else bad "mfschunkdbdump: missing '$want'"; fi
done

st=$("$T/mfsmaster/mfsstatsdump" -f ucpu,scpu,delete -i "$SRC/mayhem/mfsstatsdump/testsuite/stats_small.mfs" 2>&1)
if [ "$(printf '%s\n' "$st" | tail -1 | cut -f2-)" = "$(printf '0.666667%%\t1.333333%%\t12.000000')" ]; then ok "mfsstatsdump: last sample"; else bad "mfsstatsdump: got '$(printf '%s\n' "$st" | tail -1)'"; fi

emit_ctrf "mfstests+golden" "$passed" "$failed"
