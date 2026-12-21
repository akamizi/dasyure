#!/bin/sh
# Proves tools/page_skeletons.pl: the Ada it writes from a skeleton, and its
# refusal of a marker that names no slot.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/page-skeletons.XXXXXX")
trap 'rm -rf "$work"' EXIT

cp -R "$root/tests/page_skeletons/probe" "$work/pages"
perl "$root/tools/page_skeletons.pl" "$work/pages" "$work/out"

for file in dasyure_page_skeletons.ads dasyure_page_skeletons.adb; do
   if ! diff -u "$root/tests/page_skeletons/expected/$file" "$work/out/$file"; then
      echo "FAIL page_skeletons: $file differs from the expected output" >&2
      exit 1
   fi
done

# A marker that names no slot must stop the generator, not reach a page.
echo '<body>{% navv %}</body>' > "$work/pages/three.html"
if perl "$root/tools/page_skeletons.pl" "$work/pages" "$work/out2" 2>"$work/err"; then
   echo "FAIL page_skeletons: an unknown slot was accepted" >&2
   exit 1
fi
if ! grep -q 'unknown slot' "$work/err"; then
   echo "FAIL page_skeletons: an unknown slot did not say 'unknown slot' on stderr" >&2
   exit 1
fi

# Nor may one the generator does not even recognise go through as text.
echo '<body>{% Nav %}</body>' > "$work/pages/three.html"
if perl "$root/tools/page_skeletons.pl" "$work/pages" "$work/out3" 2>"$work/err"; then
   echo "FAIL page_skeletons: a malformed marker was accepted" >&2
   exit 1
fi

echo "ok   page_skeletons"
