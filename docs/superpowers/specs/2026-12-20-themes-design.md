# Temi dell'interfaccia web: sistema di skin e porting di Pika

Data: 2026-12-20
Stato: proposta, in attesa di approvazione

## Intento

Oggi Dasyure ha un solo aspetto, con due modi (chiaro e scuro) scelti dal sistema
o da `localStorage`. Vogliamo un sistema di **skin**: più fogli di stile
alternativi, scelti per browser, e la prima skin è il porting di **Pika** dal
repo `snac-style` di voron (`https://codeberg.org/voron/snac-style`), così che
un'istanza Dasyure possa avere l'aria di snac senza smettere di essere Dasyure.

Perché: il minimalismo di snac piace e i suoi temi esistono già, ma Dasyure non
può adottarli alla lettera. Il lavoro serve a recuperarne l'aspetto restando
padroni del nostro markup.

## Cosa c'è oggi (misurato)

- Le view principali sono un guscio: il server manda `<main id="xeno-app">` con
  un loader e attributi `data-*`, e `ui.js` (2.693 righe) disegna tutto
  interrogando le API Mastodon. Senza JS non c'è interfaccia: il lavoro sui temi
  non tocca questo, e la modalità senza JS resta fuori scope.
- Markup: 256 classi `xeno-*` distinte più le classi Semantic UI (`ui segment`,
  `ui button`, ...). `ui.css` ha 307 regole, `theme.css` 869 righe quasi tutte
  di variabili.
- Superficie di tema attuale: `theme.css` definisce `--xeno-*` sotto `:root` e
  `:root[data-theme="dark"]`; `theme.js` (100 righe) risolve il modo da
  `localStorage` o dal sistema, mette `data-theme` su `<html>` prima del paint e
  crea il bottone sole/luna in fondo al `<body>`. Il link al foglio è fisso
  (`PWA_Head`, `src/ui/dasyure_ui.adb:106`), emesso con `Asset("theme.css")`.
- Asset statici: serviti da `static/` relativo alla directory di lavoro
  (`Dasyure_Static_Root = "static/dasyure"`), nessun bundler, nessun passo di
  build. `sw.js` ha `CACHE_NAME = "dasyure-static-v2"` e una lista `PRECACHE`
  esplicita.
- Pika: 109 regole scritte contro il markup di snac (`.snac-post-header`,
  `.snac-avatar`, `.snac-top-user-banner`, `#clear`,
  `input[class^="snac-btn-"]`). È un tema **scuro**: fondo `#22272b`, testo
  `#c9ccd3`, accento verde `#618f45`, quattordici variabili `--color-*` di cui
  una sola coppia chiara (`--color-light: #e9e9e9`). Nessuna variante chiaro/scuro
  e nessun `prefers-color-scheme`: un modo solo. Un breakpoint, a 768px.
- Il repo `snac-style` **non ha licenza**: Codeberg riporta `license: None` e
  non c'è file `LICENSE`. Vedi "Riferimenti e licenza".

## Obiettivi

1. Un contratto di skin: un file CSS che, caricato dopo `ui.css`, cambia
   l'aspetto senza toccare il markup e senza duplicare `ui.css`.
2. Scelta per browser, persistente, applicata prima del primo paint.
3. Pika come prima skin, riconoscibile dal suo screenshot: palette, tipografia,
   forme, spaziature, avatar tondi, intestazione dei post.
4. Nessuna regressione per chi oggi ha scelto chiaro o scuro.
5. Aggiungere una skin domani deve essere: un file, una riga nel registro.

## Non obiettivi

- Interfaccia senza JS (rimandata; decisione separata).
- Compatibilità con i CSS di snac presi invariati (vedi approccio C).
- Skin per istanza o per utente sul server: la scelta resta nel browser.
- Variante scura di Pika in questo lavoro.
- Riscrivere Semantic UI o `ui.css`.

## Antigoal

- Un tema che richieda modifiche al markup Ada: se serve, l'approccio è
  sbagliato, non il tema.
