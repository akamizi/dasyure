# Journal — consolidamento della macchina a stati dello spool

## 2026-09-17 — La compatibilità con snac2 sul filesystem è abbandonata

Stabbypossum nasce leggendo la basedir di snac2 e scrivendola nello stesso
modo. Da oggi quella promessa vale solo sul filo: le attività, le firme
e le risposte HTTP restano quelle che snac2 si aspetta, il contenuto del
disco no.

La decisione arriva da un audit di sicurezza. Le password erano
conservate come un solo passaggio di SHA1 su nonce, uid e password,
che è ciò che fa snac2. Una basedir rubata regalava ogni password alla
velocità con cui una scheda grafica calcola SHA1, che è enorme. Non si
poteva fare di meglio restando compatibili, perché il formato è il
formato.

Ora si usa scrypt, preso da OpenSSL che era già collegata, quindi senza
aggiungere una dipendenza. Costa memoria oltre che tempo, e i parametri
di costo viaggiano dentro ogni valore salvato, così si possono alzare
domani senza invalidare nulla:

```
scrypt$16384$8$1$<salt esadecimale>$<impronta esadecimale>
```

Gli hash vecchi continuano a funzionare. Il primo accesso riuscito su
uno di quelli lo riscrive nel formato nuovo, in silenzio: nessuno deve
cambiare password, nessuno resta fuori, e una basedir esistente si
converte da sola man mano che la gente entra. Provato su una basedir
creata dalla versione precedente: accesso con la stessa password,
riscrittura avvenuta, secondo accesso contro il formato nuovo, password
sbagliata ancora sbagliata.

Da qui in avanti il formato su disco è una scelta nostra e non
un'eredità. Vale la pena dirlo per intero, perché è un cambio di
strategia e non un dettaglio: Stabbypossum ha cominciato la sua storia
tecnologica.

## 2026-09-16 — Lo spool passa da dodici stati a sei directory

Layout finale, una directory per stato:

```
tmp/  ingress/  validation/  ready/  waiting/<minuto>/  terminal/<mese>/
```

Nessuna directory di possesso. Ogni stadio lavora il controllo dove si
trova e lo sposta solo quando il passo è concluso, quindi un riavvio
ripete il passo invece di lasciare lavoro a metà. Quello che proteggeva
la vecchia `active` vive nello scheduler, che tiene l'id del controllo in
mano a uno stadio e non lo rimette in coda quando l'indice viene
ricostruito.

Commit, in ordine:

- `32531dc` la validazione degli ingressi diventa uno stadio suo.
- `679c1ab` il worker legge il verdetto in `data.validation` invece di
  ricalcolare i controlli sul mittente.
- `6690e01` il validatore sposta in `ready`; `validation/post` sparisce.
- `2d3c2d6` sanitizer transazionale, `sanitizing` eliminata; aggiunte le
  sveglie fra stadi (`Stabbypossum_Spool_Wakeup`), smoke da 68 a 51 secondi.
- `d1d2e15` `quarantine`, `failed` ed `exhausted` diventano `terminal`.
- `0a10f50` `sanitization` diventa `ingress`, `validation/pre` diventa
  `validation`.
- `0d63d19` `scheduled` e `deferred` diventano `waiting`.
- `0663da1` il worker lavora dove il controllo attende, `active` sparisce.
- `55f200e` finestra dei ritentativi da 4h46 a tre giorni e mezzo.
- `f0a5cfc` il layout si costruisce in una fase sua, prima di tutto.
- `fb1c2b8` tolto un duplicato lasciato dalla fusione di `waiting`.
- `7c257ff` nessun controllo uccide più il processo.

Difetto trovato e corretto strada facendo: il recovery non rimetteva in
coda i controlli fermi in `validation` dopo un riavvio.

## 2026-09-16 — Il down di produzione, e cosa insegna

Stabbypossum non è ripartito dopo il deploy: il controllo di buona
formazione dello spool ha trovato una directory che non conosceva,
`validation/pre` rimasta dentro `validation`, ha dichiarato invalida
l'intera partizione e ha sollevato `Program_Error`. Drone non è poi
riuscito a rimediare, perché `docker service update --force
--detach=false` attende la convergenza di un task che non c'era più. Una
directory di troppo è diventata ore di disservizio, con in mano solo uno
stack trace di indirizzi esadecimali.

Correzioni:

- `Normalize_Layout` è ora la prima cosa che tocca lo spool. Per ogni
  partizione su disco crea quello che serve, come `mkdir -p`, e svuota le
  directory dei vecchi nomi in quelle nuove. Recovery e controlli vedono
  una forma sola.
- Una entry estranea dentro uno stato viene segnalata e saltata: una
  directory di troppo non disabilita una partizione, e una partizione non
  ferma il server.
- Il controllo dice quale stato, quale partizione e quale percorso
  rifiuta, invece del generico "spool non disponibile".
- **Nessun `raise` è rimasto nel programma principale.** I barrier di
  avvio loggano e servono degradati, il bootstrap dell'amministratore
  segnala una configurazione sbagliata invece di sollevare, il fallimento
  del bind imposta un codice di uscita, il main ha un gestore che cattura
  tutto e stampa una riga leggibile. Il quarto task ha ricevuto il
  gestore che gli altri tre avevano già.
