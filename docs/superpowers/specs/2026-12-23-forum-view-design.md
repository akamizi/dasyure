# Vista forum: progetto

Stato: approvato il 23/12/2026.

## Perché

Nella timeline le risposte arrivano sparse e non si riesce a seguire una
discussione. C'è anche la voglia di provare la novità vista in littleFedi.

Riesce se: dalla Home si vede quali discussioni hanno risposte nuove, e
aprendone una si arriva alla prima non letta.

## Cosa si vede

Un pulsante **Timeline | Forum** nella Home e nelle pagine degli hashtag. La
scelta è ricordata nel browser, come il tema.

    Discussions                     [ Timeline | Forum ]
    Recent activity grouped by conversation. [ New discussion ]
    ----------------------------------------------------
    (o) Qualcuno usa Ada per il web?              4 new
        @bob · 2 days ago     12 replies · @carol, 10 min ago
    ----------------------------------------------------
    (o) Foto dal lago
        @dave · 3 hours ago   no replies

- Una riga per discussione. Titolo: avviso di contenuto se c'è, altrimenti la
  prima riga del post iniziale, accorciata; se non c'è testo, "Image" o simili.
- In cima l'attività più recente. I post senza risposte restano nell'elenco.
- **New discussion**: nella Home porta al modulo già esistente. In un hashtag
  apre lo stesso modulo con `#hashtag` già scritto e visibilità Public.
- Testi in inglese, come il resto dell'interfaccia.

## Risposte nuove

- È nuova una risposta di altri non ancora mostrata aprendo la discussione.
- Aprire la pagina di un post segna come lette le risposte che mostra, da
  qualunque vista ci si arrivi. Scorrere la timeline non segna nulla.
- Le risposte nuove sono evidenziate e la pagina si porta sulla prima.
- Discussioni mai aperte: contano le risposte arrivate dopo il primo uso della
  vista forum, così il primo giorno non risulta tutto nuovo.

## Casi particolari

- **Post iniziale mancante**: la riga usa il post più vecchio che il server ha.
- **Bloccati, silenziati, post nascosti**: stesse regole di Home e
  conversazioni; le loro risposte non si contano.
- **Condivisioni**: il post condiviso compare come discussione, con chi lo ha
  condiviso.
- **Hashtag**: la sezione parte dai post con l'hashtag e conta anche le
  risposte che non lo ripetono.
- **Discussioni molto lunghe**: oltre 50 risposte si mostra "50+".
- **Pagine più vecchie**: una discussione già mostrata sopra non si ripete.

## Limiti accettati

- Una sezione contiene solo ciò che arriva a questo server.
- Una risposta che il server conosce ma che non è entrata nella Home viene
  contata, però non fa risalire da sola una discussione vecchia.

## Regole da non violare

- Nessuna modifica alla federazione né alla ricezione dei messaggi.
- Compatibile con stabbypossum: versione dei dati invariata (2.7), nessun file
  esistente cambiato. L'unico dato nuovo è un file per utente.
- La timeline attuale resta com'è, ed è la vista predefinita.
- Nulla che serva solo ad app esterne.

## Approcci

| | Come | Pro e contro |
|---|---|---|
| A | Raggruppa il browser | Poco lavoro sul server; conteggi e titoli spesso sbagliati |
| **B, scelto** | Raggruppa il server all'apertura | Usa i collegamenti esistenti; costa letture dal disco |
| C | Archivio sempre aggiornato | Più veloce; tocca la ricezione, va ricostruito |

## Come (scelte di chi costruisce, correggibili)

- Un pacchetto nuovo per il raggruppamento e uno per i segni di lettura; in
  `dasyure_mastoapi.adb` solo le rotte, per limitare i conflitti nei port.
- Le rotte stanno sotto `/api/v1/dasyure/`: elenco per la Home, elenco per un
  hashtag, "segna come lette". Richiedono l'accesso.
- Ogni pagina esamina al massimo 200 voci della timeline e dà fino a 20
  discussioni, con un collegamento alla pagina seguente.
- La risalita al primo post e la visita delle risposte hanno un limite e
  riconoscono i cicli.
- Segni di lettura in un file nuovo nella cartella dell'utente: per ogni
  discussione, impronte brevi delle risposte lette. Al massimo 500 discussioni;
  oltre, si tolgono quelle aperte meno di recente.
- Il calcolo puro (titolo, conteggi, ordine, limiti) in un helper SPARK, come
  negli altri moduli.

## Verifica

- Test unitari su raggruppamento, cicli, post iniziale mancante, bloccati e
  segni di lettura.
- Controllo nel browser: cambio vista, scelta ricordata, hashtag già scritto,
  salto alla prima risposta nuova, tutte le skin.
- Prova con un server vicino: arriva una risposta senza hashtag, la sezione la
  conta e la discussione risulta nuova.
- Tempo della pagina forum misurato accanto a quello della Home, a parità di
  dati; se supera mezzo secondo se ne riparla prima di pubblicare.

## Fuori dal progetto

Moderazione, sottosezioni, discussioni fissate, ricerca nel forum, avvisi per
singola discussione.