- Un fork di `ui.css` per ogni skin: due fogli da tenere allineati.
- Un lampo di tema sbagliato al caricamento.
- Un tema che rompe PWA o offline.

## Vincoli

- Niente passo di build: file statici, serviti così come sono.
- `theme.js` è già caricato sincrono in `<head>`: è il posto dove decidere la
  skin prima del paint.
- Il service worker precarica una lista esplicita: le skin vanno gestite lì.
- `scripts/image-smoke.sh` legge `PRECACHE` da `sw.js` e chiede ogni percorso
  con `curl`, aspettandosi 200: ogni file aggiunto alla lista diventa un
  controllo automatico che esiste ed è leggibile.
- `Asset()` aggiunge il marcatore `?v=` agli asset emessi dal server; il link
  iniettato da JS deve portare un marcatore equivalente per non finire in cache
  vecchia.

## Approcci considerati

**A. Solo token.** Ogni skin ridefinisce le `--xeno-*`. Costo: ~40 righe per
skin. Prende la palette di Pika e nulla della sua forma. Scartato: l'obiettivo
dichiarato è recuperare l'aspetto, e Pika è fatto di forme oltre che di colori.

**B. Skin di aspetto (scelta).** Un foglio per skin che (1) ridefinisce i token
e (2) sovrascrive le classi `xeno-*` e il pezzo di Semantic UI che serve.
Riproduce Pika davvero. Costo del primo: ~250-350 regole. Costo dei successivi:
molto minore, perché la struttura dello sheet si riusa. Scelto perché è l'unico
che dà Pika come la si è vista senza legarsi al vocabolario di snac.

**C. Livello di compatibilità snac.** Uno sheet che mappa `.snac-*` sul nostro
markup, poi i CSS di snac entrano invariati. Stesso ordine di lavoro di B, ma
fragile dove il DOM di snac differisce, e ci lega per sempre alle sue
assunzioni. Scartato.

## Design

### File

```
static/dasyure/theme.css              # intatto: token base, chiaro e scuro
static/dasyure/theme.js               # esteso: registro, scelta, iniezione
static/dasyure/themes/pika.css        # prima skin
docs/themes.md                        # contratto, come si scrive una skin
```

Una skin è un file sotto `static/dasyure/themes/`. Niente sottodirectory, niente
asset propri in questa prima iterazione: se una skin vorrà un'immagine, la
aggiungeremo con lo stesso meccanismo.

### Il contratto di una skin

Un file CSS, caricato **dopo** `ui.css` e `theme.css`, che:

1. può ridefinire i token `--xeno-*` sotto `:root[data-skin="<id>"]`;
2. può sovrascrivere le classi `xeno-*` e le classi Semantic UI usate dalle
   pagine, **solo** dentro `:root[data-skin="<id>"]`, così nessuna regola esce
   dalla propria skin;
3. non deve richiedere markup nuovo, e non deve dare per scontato il JS;
4. dichiara i modi che copre: `light` da sola, o `light` e `dark`.

Il punto 2 è ciò che rende le skin componibili e impedisce che due skin si
pestino i piedi: tutto è annidato sotto un attributo su `<html>`.

### Registro e scelta

`theme.js` tiene un registro, un array di oggetti:

```js
const SKINS = [
  { id: "dasyure", label: "Dasyure", modes: ["light", "dark"],
    themeColor: { light: "#000000", dark: "#121316" } },
  { id: "pika",    label: "Pika",    modes: ["dark"],
    themeColor: { dark: "#22272b" } }
];
```

`themeColor` è la mia decisione dopo la revisione: `theme.js` già scrive
`<meta name="theme-color">` prima del paint, e senza un valore per skin il
browser mobile terrebbe il nero di Dasyure sopra una pagina Pika. Il manifest
resta con il suo `theme_color` statico: è il colore di quando l'app è chiusa, e
cambiarlo richiederebbe di generarlo dal server.

`dasyure` non è un file: è l'aspetto di oggi, senza foglio aggiuntivo. Le altre
hanno `static/dasyure/themes/<id>.css`.

