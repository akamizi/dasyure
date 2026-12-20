#!/bin/sh
# Coerenza fra il registro delle skin in theme.js, i fogli in themes/ e la
# lista di precache del service worker.  Non è un parser CSS: pretende che
# ogni selettore di una skin cominci con :root[data-skin="<id>"], che è la
# regola che tiene due skin separate, e che le classi che una skin nomina
# esistano davvero nel nostro markup o nei nostri fogli.
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
theme_js="$root/static/dasyure/theme.js"
skins="$root/static/dasyure/themes"
sw="$root/static/dasyure/sw.js"
harness="$root/scripts/check_theme_dom.mjs"

failed=0
fail () { echo "FAIL $*" >&2; failed=$((failed + 1)); }

ids=$(sed -n '/\(var\|const\|let\) SKINS = \[/,/\];/p' "$theme_js" \
      | sed -n 's/.*id: *"\([a-z0-9-]*\)".*/\1/p')

if [ -z "$ids" ]; then
   fail "theme.js has no SKINS registry"
fi

if [ -n "$ids" ]; then
   echo "$ids" | grep -qx dasyure || fail "SKINS must contain dasyure"
   [ "$(echo "$ids" | head -1)" = dasyure ] || fail "dasyure must be the first skin"

   for id in $ids; do
      [ "$id" = dasyure ] && continue
      [ -f "$skins/$id.css" ] || fail "skin '$id' has no file themes/$id.css"
      grep -q "\"/static/dasyure/themes/$id.css\"" "$sw" \
         || fail "sw.js does not precache themes/$id.css"
   done
fi

if [ -d "$skins" ]; then
   for file in "$skins"/*.css; do
      [ -e "$file" ] || break
      id=$(basename "$file" .css)
      echo "$ids" | grep -qx "$id" || fail "themes/$id.css is not in SKINS"

      # Ogni regola, anche dentro una @media e anche scritta su una riga sola,
      # deve stare sotto lo scope della skin; le sole eccezioni sono le
      # @-rules che le contengono.
      bad=$(awk -v scope=":root[data-skin=\"$id\"]" '
         {
            line = $0
            sub(/\/\*.*\*\//, "", line)
            if (index(line, "{") == 0) next
            sel = substr(line, 1, index(line, "{") - 1)
            gsub(/^[ \t]+|[ \t]+$/, "", sel)
            if (sel == "" || sel ~ /^@/ || index(sel, scope) == 1) next
            print sel
         }' "$file")
      if [ -n "$bad" ]; then
         fail "themes/$id.css has selectors outside :root[data-skin=\"$id\"]: $(echo "$bad" | head -1)"
      fi

      # Una classe nostra che una skin nomina e che non esiste da nessuna
      # parte è un selettore morto: il porting più probabile errore.
      for name in $(grep -oE '\.(xeno|ui)-[a-z0-9-]+' "$file" | sort -u); do
         grep -rqF "$name" "$root/src" "$root/static/dasyure/ui.css" \
            "$root/static/dasyure/ui.js" "$root/static/dasyure/theme.css" \
            || fail "themes/$id.css styles '$name', which nothing else uses"
      done
   done
fi

# Il comportamento di theme.js si prova con node, dove c'è: nel builder della
# CI non c'è, e lì resta il solo lint.
if [ -f "$harness" ] && command -v node >/dev/null 2>&1; then
   node "$harness" || fail "check_theme_dom.mjs"
fi

if [ "$failed" -ne 0 ]; then
   echo "check_skins: $failed failure(s)" >&2
   exit 1
fi

echo "ok   check_skins"
