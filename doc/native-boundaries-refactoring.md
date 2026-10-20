# Refactoring dei confini HTTP e JSON

## Piano operativo di riferimento — aggiornato il 13 settembre 2026

Questo è il riferimento unico per avanzamento e prossimi passi. L'ordine
seguente sostituisce il precedente piano P0–P8; le note tecniche e gli esiti
storici più sotto non cambiano questo ordine.

### Regola di esecuzione autonoma richiesta dall'utente

Continuare il lavoro senza attendere conferme intermedie o un altro «procedi».
Gli aggiornamenti di stato sono informativi: non sospendono l'esecuzione.
Completare il refactoring, i test richiesti e le correzioni; dopo tutti i
gate superati eseguire commit e push senza chiedere ulteriore autorizzazione.
Non dichiarare concluso un gate che non è stato eseguito o è fallito.
Fermarsi solo per un vero impedimento che richiede una decisione dell'utente
o autorità aggiuntiva, spiegando il punto concreto. Preservare modifiche
preesistenti e dati di produzione. Riportare ETA e risultati verificati.

Precisazione sugli smoke: migrare nel testbook VJM e rimuovere da Python
solo i test interamente HTTP (richiesta e verifica della risposta).
I controlli filesystem/spool/migrazione/CLI restano; nei casi misti non
eliminare le verifiche su disco. Non eliminare copertura per ridurre il conto.

**Punto corrente: JSON/Jansson, server MHD e client curl integrati; build release completa senza AWS/GNATCOLL passata.**
Lo scream test indipendente compila e linka l'intera applicazione senza i
search path AWS/GNATCOLL; nessun loro simbolo nel binario risultante.
Anche `alr build --release` è passato (80,52 s), dopo la rimozione delle
dipendenze dal manifest e dal lockfile. Restano verifiche di compatibilità,
SPARK, smoke completo e gate federativo a quattro istanze: non è ancora
un via libera al push.

1. **Finire JSON e rimuovere GNATCOLL. IN CORSO**
   - [x] Helper unico Stabbypossum_JSON su Jansson, primitive e wrapper.
   - [x] Passaggio meccanico su tipi/importazioni e chiamate principali.
   - [x] Test mirati dell'helper, inclusi proprietà delle copie e memoria.
   - [x] Controllo semantico dei chiamanti e rimozione helper locali duplicati.
   - [ ] Verificare mutabilità, aggiornamenti dei figli nel padre, tipi degli
     array e accessori stretti dei documenti persistenti.
   - [ ] Verificare compatibilità dei dati e dipendenze transitive residue.
   - Uscita: chiamanti JSON compilati e test pertinenti passati, nessuna
     dipendenza GNATCOLL residua; eventuali vincoli AWS esplicitamente aperti,
     non mascherati come fase conclusa.
2. **Sostituire il server AWS con libmicrohttpd. IN CORSO**
   - [x] Richieste, header/body/upload, dispatch e risposte attraverso helper.
   - [x] Integrare il main, UI/API, autenticazione e lifecycle MHD.
   - [x] Bind esplicito 0.0.0.0, shutdown SIGTERM, 16 worker Ada.
   - [x] Test C2S con login, navigazione, creazione/modifica/cancellazione.
   - [x] Test paralleli S2S negativi su inbox condivisa e personale e GET attore.
   - [x] Firma S2S valida accettata dall'inbox e caricamento/rilettura media via API.
   - [ ] Completare audit pre-body, risposte grandi/streaming, compatibilità
     configurazione e project/Docker definitivi. Nessuna dichiarazione di
     completamento del server basata soltanto sui test negativi.
   - Uscita: endpoint e lifecycle funzionanti con MHD. Preservare la migrazione
     timeline in background, senza reintrodurre il blocco dell'ascolto HTTP.
3. **Sostituire il client AWS con libcurl. IN CORSO**
   - GET/HEAD/POST e streaming integrati tramite un unico helper curl.
   - [x] Header di richiesta tramite Stabbypossum_HTTP_Fields, senza duplicare
     validazione né ricostruire le firme; build e test policy locali passati.
   - [x] Restituzione degli header tramite lo stesso helper: blocco finale dopo
     risposte intermedie, duplicati preservati, parsing atomico e limite 64 KiB.
     Compilazione e test locali (CR/LF, NUL, header malformati) passati.
   - [x] Ingresso IPv6 nell'helper con indirizzo numerico fissato, delegando
     la policy all'esistente helper SPARK IP; nessuna seconda implementazione
     del trasporto. Test di rifiuto loopback/ULA passati senza rete.
   - [ ] Header/firme, streaming, IPv6, limiti e controlli di rete necessari.
     Restano TLS reale, IPv6 raggiungibile e casi limite di disconnessione.
   - [x] Convertire S2S, feed e gli altri chiamanti client.
   - Streaming a buffer limitato con chiusura anticipata e cursore XML:
     VJM 400 richieste parallele, zero assertion fallite, 0,550 s.
     Include il parser RSS su titolo UTF-8 e primo elemento seguito da
     262 KiB di contenuto. Ripetizione sotto Valgrind: 400 assertion passate
     in 4,903 s, shutdown SIGTERM con exit 0, nessun errore di memoria o
     leak definito/indiretto riportato. Non copre TLS né IPv6 raggiungibile.
   - Test HTTP client reale aggiunto: `client_integration.gpr` e
     `tests/native_http_client.jmx`. VJM invoca un gateway MHD che usa curl
     verso un secondo listener locale: 240 richieste, zero assertion fallite,
     0,467 s; ripetizione sotto Valgrind 240 richieste, 2,126 s, exit 0,
     nessun errore/leak definito o indiretto riportato. GET/raw target,
     POST binario, HEAD, firma invariata, header duplicati, overflow,
     timeout, redirect non seguito. Nessuna chiamata pubblica o produzione.
   - Rimossi i massimali sperimentali di 1 MiB sulla capacità del buffer
     e 120 s sul timeout: il chiamante mantiene il suo limite; zero timeout
     disabilita il deadline totale. Consentito Content-Type assente per GET.
   - Pacchetti apt curl aggiunti ai Dockerfile AMD64/ARM64 e builder;
     immagini non ancora ricostruite. Nessun chiamante applicativo AWS residuo.
   - Uscita: tutti i client usano l'helper curl, senza fallback AWS.