Due chiavi in `localStorage`, per non rompere chi ha già scelto:

- `dasyure-theme` — il modo, `light` o `dark`: **la chiave di oggi, invariata**;
- `dasyure-skin` — il nome della skin, assente significa `dasyure`.

Se la skin attiva copre un solo modo, il modo salvato resta scritto ma non
applicato: `data-theme` prende l'unico modo disponibile e il bottone sole/luna
non compare. Tornando a una skin che copre entrambi i modi, la scelta di prima
torna valida.

### Applicazione prima del paint

`theme.js` è già sincrono in `<head>`. Nell'ordine:

1. legge `dasyure-skin` e `dasyure-theme`;
2. se la skin non è `dasyure`, inserisce in `<head>` un
   `<link rel="stylesheet" href="/static/dasyure/themes/<id>.css?v=<marcatore>">`,
   prendendo il marcatore dalla query del proprio `<script src>`;
3. mette `data-skin` e `data-theme` su `<html>`.

Il foglio inserito durante il parsing dell'head blocca il rendering del
contenuto che segue, quindi non c'è lampo. Va verificato a schermo: se il lampo
comparisse lo stesso, la mitigazione è emettere il link dal server leggendo un
cookie, e lo annotiamo come cambio di decisione, non come dettaglio.

### Il selettore

Oggi c'è un bottone in fondo al `<body>` che alterna chiaro e scuro.
Diventa un piccolo comando con due parti: il nome della skin attiva come
bottone, che apre un elenco delle skin disponibili, e l'interruttore chiaro/scuro
accanto, presente solo se la skin copre entrambi i modi. Requisiti: `aria-label`
esplicito, apertura e chiusura da tastiera, `Escape` per chiudere, nessuna
dipendenza da Semantic UI. Senza JS il selettore non c'è e vale la skin
`dasyure`: è il comportamento dichiarato, non un difetto.

### Service worker

`CACHE_NAME` passa a `dasyure-static-v3` (le vecchie cache vengono scartate come
già avviene al cambio di nome). In `PRECACHE` entra solo il foglio della skin
predefinita; le altre skin si mettono in cache alla prima richiesta, con un
gestore per `/static/dasyure/themes/` in strategia cache-first. Motivo: le skin
cresceranno di numero e ogni file pesa decine di KB; precaricarle tutte
punirebbe chi ne usa una.

Effetto collaterale utile: aggiungere una voce a `PRECACHE` la fa controllare da
`scripts/image-smoke.sh`, che chiede ogni percorso e pretende 200.

### Il porting di Pika

Pika è scura: la palette sono i suoi quattordici `--color-*` mappati sui nostri
token (`--color-background` → `--xeno-bg`, `--color-secondary` →
`--xeno-surface`, `--color-foreground` → `--xeno-text`, `--color-primary` →
`--xeno-accent`, `--color-muted` → `--xeno-muted`, `--color-border` →
`--xeno-line`, e così via). Da lì in poi il lavoro è la forma.

Si prende: la palette, la tipografia, i raggi e le ombre, gli avatar tondi, la
riga di metadati sopra il post, il trattamento di link, citazioni, codice,
immagini, i controlli dei moduli (`input`, `select`, `textarea`, con il bordo
che si marca al focus), il footer, e la resa a 768px.

