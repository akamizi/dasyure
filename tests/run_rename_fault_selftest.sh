#!/usr/bin/env bash
# Regression test for the Overwrite=False durable-write rename leak in
# src/helpers/stabbypossum_fs.adb (Write_Durable_Exact_Text_File_Under and
# Write_Durable_Exact_Storage_File_Under).
#
# Builds a small LD_PRELOAD shim (fault_inject_rename.c) that fails exactly
# one rename() destination, and runs `stabbypossum spool-selftest` under it so
# the final same-directory rename of a durable write's ".tmp" staging file
# onto its destination fails deterministically. The spool-selftest binary
# (src/app/stabbypossum_spool_selftest.adb, Rename_Fault_Tmp_Cleanup_Test)
# asserts the ".tmp" file never survives that failure. Without the fix, the
# ".tmp" file leaks and spool-selftest reports failure; with the fix, the
# ".tmp" file is cleaned up and spool-selftest reports success.
#
# Usage:
#   tests/run_rename_fault_selftest.sh
#
# Both passes use independent fresh directories under mktemp -d. The stabbypossum
# binary at bin/stabbypossum (built via `alr build`) must already exist.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

if [ ! -x bin/stabbypossum ]; then
  echo "tests/run_rename_fault_selftest.sh: bin/stabbypossum not found; run 'alr build' first" >&2
  exit 1
fi

work_dir="$(mktemp -d)"
trap 'rm -rf "$work_dir"' EXIT

shim="$work_dir/librename_fault.so"
gcc -shared -fPIC -o "$shim" tests/fault_inject_rename.c -ldl

if [ "$#" -ne 0 ]; then
  echo "This test uses an isolated temporary basedir; no arguments accepted." >&2
  exit 1
fi
base="$work_dir/basedir"
mkdir -p "$base"

spool_target="$base/spool/fs-rename-fault-selftest/guarded-spool.json"
storage_target="$base/fs-rename-fault-selftest/guarded-storage.json"

echo "==> spool-selftest without fault injection (sanity check)"
mkdir -p "$work_dir/sanity"
STABBYPOSSUM_ALLOW_SPOOL_SELFTEST=1 ./bin/stabbypossum spool-selftest "$work_dir/sanity"

echo "==> spool-selftest with rename() faulted for the durable-write regression targets"
# The self-test resets only its own named fixture subdirectories.
LD_PRELOAD="$shim" \
STABBYPOSSUM_FAULT_RENAME_TARGET="$spool_target:$storage_target" \
STABBYPOSSUM_ALLOW_SPOOL_SELFTEST=1 \
./bin/stabbypossum spool-selftest "$base"

echo "==> tmp-leak check"
if [ -e "$spool_target.tmp" ] || [ -e "$storage_target.tmp" ]; then
  echo "FAIL: orphaned .tmp file survived a failed Overwrite=False durable rename" >&2
  exit 1
fi

echo "PASS: no orphaned .tmp file after the fault-injected rename failure"