4. **Compilazione completa senza AWS e GNATCOLL. BUILD PASSATA, AUDIT IN CORSO**
   - [x] Build pulita e linking dell'intero eseguibile senza le due librerie
     nei project/search path e senza oggetti precedenti riutilizzati.
   - [ ] Verificare dipendenze transitive, link map, librerie e Dockerfile.
   - [x] Build release Alire, oltre al progetto scream indipendente.
   - Il binding ZLib fornito da AWS è stato sostituito da Native_GZip su
     libz. Round-trip binario di 65.536 byte e gzip vuoto verificati con
     gzip -t e confronto byte per byte. Corretto il troncamento al NUL
     rilevato dal test: il risultato usa una vista binaria, non C.Strings.
   - Uscita: scream test completo verde, non soltanto build isolate.
5. **Test completi e rilascio. DA FARE**
   - [ ] PRIMO smoke: profilo prestazionale OProfile + carico VJM parallelo,
     binario release con simboli, debug disattivato, dati/spool in tmpfs.
     Conservare hash binario, scenario, dimensione dataset, JTL, campioni,
     perdite e report per funzione. Confrontare a parità di carico e dati;
     i tempi imposti dal generatore non sono latenza del server. Analizzare
     e correggere le regressioni prima di proseguire con gli altri smoke.
     Un hotspot CPU da solo non dimostra un baco; le attese NFS richiedono
     una misura distinta. La prima baseline con due oggetti non certifica
     le prestazioni delle timeline di produzione. Integrare il gate nel
     runner, non soltanto nella procedura manuale.
   - [ ] Consolidare **tutti i test HTTP in un solo testbook VJM**:
     boundary, client, UI/C2S, upload, S2S, regressioni HTTP oggi in Python
     e federazione Stabbypossum/snac2/GtS/Honk. Un solo punto di esecuzione e
     un report complessivo; frammenti sorgente modulari sono ammessi.
     Conservare le assertion e una mappa vecchio scenario → nuovo scenario.
     Login/create/edit/delete e altre dipendenze rimangono ordinate nella
     stessa sessione; scenari indipendenti girano in parallelo con utenti
     e dati isolati. Python prepara fixture e verifica effetti su disco,
     ma non deve essere un secondo generatore di richieste HTTP.
     Non eliminare i vecchi scenari prima di averne verificato la copertura.
     Stato: `smoketest/testbook.py` raccoglie sette frammenti nativi
     (55 sampler, 88 ResponseAssertion); non include ancora gli scenari
     Python né il gate a quattro. Consolidamento non ancora completo.
   - [ ] Prove SPARK, smoke completo e gate federativo a quattro istanze.
   - [ ] Correggere regressioni e verificare l'esatto albero da rilasciare.
   - [ ] Solo dopo tutti i test: commit e push.

**Ultimo risultato verificato (13 settembre):** due test degli envelope v2
compilati/linkati senza AWS/GNATCOLL e passati. Venti test JSON superano il
controllo semantico. Helper Base64 condiviso da envelope, cursori e firme:
vettori, padding invalido e 65.536 coppie binarie passano. Tutti gli usi di
AWS.Translator sono stati rimossi da src. Decode resta canonico per i dati
persistenti; Decode_Compatible normalizza la vecchia sintassi delle firme e
delega allo stesso decoder. Il test RSA compila/linka senza AWS/GNATCOLL e
passa anche sotto Valgrind, incluse varianti URL, senza padding e con rumore.
Corretto il contenimento delle eccezioni nell'API Verify per gli errori di
decodifica durante l'elaborazione dei buffer, verificato con "====".
Base64 e conversione byte/stringhe: GNATprove dimostra 140 controlli;
restano sei segnalazioni sui raise intenzionali, non una prova exception-free.
Tutti i controlli della conversione byte/stringhe risultano dimostrati.
Helper header HTTP: ownership, duplicati, CR/LF, limiti e sedici verifiche SPARK
passati. Adapter MHD loopback: 280 richieste, otto client VJM, sette casi
(target raw, UTF-8, 1024 byte esatti, oversize, eccezione applicativa, HEAD, NUL).
Attesi e osservati 200x200, 413x40, 500x40; nessuna assertion fallita nel JTL.
Il primo run aveva EOF sull'oversize, corretto prima dei run successivi.
Questo NON è il test della UI né il linking dell'applicazione completa.
Il run MHD con gate condiviso sotto Valgrind termina con exit 0, senza errori
di memoria o leak definiti/indiretti riportati. Il gate ora è condiviso con
l'adapter AWS temporaneo: la policy esistente non viene riscritta nel trasporto.
Richieste e risposte del prototipo MHD usano ora Stabbypossum_HTTP_Request e
Stabbypossum_HTTP_Response, senza record di trasporto duplicati. Test unitari
passati per copie indipendenti, target raw, body NUL, header duplicati,
cookie separati, redirect e aggiornamento header. Run VJM successivo con
entrambi gli helper: 280 richieste e zero assertion inattese; Valgrind exit 0.