Non si prende: i selettori che esistono solo nel DOM di snac (`#clear`,
`input[class^="snac-btn-"]`, `.snac-*`), e la larghezza fissa del contenitore se
contrasta con il nostro guscio. Dove un elemento di snac non ha corrispondente
(l'intestazione utente, il banner in alto), si applica lo spirito — spaziatura,
peso tipografico — all'elemento nostro più vicino.

`modes: ["dark"]`: con Pika attiva l'interruttore chiaro/scuro non compare, e la
scelta chiaro/scuro di prima resta salvata e torna valida tornando a Dasyure.

### Riferimenti e licenza

Il riferimento è il repo `https://codeberg.org/voron/snac-style`: il piano lo
clona in una directory di lavoro e usa `pika.png` come riferimento visivo e
`pika.css` come elenco di colori e di intenzioni.

I valori di colore sono fatti e si possono riportare; **le regole no**, finché
il repo non ha una licenza. Due strade, e la scelta è di chi possiede il
progetto:

1. **Chiedere a monte** (a voron, o a chi mantiene `snac-style`) una licenza o
   un permesso, e citarlo. Sblocca anche i temi successivi dello stesso repo,
   quindi vale la pena farlo comunque.
2. **Scrivere le regole da noi**, guardando lo screenshot e prendendo solo i
   colori, con una riga di attribuzione in testa al file e in `NOTICE`.

Finché la scelta non è presa, il lavoro su `themes/pika.css` procede con la
strada 2, che non dipende da nessuno. Se arriva il permesso, si può ripartire
dal CSS originale e risparmiare tempo.

### Documentazione

`docs/themes.md` con il contratto di cui sopra, il registro, il funzionamento
della persistenza, come si aggiunge una skin, e perché tutto è annidato sotto
`data-skin`.

### Cosa resta al costruttore

- Scrivere `themes/pika.css` guardando i riferimenti, e verificarlo a schermo su
  login, timeline, singolo post, impostazioni, pagina pubblica e mobile.
- La forma del selettore (misura, posizione, elenco) entro i requisiti dati.
- Il gestore di cache del service worker per le skin non predefinite.
- Se conviene un `data-skin` emesso dal server come attributo di `<html>` in
  aggiunta a quello messo da JS: è una comodità per chi scrive CSS, non un
  requisito.

## Criteri di accettazione

1. Il selettore elenca `Dasyure` e `Pika`; scegliendo Pika l'aspetto cambia e la
   scelta sopravvive al ricaricamento e alla riapertura del browser.
2. Con Pika attiva non compare l'interruttore chiaro/scuro; tornando a Dasyure
   ricompare con la scelta di prima.
3. Nessun lampo di tema sbagliato al caricamento (verificato a schermo e in
   navigazione privata).
4. Le due skin non si influenzano: le regole di Pika sono tutte sotto
   `:root[data-skin="pika"]`.
5. `scripts/image-smoke.sh` verde con le nuove voci in `PRECACHE`, e
   `dasyure_pwa_selftest` verde.
6. Con il service worker attivo, una skin già visitata continua a caricarsi a
   rete spenta: `sw.js` non risponde alle navigazioni (esce subito quando
   `mode === "navigate"`, e il selftest lo pretende), quindi qui si verifica che
   il *foglio della skin* sia servito dalla cache di runtime, non che la pagina
   si apra offline. Nessun obiettivo di pagina offline in questo lavoro.
7. `docs/themes.md` descrive il contratto abbastanza da scrivere una terza skin
   senza leggere il codice di Pika.

## Portata: cosa resta fuori

- **Template di benvenuto dell'operatore.** La landing di serie riceve gli asset
  del tema perché non dichiara un manifest e `Append_Greeting_Template` vi
  inietta `PWA_Head` (`src/ui/dasyure_ui.adb:636`, `:696`). Un template che
  porta già un `<link rel="manifest">` non riceve né `theme.css` né `theme.js`:
  oggi perde già la modalità scura, e con le skin ignorerebbe anche quelle.
  Resta così, documentato in `docs/themes.md`: correggerlo è una modifica Ada e
  contraddice l'antigoal. La landing di serie è invece in portata e va
  verificata a schermo come le altre pagine.

## Decisioni prese in revisione

Il documento è stato letto da un revisore indipendente prima di arrivare qui.
Queste sono le decisioni che ho preso io, non lui:

- `theme-color` per skin nel registro, e `theme.js` lo applica prima del paint;
  il manifest resta statico.
- Il criterio 6 parlava di "caricarsi offline" senza che esista una navigazione
  offline: riscritto su ciò che il service worker fa davvero.
- I template di benvenuto dell'operatore escono di portata e finiscono
  documentati, invece di toccare il codice Ada.
- Pika è scura, non chiara come avevo scritto: corretto il modo dichiarato, il
  registro e i criteri.
