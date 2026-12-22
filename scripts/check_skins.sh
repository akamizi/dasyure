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

# The block vocabulary: ids emitted on an element that carries xeno-block.  The
# Ada doubles its quotes, so the opening tag is matched in the joined text and
# the class simply has to follow within the same element.
blocks=$(tr '\n' ' ' < "$root/src/ui/dasyure_ui.adb" \
   | grep -oE 'id=""xeno-[a-z0-9-]+""[^<]{0,140}xeno-block' \
   | sed 's/^id=""//; s/"".*//' | sort -u)

if [ -d "$skins" ]; then
   for file in "$skins"/*.css; do
      [ -e "$file" ] || break
      id=$(basename "$file" .css)
      echo "$ids" | grep -qx "$id" || fail "themes/$id.css is not in SKINS"

      # Ogni regola, anche dentro una @media e anche scritta su più righe,
      # deve stare sotto lo scope della skin; le sole eccezioni sono le
      # @-rules che le contengono.  Il selettore si accumula finché non arriva
      # la graffa: leggerlo riga per riga lascerebbe passare un elenco spezzato
      # su due righe, che è il modo più facile di scrivere una regola che esce.
      bad=$(awk -v scope=":root[data-skin=\"$id\"]" '
         function report(sel) {
            gsub(/^[ \t]+|[ \t]+$/, "", sel)
            if (sel == "" || sel ~ /^@/) return
            # Ogni voce di un elenco deve portare lo scope: "a, b" non basta
            # perché b vincerebbe comunque fuori dalla skin.
            n = split(sel, parts, ",")
            for (k = 1; k <= n; k++) {
               part = parts[k]
               gsub(/^[ \t]+|[ \t]+$/, "", part)
               if (part == "") continue
               if (index(part, scope) != 1) { print part; return }
            }
         }
         {
            # Prima si tolgono i commenti, anche quelli su più righe: il testo
            # di un commento non è un selettore, e lasciarlo dentro farebbe
            # segnalare come "fuori scope" la testa di un foglio.
            line = $0
            out = ""
            while (line != "") {
               if (incomment) {
                  end = index(line, "*/")
                  if (end == 0) { line = ""; continue }
                  line = substr(line, end + 2)
                  incomment = 0
                  continue
               }
               start = index(line, "/*")
               if (start == 0) { out = out line; line = ""; continue }
               out = out substr(line, 1, start - 1)
               line = substr(line, start + 2)
               incomment = 1
            }
            line = out
            while (line != "") {
               if (depth == 0) {
                  at = index(line, "{")
                  if (at == 0) { buf = buf " " line; line = ""; continue }
                  report(buf " " substr(line, 1, at - 1))
                  buf = ""
                  depth = 1
                  line = substr(line, at + 1)
               } else {
                  if (index(line, "{") > 0) depth++
                  if (index(line, "}") > 0) { depth--; if (depth < 0) depth = 0 }
                  # Il resto della riga dopo una graffa chiusa può contenere
                  # un selettore nuovo: si riparte da lì.
                  if (depth == 0) {
                     cut = index(line, "}")
                     line = substr(line, cut + 1)
                     if (line ~ /^[ \t]*$/) line = ""
                  } else {
                     line = ""
                  }
               }
            }
         }' "$file")
      if [ -n "$bad" ]; then
         fail "themes/$id.css has selectors outside :root[data-skin=\"$id\"]: $(echo "$bad" | head -1)"
      fi

      # Una classe nostra che una skin nomina e che non esiste da nessuna
      # parte è un selettore morto: il porting più probabile errore.
      # La classe deve esistere come parola intera: cercarla come sottostringa
      # fa passare '.xeno-poll' perché esiste '.xeno-poll-options', che è
      # esattamente il selettore morto che questo controllo deve trovare.
      for name in $(grep -oE '\.(xeno|ui)-[a-z0-9-]+' "$file" | sort -u); do
         bare=$(printf '%s' "$name" | sed 's/^\.//')
         # A sinistra non serve un confine: il punto lo è già, e pretendere
         # un altro carattere perderebbe i selettori composti (".a.b").
         pat=$(printf '%s([^a-z0-9-]|$)' \
                  "$(printf '%s' "$name" | sed 's/\./\\./g')")
         # Due modi di esistere: una regola nei nostri fogli, oppure la classe
         # su un elemento del markup.  Un blocco che la pelle nomina sta nel
         # secondo caso, e cercare solo la forma con il punto lo direbbe morto.
         in_markup=$(printf 'class="([^"]*[^a-z0-9-])?%s([^a-z0-9-]|")' "$bare")
         grep -rqE "$pat" "$root/src" "$root/static/dasyure/ui.css" \
            "$root/static/dasyure/ui.js" "$root/static/dasyure/theme.css" \
            || grep -rqE "$in_markup" "$root/src" \
            || fail "themes/$id.css styles '$name', which nothing else uses"
      done

      # Un blocco che una skin nomina e che nessuna pagina emette è un
      # selettore morto, e su un blocco costa più che su una classe: la skin
      # crede di aver spostato qualcosa che non c'è, e la pagina resta com'era
      # senza dire perché.  I blocchi sono gli id che portano xeno-block nello
      # stesso elemento; un id che esiste altrove nel codice o nei nostri
      # script è comunque un elemento vero, e non si segnala.
      for name in $(grep -oE '#xeno-[a-z0-9-]+' "$file" | sort -u); do
         bare=$(printf '%s' "$name" | sed 's/#//')
         printf '%s\n' "$blocks" | grep -qx "$bare" && continue
         grep -rqE "id=\"\"$bare\"\"|id=\"$bare\"|id = \"$bare\"" \
            "$root/src" "$root/static" \
            || fail "themes/$id.css names block '$name', which no page emits"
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