VJM di test: sorgente https://github.com/xvlet/vjm,
commit a5b9ad9655140f731482ed3a8ab3778a22c427e4, compilato in
/tmp/stabbypossum-vjm.ccJJFj/vjm. Scenario persistente: tests/native_http_boundary.jmx.
Il client resta su AWS; il main del progetto di integrazione usa già MHD.

### Verifica integrazione del 13 settembre — server e concorrenza

Aggiornamento successivo:
- Upload JPEG via vera API e rilettura: 20 richieste in quattro sessioni,
  tutte le assertion passate (`media.jtl`). Scenario `native_http_media.jmx`
  parametrico: `jpeg_bytes` contiene i byte percent-encoded del JPEG fixture.
  Non usare FileToString di VJM per file binari: elimina i byte CR.
- `signed_inbox_fixture` firma usando l'helper S2S esistente e il solo account
  locale di test. Esporta header e payload, mai la chiave. Quattro POST concorrenti
  con body UTF-8 accettati 202 (`signed-accepted.jtl`). Prima assertion corretta
  da 200 a 202, che è lo stato previsto dal gestore ActivityPub esistente.
  Lo scenario parametrico `native_http_signed_inbox.jmx` richiede le proprietà
  prodotte dal fixture appena prima del test (date/digest/signature/payload).
  Questa è una prova positiva del confine HTTP/signature, non federazione completa
  fra attori remoti: il gate a quattro istanze resta fase 5.
- Due risposte binarie da 17.825.792 byte passate; nessun limite spurio a 16 MiB.
  Trasporto ancora buffered: ottimizzazione streaming separata, non dichiarata fatta.
- Project ordinario aggiornato per MHD/C e Dockerfile con pacchetti apt MHD.
  Build pulita Alire/Drone e immagini restano da verificare nella fase 4.
- Audit configurazione: TCP 0.0.0.0 testato; aggiunto il percorso socket Unix
  offerto da init. Selftest PASS: avvio/arresto, collisione fra listener e
  conservazione di un file preesistente allo stesso percorso. Il cleanup
  elimina solo il socket posseduto dal listener (tipo, device e inode).
  Questo test Unix verifica il ciclo di vita, non uno scambio HTTP sul socket.
- Fase 3 avviata nell'helper curl, ancora nessun chiamante client convertito.

- Build/link dell'intero main PASS con `src/native-boundaries/server_application.gpr`.
  Non è lo scream test: AWS client e relative dipendenze sono ancora presenti.
- `framing.jtl`: 400 richieste VJM parallele, 240x200, 40x400, 40x413,
  80x500 attesi, zero assertion inattese. Il fixture ora imposta Content-Length
  come la UI: MHD gestisce il framing senza rigettare quell'header applicativo.
- `application-c2s-domain.jtl`: 72 richieste, quattro sessioni, login/navigazione,
  POST, PUT, DELETE e lettura successiva 404; tutte le assertion passate.
  Il tentativo precedente con identità su IP loopback non era valido: lo spool
  rifiuta gli IRI con IP privato. Il fixture usa ora il nome già presente in
  /etc/hosts `xeno.localhost.localdomain`, dati sotto /dev/shm, nessuna modifica
  alla policy di sicurezza. VJM applica i due timer a tutti i sampler: questo
  scenario dura circa 2m24s per attese artificiali, non per latenza del server.
- Eliminati tre cicli duplicati di ricerca allegati in MastoAPI. Gli alias
  delegano a HTTP_Request e al solo Find in HTTP_Attachments. Test campi
  assenti, duplicati e Content-Id storico con parentesi angolari PASS.
- GNAT Stream_IO senza Form esplicito può rigettare aperture concorrenti dello
  stesso pathname. I due lettori FS ora usano shared=no (descrittori/cursori
  indipendenti; shared=yes condividerebbe lo stream). Test 16 task, 3.200 letture
  complete/prefisso PASS. Dopo la correzione nessun 404 spurio nei 100 GET attore
  del test S2S; il primo tentativo ne aveva uno su otto.
- `s2s-negative-fixed.jtl`: 400 richieste, 100x200 attore, 100x400 JSON malformato,
  200x401 firme assenti; tutte le assertion passate. NON prova ancora consegna
  S2S valida firmata né il gate federativo a quattro istanze.