- `.drone.yml`: il deploy spegne il task, sostituisce l'immagine, la
  riaccende, e un controllo separato riporta l'esito. Prima aspettava la
  convergenza di un servizio che non aveva nulla su cui convergere.

Regola stabilita dall'utente, valida da qui in avanti: **questa
applicazione non deve esplodere MAI.**

### Prova del percorso di aggiornamento

Costruita l'immagine del giorno prima, le si è fatto creare un basedir,
poi ci si è avviata sopra l'immagine nuova. Tutte le vecchie directory
vengono migrate, il server sale, zero barrier falliti. Ripetuto piantando
directory estranee dentro gli stati: sale lo stesso, senza
`PROGRAM_ERROR` e senza dump esadecimali. Script in
`upgrade_sweep_test.sh` (scratchpad di sessione). Attenzione: i controlli
vanno piantati nella partizione che il loro envelope dichiara e con il
proprio nome di file, altrimenti il recovery li mette giustamente in
quarantena e la prova non dimostra nulla.

## 2026-09-16 — Il layout in una tabella sola

Il layout era sparso su cinque punti: l'enumerazione degli stati, il nome
della directory, tre funzioni sulla forma, e due liste di stati ricopiate
a mano dentro lo spool, una per crearlo e una per scandirlo. Ora c'è una
tabella costante in `stabbypossum_spool_helpers.ads`:

```ada
V2_Layout : constant array (V2_Spool_State) of V2_State_Layout :=
  [V2_Tmp        => ("tmp             ",  3, V2_Flat),
   V2_Ingress    => ("ingress         ",  7, V2_Flat),
   V2_Validation => ("validation      ", 10, V2_Flat),
   V2_Ready      => ("ready           ",  5, V2_Flat),
   V2_Waiting    => ("waiting         ",  7, V2_Minute_Bucketed),
   V2_Terminal   => ("terminal        ",  8, V2_Month_Bucketed)];
```

Ogni riga dà il nome della directory e la sua forma: piatta con gli shard
dentro, oppure con un livello di bucket a minuti o a mesi. Per rinominare
uno stato basta la riga. Per aggiungerne uno servono anche il valore
nell'enumerazione e le transizioni che lo raggiungono, perché quelle sono
la macchina a stati, non il layout.

## 2026-09-16, sera — Il bottone hate

`a72f2af` su master. La riga sotto ai messaggi è like, reply, repost e
hate (💩); salvare un messaggio si chiama Save e sta nel menu.

Premendo hate parte un `Dislike` ActivityStreams verso l'autore e resta
il voto locale; ripremendolo parte l'`Undo`. Un `Dislike` in arrivo muove
un contatore sulla entry e notifica l'autore, come un Like muove le
stelle: è un terzo tipo di delta accanto a star e reblog, con l'array
`instance_disliked_by` da cui si ricavano sia il conteggio sia il voto
di chi guarda. L'API di Mastodon non ha il dislike, quindi i due endpoint
e i campi `disliked` e `dislikes_count` sono nostri.

Lo smoke prova le due direzioni: in arrivo il contatore sale e l'undo lo
azzera; in uscita lo stub deve ricevere davvero il `Dislike` e l'`Undo`.
Attenzione a due trappole trovate scrivendo i casi: le sessioni girano in
parallelo, quindi ogni caso vuole il suo bersaglio; e odiare un proprio
post non consegna a nessuno, perché il destinatario di un `Dislike` è
l'autore.

## Ramo `feature/instance-reputation` — specifiche pronte, codice no

Il ramo è allineato a master (merge `8fa9bf6`) e il suo codice compila
sul layout nuovo senza modifiche. Le specifiche in
`doc/instance-reputation.md` sono state riscritte:

- la zona `discard` diventa **tarpit**: niente viene buttato, viene
  consegnato in ritardo, in entrambe le direzioni. Filosofia dichiarata:
  "ne parliamo domani". Il ritardo usa `due_us`, che lo spool ha già,
  quindi `tarpit/<minuto>/` ha la stessa forma di `waiting`;
- il traffico di servizio non viene mai ritardato (accept/reject di
  follow, delete, undo): solo i contenuti;
- **niente ban e niente rifiuto**: il peggio che capita a un'istanza è
  una settimana di ritardo, che è il tetto della curva, raggiunto quando
  la quota di 💩 tocca 0.95 su un asse conosciuto. Un rifiuto totale
  congelerebbe il punteggio, perché nessuno può votare ciò che non vede,
  e la condanna diventerebbe eterna per costruzione. Consegnando con una
  settimana di ritardo la misura resta viva, chi si ripulisce risale sui
  fatti, e una provocazione vecchia di sette giorni non cattura più
  nessuno.

Restano da implementare il bayesiano e il tarpit.

## Da fare, nell'ordine deciso

1. Il dispatcher deve accorgersi di essere lui offline e sospendere il
   conteggio dei tentativi: oggi un down della linea brucia i tentativi
   di tutte le consegne contro peer che stanno benissimo.
2. Coda ispezionabile, l'equivalente di `mailq`: quanti in attesa, quando
   riparte il prossimo, quanti in terminal e perché. Oggi `stabbypossum
   queue` esegue la coda, non la mostra.
3. Rimettere in coda ciò che è finito in `terminal`, come `postsuper -r`,
   e solo dopo un avviso **aggregato** per finestra. Mai una notifica per
   messaggio: durante un down sarebbe un muro di avvisi identici.
