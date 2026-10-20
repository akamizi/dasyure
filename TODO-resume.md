# Ripresa — refactoring nativo e smoke VJM

Pausa richiesta dall'utente per limiti settimanali. Nessun commit/push eseguito.
Worktree: `/home/loweel/Documents/gitio/ada/stabbypossum-native-boundaries`.
Branch: `feature/native-boundaries`. NON usare il worktree `stabbypossum`, che
è su `feature/local-delivery` e contiene modifiche differenti.
Piano principale: `doc/native-boundaries-refactoring.md`.

## Requisito definitivo

- Un solo testbook VJM per gli smoke interamente HTTP: richieste e verifica
  delle risposte. Rimuovere i corrispondenti test Python SOLO dopo verifica
  della copertura e dell'esecuzione.
- Conservare smoke Python filesystem, spool, migrazione, CLI e verifiche
  miste su disco. NON eliminare l'intero runner Python.
- Sequenze dipendenti ordinate; scenari indipendenti paralleli e isolati.
- Primo gate prestazionale OProfile/VJM; dati e spool dei test in tmpfs.
- Un solo gate federativo a quattro: Stabbypossum + snac2 + GtS + Honk,
  conservando la copertura dei due vecchi gate tripli.
- Dopo tutti i test superati: commit e push già autorizzati, senza ulteriori
  conferme. Alla ripresa continuare autonomamente, con aggiornamenti ed ETA.

## Stato verificato e lavoro aperto

### Nuovo requisito: costanti globali centralizzate

- [ ] Definire tutte le costanti globali condivise in un solo file di codice;
  usare sempre e soltanto quelle nei chiamanti, senza copie o numeri letterali
  equivalenti dispersi. Le costanti davvero locali restano locali.
- [ ] Includere limiti JSON, HTTP, spool e filesystem. Per Ada/C usare una
  sola fonte autorevole, con binding o generazione dell'altro linguaggio,
  non due definizioni mantenute manualmente. Caso concreto da chiudere:
  JSON_Limits.Max_Input e XENO_JSON_MAX_INPUT in jansson_bridge.c.
- [ ] Verificare che la centralizzazione preservi le distinzioni tra capacità
  del backend e limiti per classe di ingresso; non uniformare limiti diversi.
- [ ] Aggiungere controllo contro nuove duplicazioni e verificare build/SPARK.

1. `smoketest/testbook.py`: compone sette frammenti nativi, 55 sampler e
   88 ResponseAssertion. Cinque unit test offline passati
   (`python3 -m unittest discover -s smoketest -p test_testbook.py -q`).
   Questi risultati NON equivalgono all'esecuzione del testbook completo.
2. Aggiunto `smoketest/http_cases.json`: primi cinque smoke response-only
   (health, landing, host-meta, errori WebFinger, redirect utenti), sette
   richieste e 31 assertion. Il compilatore le include nel book; l'opzione
   `--response-only` permette verificarle sulla fixture del vecchio runner.
   NON ancora eseguite in VJM. NON ancora rimosse le funzioni Python.
   Verificare regex/header/body vuoti e proprietà app_host/app_port/
   canonical_host. Non indebolire assertion per far passare i test.
3. Per completare la migrazione inventariare i restanti test HTTP puri
   in `smoketest/run.py` (427 funzioni test_* complessive prima della
   migrazione, moltissime NON HTTP). Integrare invocazione VJM e verifica
   JTL nel runner, fallire anche per assertion errate o risultati mancanti.
   Non avviare un VJM separato per ogni richiesta.
4. Build dei 18 componenti `application_tests.gpr` compilata/linkata.
   Prima esecuzione: activation, upgrade durability, publisher passati;
   phase-three falliva costruendo JSON troppo profondo. Adattato il test
   al rifiuto anticipato Resource_Limit dell'helper (senza aumentare limiti),
   ma va RIESEGUITO. Restanti componenti da eseguire.
5. Docker release: precedente link del binario principale corretto con
   -fPIC nei bridge C; poi falliva il link dei selftest per -lcrypto assente.
   Aggiunto -lcrypto a spool_v2_phase_three_tests.gpr. Docker release da
   rilanciare e verificare: NON dichiarato verde.
6. SPARK: Trim_OWS migliorato con invarianti. Accepts_GZip aveva check non
   provati, poi un errore sintattico nell'aspect della funzione espressione
   Trim. Corretto l'aspect; ultimo Docker SPARK avviato, esito da leggere.
7. Gate a quattro ancora da implementare/eseguire. Nessun smoke completo
   superato su questo albero; non fare push finché rimangono questi punti.

## Artefatti / comandi di ripresa

- VJM: `/tmp/stabbypossum-vjm.ccJJFj/vjm`; sorgente in `repo` sotto quel path.
- Log ultima prova SPARK:
  `/dev/shm/stabbypossum-smoke-final.y8lCn2/docker-spark-third.log`.
  Ultimo stato osservato: fase 2 flow analysis and proof, ancora in corso.
- Log componenti: stessa directory, `component-build-next.log`.
- Book nuovi casi generato: stessa directory, `response-book.jmx`.
- Fixture creata per nuovi casi: `/dev/shm/vjm-response-w52con30`,
  host `localhost:18883`. Processo test 347792 non più presente al controllo
  prima della pausa; verificare server.log prima di riutilizzare la fixture.
- Tmpfs e /tmp NON sono persistenti al riavvio: ricreare fixture se assenti.
- Generare: `python3 smoketest/testbook.py --response-only --output /dev/shm/response-book.jmx`.
- Riprovare SPARK: `docker build -f Dockerfile.spark -t stabbypossum:native-boundaries-spark .`.
- Riprovare release: `docker build -f Dockerfile.amd64 -t stabbypossum:native-boundaries-release .`.
- Build locale componenti richiede override di include/link Jansson/MHD e
  Magick locali; command precedente nel log di sessione. Il build Docker
  deve invece funzionare con le dipendenze dichiarate nei Dockerfile.

Non includere automaticamente tutti i file untracked nel commit: distinguere
nuovo codice intenzionale da cache Alire e artefatti locali. Preservare il
dirty worktree. Nessuna modifica ai dati/servizi di produzione in questa pausa.