- Rimosso il limite sperimentale di risposta 16 MiB; resta da verificare il
  percorso file grandi e ridurre le copie del body. Nessuna promessa di streaming.
- Nessun commit/push. Prossimo passo: upload applicativi e firma S2S positiva,
  quindi chiusura fase 2 e integrazione client curl. ETA globale ancora non
  attendibile; separare sempre durata del test in corso e fine refactoring.

**Regola degli aggiornamenti:** indicare fase/sottopunto, nuovo risultato
verificato, lavoro residuo e prossimo passo. L'ETA riguarda la conclusione
delle sostituzioni/refactoring (fasi 1–4), non il push. Al momento manca una
stima complessiva attendibile: non sostituirla con l'ETA di un singolo blocco
e non inventare percentuali. Aggiornare qui gli esiti, non creare altri piani.

### Verifica chiamanti del 12 settembre — sessione corrente

- 55 corpi Ada che usano Stabbypossum_JSON verificati con GCC GNAT 14 `-gnatc
  -gnat2022 -gnata`. 54 senza specifiche GNATCOLL; main verificato separatamente
  con le specifiche reali GNATCOLL.Refcount richieste da AWS.Server.
- Nessun linking completo eseguito in questa verifica. Le specifiche AWS reali
  sono ancora necessarie ai chiamanti HTTP, non sostituite con stub.
- Rimosse implementazioni duplicate degli accessori in storage, queue_common,
  UI, MastoAPI, proiezione stati, migrazione timeline, blog, gruppi, feed,
  autenticazione e delete evidence. Alias di compatibilità delegano all'helper.
- Centralizzati Append, Optional_Field, Optional_Object_Field, Array_Field,
  Set_Nullable_String e conversioni esplicite dei vecchi campi configurazione.
- Corretti parametri `in out` per emoji, destinatari, allegati, campi runtime
  dei post e stato di consegna; inizializzati esplicitamente gli array
  accumulatori (contatti, risultati, gruppi, alias, feed, attore, destinatari).
- Envelope selftest PASS (22 roundtrip più guardie e test dei nuovi accessori);
  boundary selftest PASS senza AWS/GNATCOLL; Valgrind envelope exit 0, nessun
  errore rilevato; verifica persistente local delivery su 3.000 elementi PASS.
- Rimangono test applicativi/integrazione e dipendenza HTTP prima di dichiarare
  eliminati AWS/GNATCOLL dall'eseguibile. Nessun commit/push in questa sessione.

## Note storiche di avanzamento (non checklist corrente)

Stato: inventario completato; P1 in corso con Jansson, client curl e lifecycle MHD.
Primo taglio applicativo: Stabbypossum_JSON è l'unica API JSON applicativa, con
valori posseduti dal backend Jansson; Stabbypossum_JSON_Boundary usa questa API.
Build/test indipendente del facade e boundary PASS. I chiamanti GNATCOLL
devono migrare al nuovo tipo: la build completa non è ancora ripristinata.
Serializzazione bounded e trasformazioni funzionali dei valori ora implementate
e testate (set/remove campo, append array, 8 task concorrenti). Costruttori e
iterazione oggetti implementati; Marshal_Object del boundary ActivityPub usa
ora il facade. Restano conversione chiamanti e trasporti AWS: cutover incompleto.
Convertiti anche Server_Config (incluso HTTP_Headers e overlay pubblico) ed
Email_Delivery: build/link isolati senza AWS/GNATCOLL e test configurazione su
tmpfs + email disabilitata PASS. Chiamanti queue/UI ancora da convertire.
Convertito parser WordPress; fixture WordPress/RSS senza traffico HTTP PASS.
Tentata compilazione del vero main tramite `application_cutover.gpr`, senza
AWS/GNATCOLL e con obj separati: FAIL sui riferimenti residui in main, spool,
envelope, storage, queue, emoji, HTTP/S2S. Gate ripetibile, non ancora verde.
Il gate `sh scripts/check_json_boundary.sh` deve diventare verde prima del merge:
vietati GNATCOLL.JSON e accessi al backend nativo fuori dall'helper unico.
Branch dedicata: `feature/native-boundaries`, worktree `stabbypossum-native-boundaries`.
`src/native-boundaries/README.md` registra build, test e limiti.
La fix urgente `4d769fc` è integrata da master: HTTP precede la migrazione
timeline in background. Preservare questo comportamento nel server MHD.
Nessun push di questa branch implica un rilascio approvato.
Parse/serialize bounded e preflight SPARK verificati; accesso e trasformazione
campi disponibili dietro il facade. Wrapper HTTP e integrazione runtime incompleti.
Base ispezionata: `db0747c3b88194f7a1d5553a2d02c9e00a8cc686`.
Questo documento è versionabile, non escluso da Git. Non autorizza un push:
ogni push avvia build e deployment in produzione.

## Obiettivo e limiti

Sostituire AWS con libcurl per il client e libmicrohttpd per il server;
sostituire GNATCOLL.JSON con Jansson (scelta confermata dall'utente al posto
di yyjson, per usare i pacchetti della distribuzione). Esporre solo operazioni effettivamente
necessarie, non binding completi o opzioni generiche delle librerie.

