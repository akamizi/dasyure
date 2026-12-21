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

# Gli scheletri delle pagine sono la fonte; l'Ada generata è committata e deve
# corrispondere (tools/page_skeletons.pl).  Rigenera e confronta: uno scheletro
# modificato senza rigenerare è una build rossa, non una pagina sbagliata.
sh tests/page_skeletons_check.sh
skeletons="$(mktemp -d "${TMPDIR:-/tmp}/page-skeletons.XXXXXX")"
perl tools/page_skeletons.pl src/ui/pages "${skeletons}"
for file in dasyure_page_skeletons.ads dasyure_page_skeletons.adb; do
  if ! diff -q "src/ui/${file}" "${skeletons}/${file}" > /dev/null 2>&1; then
    echo "FAIL page_skeletons drift: src/ui/${file} does not match src/ui/pages"
    rm -rf "${skeletons}"
    exit 1
  fi
done
rm -rf "${skeletons}"
echo "ok   page_skeletons"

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
