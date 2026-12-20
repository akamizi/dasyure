#!/bin/sh
# Build and run every test.  The list is the Main of each project, so a
# test added there runs here without touching this file or the images.
# Each test gets a directory of its own; the activation test runs twice
# on one directory, as the old release and the next start would.
set -eu

jobs="${JOBS:-$(nproc)}"
bin="${BIN:-bin}"
work="$(mktemp -d "${TMPDIR:-/tmp}/dasyure-tests.XXXXXX")"
export DASYURE_ALLOW_SPOOL_SELFTEST=1

projects="application_tests groups_tests spool_v2_policy_tests
          fs_atomic_replace_tests fs_probe_tests fs_nfs_rename_tests"

mains() {
  sed -n '/for Main use/,/;/p' "$1.gpr" \
    | grep -o '"[a-z_0-9]*\.adb"' | tr -d '"' | sed 's/\.adb$//' | sort -u
}

run() {
  name="$1"; shift
  dir="$(mktemp -d "${work}/${name}.XXXXXX")"
  if "$@" "${dir}" > "${work}/${name}.log" 2>&1; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name}"
    # Everything the test wrote, the JSON included.  A suite that fails many
    # assertions fails from its first one onwards, and the reason a start was
    # refused or a rule rejected a line is in the JSON, not in the assertion
    # that noticed it.  Bounded so a runaway test cannot fill the log.
    head -120 "${work}/${name}.log"
    exit 1
  fi
}

# Every object more than one task can reach is in the allow file, with
# why; a new one, or one gone, fails here (tools/shared_objects.pl).
perl tools/shared_objects.pl

# Le skin: registro, fogli e precache devono restare allineati.
scripts/check_skins.sh

for project in ${projects}; do
  alr -n exec -- gprbuild -P "${project}.gpr" -p -j"${jobs}"
done
gcc -I src/native-boundaries -o "${bin}/curl_share_lock_selftest" \
  tests/curl_share_lock_selftest.c -lcurl -lssl -lcrypto -lpthread
"${bin}/curl_share_lock_selftest"
echo "ok   curl_share_lock_selftest"

for project in ${projects}; do
  for main in $(mains "${project}"); do
    case "${main}" in
      dasyure_spool_v2_activation_selftest)
        dir="$(mktemp -d "${work}/activation.XXXXXX")"
        for phase in before after; do
          if "${bin}/${main}" "${phase}" "${dir}" \
               > "${work}/activation-${phase}.log" 2>&1; then
            echo "ok   ${main} ${phase}"
          else
            echo "FAIL ${main} ${phase}"
            head -120 "${work}/activation-${phase}.log"
            exit 1
          fi
        done
        ;;
      *)
        run "${main}" "${bin}/${main}"
        ;;
    esac
  done
done

run spool-selftest "${bin}/dasyure" spool-selftest
rm -rf "${work}"
echo "all tests ok"