Byte esterni -> adapter C/Ada con limiti e proprietà esplicite -> tipi
controllati -> decisori SPARK -> effetti negli adapter. Riutilizzare i
decisori esistenti, senza duplicare autenticazione, FS, logging o policy.

Non cambiare identità federative, URL, schema persistente, semantica delle
code, visibilità, feature UI o configurazione debug. Nessuna nuova migrazione
dati dovrebbe essere necessaria: compatibilità dei byte persistenti da testare.
Non promettere vantaggi di memoria/velocità prima delle misure.

## Inventario riproducibile

Conteggi lessicali su `src`, non numero di dipendenze semantiche o call-site:

```sh
rg -l '\bAWS\.' src
rg -l '\bGNATCOLL\.JSON\b' src
rg -n 'AWS\.' src --glob '*.ads'
rg -o --no-filename '\bAWS\.[A-Za-z_]+(?:\.[A-Za-z_]+)?' src | sort | uniq -c
```

- 33 file con riferimenti AWS; 14 specifiche `.ads` ne espongono i tipi.
- 83 file citano GNATCOLL.JSON. Le unità separate possono usare tipi ereditati:
  questi conteggi non sostituiscono la verifica di compilazione.
- `AWS.Response.Data` ricorre 172 volte; `AWS.Status.Data` 119 volte.
  Cambiare soltanto start/stop del server non basta.

| Area | Punti di contatto | Lavoro richiesto |
| --- | --- | --- |
| Client | `src/activitypub/stabbypossum_s2s_http.ads/.adb` | Conservare API applicative; sostituire trasporto, timeout, header, streaming e verifica destinazione |
| Feed | `src/feeds/stabbypossum_feeds.adb` | Eliminare connessione AWS e `AWS.Client.XML.Input_Sources`; conservare lettura incrementale/XMLAda |
| Avvio server | `src/app/stabbypossum.adb` | Sostituire Config/Start/Wait/Shutdown; preservare barriera di startup dello spool |
| Dispatch | `src/http/stabbypossum_http.*`, `stabbypossum_http_strict.*`, `src/helpers/stabbypossum_http_in_boundary.*` | Request/response nostri, framing e limiti prima del dispatch |
| Endpoint | HTTP MastoAPI/OAuth/WebFinger, ActivityPub/Actor, UI | Sostituire Status/Response/Parameters/Attachments senza riscrivere policy |
| Sicurezza | `src/security/stabbypossum_auth.*`, `stabbypossum_request_auth.*`, `stabbypossum_rate_limit.*` | Convertire ingresso ai contratti propri; mantenere precedenze credenziali e inflight |
| Risposte | `src/http/stabbypossum_http_compression.*` | Conservare gzip, Vary, MIME, Content-Length, header di sicurezza e file response |
| Utilità AWS | `AWS.Translator`, `AWS.URL`, `AWS.Messages`, `AWS.Utils` | Inventariare operazioni specifiche e riutilizzare/estendere helper canonici; niente emulazione di AWS |
| JSON | `src/helpers/stabbypossum_json.*`, `stabbypossum_json_boundary.*` | Attualmente espongono GNATCOLL.JSON.JSON_Value: introdurre valore/documento posseduto da Stabbypossum |
| JSON persistente | Storage, local delivery, spool envelope/io/sanitizer/migration, proiezioni | Preservare null/assente, interi, UTF-8, ordine array, escape e compatibilità dei documenti già salvati |
| Build | `alire.toml`, `stabbypossum.gpr`, Dockerfile builder/runtime/smoke/SPARK | Dipendenze esplicite amd64/arm64, nessuna modifica manuale ai file generati Alire |

Le 14 specifiche AWS sono ActivityPub, Actor, S2S_HTTP, HTTP_In_Boundary,
HTTP, HTTP_Compression, HTTP_Strict, MastoAPI, OAuth, WebFinger, Auth,
Rate_Limit, Request_Auth e UI. Sono la checklist per chiudere il confine.

Due dipendenze nascoste da preservare:

- `AWS.Translator` compare anche in local delivery, envelope spool-v2,
  verifica RSA e feed: verificare compatibilità Base64 byte per byte.
- Il client S2S controlla già la destinazione della connessione reale contro
  SSRF/DNS rebinding. Un semplice resolve preliminare seguito da curl non è
  equivalente: validare e vincolare l'indirizzo prima di inviare dati.

## Contratti minimi da implementare

I nomi seguenti indicano responsabilità; prima di creare un package verificare
se può essere esteso l'helper canonico esistente.

### Client libcurl

- Operazioni iniziali: GET, HEAD, POST; body byte-esatto, header ordinati con
  duplicati preservati ove leciti, risultato HTTP distinto da errore trasporto.
- Risultati chiusi: successo trasporto, timeout, errore TLS/DNS/connessione,
  limite superato, destinazione proibita, errore interno. Un HTTP 403 non è
  automaticamente un errore di trasporto o un blocco reciproco.
- Body bounded oppure consumer streaming bounded per feed. Non bufferizzare
  tutto il feed per adattarlo al parser. Limiti anche sui byte decompressi.
- Timeout, cancellazione, dimensioni, protocolli HTTP/HTTPS espliciti.
- Redirect gestiti dal nostro confine: rivalidazione indirizzo, destinazione,
  metodo, credenziali e firma a ogni salto. Mai inoltrare Authorization o
  firma indiscriminatamente; nessun proxy ereditato dall'ambiente in silenzio.
- Certificati e hostname verificati; CA di test solo nella fixture.
- Firma sul payload definitivo; nessuna riserializzazione dopo la firma.
- Init/cleanup della libreria una volta per processo; handle posseduti,
  nessuna condivisione concorrente non protetta e nessuna cache senza limite.
- Non esporre `curl_easy_setopt`, variadiche, handle o puntatori C ai caller.
  Un piccolo shim C tipizzato può chiudere le ABI variadiche.

### Server libmicrohttpd

- Start/stop, request snapshot posseduto, risposta bytes/file/stream tramite
  FS canonico; non esportare callback o connection handle ai dispatcher.
- Catturare metodo e request-target necessari alle firme senza decodifiche
  distruttive; conservare header ripetuti e rilevare ambiguità di framing.
- Verificare sperimentalmente ciò che MHD rifiuta/normalizza prima dell'adapter:
  se manca un dato necessario a una garanzia di sicurezza, fermare il cutover.
- Limiti prima dell'allocazione di body/upload, consumo incrementale,
  disconnect/abort e cleanup; nessuna eccezione Ada deve attraversare callback C.
- Form URL-encoded e multipart: preservare decoder e policy di applicazione,
  file temporanei e cleanup tramite FS, nessuna fiducia implicita nei filename.
- Sessione valida su tutta la UI, OAuth, cookies, limiti C2S, readonly pubblico,
  media, MIME e gzip devono restare equivalenti.
- Stabilire proprietà e concorrenza delle richieste prima di scegliere il
  modello di polling: evitare callback Ada su thread C senza integrazione
  documentata/testata col runtime Ada. Nessun thread-per-client illimitato.

### JSON Jansson

- API nostra: parse bounded, kind, has/get, accesso scalari, iterazione
  oggetto/array, costruzione/mutazione necessaria ai caller, serializzazione.
- Inventariare i metodi GNATCOLL effettivi durante la conversione; non clonare
  la sua intera API. Nessun `json_t` o puntatore borrowed pubblico.
- Documento con ownership esplicita: viste non sopravvivono al documento;
  copie, mutazioni e finalizzazione hanno contratti testati. Preferire output
  posseduti o viste scoped, non reference counting improvvisato.
- Errori distinti: sintassi, UTF-8, profondità/nodi/dimensione, tipo,
  numero fuori range, memoria. Rifiutare trailing garbage e input non ammesso.
- Definire policy per chiavi duplicate: rifiuto per dati non fidati, non
  divergenza first-wins/last-wins tra verifica e uso. Verificare i dati legacy.
- Pool/allocator bounded anche durante parsing, non solo controllo dopo parse.
  Nessuna perdita del valore degli interi per conversione implicita in double.
- Usare `json_loadb` con lunghezza esplicita e `JSON_REJECT_DUPLICATES`;
  mantenere il controllo di fine input. Distinguere riferimenti owned, borrowed
  e consumati dalle operazioni `_new`; finalizzazione Ada coerente con incref/
  decref. I setter dell'allocator Jansson sono globali: non cambiarli per
  richiesta concorrente. Dimostrare nel prototipo un budget di allocazione
  applicabile senza introdurre race prima di dichiarare bounded il parser.
- Parsing, crypto e output non condividono una serializzazione implicita:
  la verifica delle firme usa sempre i byte ricevuti.

### SPARK

Provare predicati di limite senza overflow, classificazione totale degli esiti,
stati ownership/request, validazione header/method/framing, ammissibilità delle
destinazioni e transizioni di cleanup nel modello. Collegare ogni fatto esterno
alle precondizioni effettivamente controllate dall'adapter. Le prove del modello
non dimostrano da sole che il C rispetti memoria o lifecycle: test di fault,
sanitizer e controlli runtime completano il confine.

## Registrazione delle verifiche

Usare esclusivamente le cinque fasi del piano operativo in apertura.
Per ogni verifica registrare comando, esito, eventuale log e albero/binario
verificato. Non ripetere build costose se cambiano soltanto le fixture.
La build pulita deve controllare anche il codice staticamente linkato:
ldd da solo non basta. Non disinstallare la toolchain di sistema; escludere
le dipendenze dal progetto e dai percorsi del builder isolato.

## Un solo gate: Stabbypossum + snac2 + GoToSocial + Honk

Non due script sequenziali sotto un nome nuovo. Quattro software attivi nella
stessa fixture, un solo Stabbypossum e uno snac condivisi, setup/teardown una volta.
I proxy TLS sono infrastruttura, non ulteriori istanze federative.

Sorgenti da riutilizzare:

- `smoketest/triple_federation.py`: 256 attività, 156 chiamate C2S, lingua,
  mentions, audience canonica, Blog, SIGKILL/recovery dello spool e quarantena
  opaca causata da dieci fallimenti reali.
- `smoketest/honk_federation.py`: 48 attività, follow reciproci, risposte,
  Blog Create/Update, follower-only e controllo dei log.
- `gts_federation.py` e `long_federation.py`: client, immagini e setup comuni.

Procedura:

1. Estrarre scenari e fixture senza cambiare assertion. Scrivere la matrice
   scenario precedente -> funzione nuova -> peer/direzione -> criterio PASS.
2. Usare `four_federation.py` con un contesto esplicito per host, porte, UID,
   credenziali, percorsi e risorse; non riscrivere globali di altri moduli.
3. Quattro identità HTTPS risolvibili da tutti i container, CA di test fidata;
   porte disponibili e hostname configurabili (verificare quello Honk aggiunto
   dall'utente). Non toccare DNS/Traefik di produzione.
4. Dati/spool/tmp in tmpfs con budget dichiarato; riusare immagini cache.
   Nessuna ricompilazione del main per un cambiamento di orchestrazione.
5. Conservare inizialmente entrambi i carichi (256/156 e 48), senza ridurli
   per ottenere velocità. Condividere setup, non sopprimere copertura.
6. Isolare utenti/scenari distruttivi. Opaque/nuke e restart hanno reset tramite
   normale protocollo/UI o identità dedicate; nessuna scrittura diretta nei
   dati per far avanzare i test. Non lasciare GTS bloccato per scenari dopo.
7. Aggiungere fan-out dello stesso post Stabbypossum ai tre peer e verificare le
   risposte verso Stabbypossum; restano tutti i percorsi dei vecchi gate.
8. Report per scenario e peer, tempi setup/test/teardown, timeout espliciti,
   pulizia anche su failure. Non dichiarare green un run parzialmente fallito.
9. Eseguire il nuovo gate sul runtime attuale come baseline, poi su quello
   nuovo; aggiornare riferimenti operativi da due triple al gate quadruplo.

## Test mirati indispensabili prima del rilascio

### Passaggio meccanico esteso JSON (12 settembre, successivo al v1)

Eseguita conversione dei tipi/importazioni GNATCOLL.JSON in tutti i sorgenti
Ada sotto src, incluse le subunit delle code: unico tipo Value del facade,
enum e costruttori null/array. I due script in scripts/migrate_json_*.pl
preservano commenti, stringhe e caratteri Ada; il passaggio operazioni
limita le sostituzioni ai receiver dichiarati Value e ai casi non ambigui.
Convertiti Kind, Has_Field, Iterate, accesso a campi con nome letterale,
Set_Field con valore stringa letterale in assegnazione With_Field.

ATTENZIONE: assenza di importazioni GNATCOLL nel sorgente NON significa
compilazione completa. Restano Get/Set_Field/Append non convertiti, firme
Read/Write, funzioni locali duplicate e mutazioni da ricollegare al padre.
Il compile-check di local_delivery_state li segnala effettivamente,
comprese ambiguità delle sue funzioni String_Field/Natural_Field locali.
Non aggiungere metodi di compatibilità ai chiamanti: usare il facade.
Non eliminare un lettore stretto sostituendolo con un default permissivo
senza verificare le guardie del documento persistente.

La busta v2 è stata convertita e supera gcc -gnatc con le sole specifiche
AWS ancora necessarie per Base64 (il progetto AWS importa GNATCOLL
indirettamente). Non dichiarare il gate v2 eseguito: manca il test runtime.
Spool_Sanitizer supera gcc -gnatc senza AWS/GNATCOLL, usando Element,
String_Field, With_Field e Read del facade. Nessun cambiamento alla policy.
Boundary selftest e 22 roundtrip v1 passano; aggiunti test Write,
predicati di tipo, intero 64-bit massimo e default su campo assente.
Valgrind envelope_selftest termina con codice 0 e senza errori segnalati.
Il serialization buffer degli oggetti è ora centralizzato in JSON.Write,
riusato da JSON_Boundary.Marshal_Object, non duplicato in ogni chiamante.

Ordine concordato: finire JSON, poi server libmicrohttpd, infine libcurl.
Nessun push di questo passaggio intermedio, applicazione non compilabile.

### Wrapper Set_Field centralizzato

Su richiesta aggiunto Set_Field(in out Value, Name, Data), con overload
Value/String/Boolean/Integer/Long_Float, tutti delegati a With_Field/Create.
Gli interi a 64 bit possono essere passati tramite Create(Integer_64(...)):
non aggiungere overload numerici che rendano ambigue le chiamate con letterali.
Convertite 688 chiamate receiver.Set_Field e tre Set_Field_Long_Float.
Il passaggio elimina constant solo dalle dichiarazioni dei receiver modificati;
i parametri in, alias condivisi e aggiornamenti dei figli restano da verificare
nei chiamanti. Il conteggio zero della vecchia sintassi NON prova la semantica.
Test mirati PASS: overload, copia indipendente, aggiornamento figlio e reinserimento
nel padre, snapshot di se stesso senza ciclo, input UTF8 invalido lascia il padre
immutato. Boundary ed envelope selftest PASS; Valgrind envelope exit 0 senza
errori segnalati. Nessun test completo dell'applicazione o push effettuato.

### Get e Kind del facade

Aggiornamento Unset_Field: aggiunto wrapper in out delegato a Without_Field.
Tutte le 11 chiamate applicative ora sono qualificate Stabbypossum_JSON.Unset_Field
(la vecchia tabella ne contava 5 perché escludeva quelle senza prefisso).
Resi modificabili Obj della migrazione storage, Message_To_Send e Prepared.
Test PASS e Valgrind senza errori: rimozione presente/assente/ripetuta,
oggetto vuoto, nome vuoto, copie indipendenti, figlio reinserito nel padre,
Wrong_Type senza modifiche su un valore null. Non è il gate dell'applicazione.

Aggiunti overload Get delegati a Field/Element/As_*, senza duplicare parser
o logica C. Supportati String, Unbounded_String, Boolean, Integer,
Long_Integer, Long_Long_Integer, Float, Get_Long_Float, campo e indice.
Get(Value) che restituisce Value controlla Array_Value (vecchia estrazione
array); non è una conversione universale. Get(Value, Name) restituisce un
Value generico: i chiamanti che prima dichiaravano JSON_Array devono ancora
verificare esplicitamente il tipo, ora che array e oggetto condividono Value.
Get di scalare non fa coercizioni/default: Wrong_Type o Constraint_Error.
Kind era già un rename del backend, nessuna seconda implementazione aggiunta.
Convertiti receiver.Get, accessi concatenati e Kind dei risultati JSON;
non toccati AWS.Parameters.Get, keystore Wallet.Get o campi Kind dei record.
Restano da compilare/revisionare i chiamanti: i vecchi helper locali omonimi,
Read/Write legacy e mutazioni sono ancora lavoro aperto.

Selftest facade/envelope PASS, incluso UTF8/NUL, tutti i tipi Kind,
array e campo mancante, intero massimo/overflow, tipi errati, indice fuori
limite e proprietà del figlio dopo rilascio del padre. Valgrind exit 0,
nessun errore segnalato. L'intera applicazione NON è ancora compilabile.

Avanzamento aggiuntivo: busta spool v1 (`Stabbypossum_Spool_Envelope`)
convertita al solo helper `Stabbypossum_JSON`; serializzazione tramite
`Stabbypossum_JSON_Boundary.Marshal_Object`, senza parser locali né modifiche
alle regole SPARK di scope, tipo, autenticazione e rimozione segreti.
Il progetto isolato `src/native-boundaries/envelope.gpr` compila e linka
senza AWS/GNATCOLL; selftest passa 22 combinazioni valide scope/tipo e
guardie per input non verificato, schema, duplicati, mismatch e segreti.
Non equivale al completamento dello spool v2: il child `.V2` e i suoi
chiamanti sono ancora da convertire. Lo scream test dell'applicazione
intera rimane intenzionalmente fallito finché questi riferimenti esistono.
Il fallback Object_Field usa ora Create_Object, senza riparsare `{}`.

- HTTP: binari con NUL, body vuoto, header duplicati, CRLF injection,
  CL/TE ambiguo, chunked, HEAD, 204/304, redirect, disconnect, slow client,
  timeout, callback abort, risposta compressa e decompressione oltre budget.
- Client: DNS rebinding, IP privati/IPv6, TLS errato, redirect cross-host,
  nessuna fuga di credenziali, body firmato identico sul filo.
- JSON: malformati, UTF-8 invalido, escape/NUL, duplicati, profondità estrema,
  interi ai limiti, memoria insufficiente, molte parse/free, viste invalide.
- Compatibilità: C2S owner edit/delete, login e navigazione, upload,
  readonly pubblico, feed streaming, firme Cavage/RFC9421 e multipart.
- Persistenza: documenti legacy leggibili e nuovi documenti compatibili;
  riavvio/SIGKILL senza perdita o resurrezione, errori file tramite FS.

## Dipendenze e decisioni da chiudere in P1

Nell'ambiente ispezionato libcurl è disponibile via pkg-config (8.5.0).
libmicrohttpd-dev è disponibile in apt ma non installato. La scelta JSON è
Jansson: `libjansson-dev` è disponibile in apt (candidato locale 2.14-2build2),
con dipendenza runtime `libjansson4`. Installare gli header nei builder e la
libreria runtime nelle immagini finali, per amd64 e arm64. Registrare le
versioni effettive e verificare API/licenza; non vendorizzare yyjson.
Nessuna dipendenza scaricata o installata da P0.

Misurare separatamente eseguibile, librerie residenti, RSS a riposo/sotto carico,
picco durante parsing, throughput/latenza e tempi di build. Linking dinamico
piccolo non implica automaticamente meno memoria. Non è requisito un binding
statico né compilare libcurl con tutti i protocolli: esporre e abilitare solo
HTTP/HTTPS nel nostro percorso.

Riferimenti API da ricontrollare contro le versioni selezionate:
[libcurl easy](https://curl.se/libcurl/c/libcurl-easy.html),
[libmicrohttpd](https://www.gnu.org/software/libmicrohttpd/manual/libmicrohttpd.html),
[Jansson](https://jansson.readthedocs.io/en/latest/apiref.html).
