# Gallery: progetto

Stato: approvato il 31/12/2026.

Le voci segnate **(proposta)** sono scelte di chi scrive, approvate con il resto.

## Perché

Rivedere, come ricordo, le fotografie incontrate nel Fediverso. La Gallery di
littleFedi mostra ogni post con un'immagine, e ci finiscono anche quelle che
accompagnano un articolo. Qui ci sono solo foto scelte a mano.

Riesce se: aprendola fra qualche mese ci sono solo foto volute, e si ritrovano.

Fallisce se: ci entra qualcosa da solo, o se conserva ciò che l'autore ha tolto.

## Cosa si vede

**Sui post con immagini**, subito sotto le foto, un pulsante **Add to gallery**;
se la foto è già scelta, **Remove from gallery**. **(proposta: lì, e non tra i
pulsanti del post, che sul telefono sono già al completo)**

- C'è ovunque compaia un post, anche in Admirations: scorrendo i like già messi
  si scelgono le prime foto.
- È privato: non parte nessun messaggio e l'autore non ne sa nulla.

**La pagina Gallery**, nel menu More accanto ad Admirations:

    Gallery
    11 photos

    December 2026 ------------------------------------
    [   foto   ] [foto] [     foto     ] [  foto  ]
    [  foto  ] [ foto ] [      foto      ]

    November 2026 ------------------------------------
    [   foto   ] [foto] [   foto   ] [   foto   ]

                       [ More ]

- Foto intere, mai ritagliate, in righe della stessa altezza.
- Divise per mese di **pubblicazione** del post, le più recenti in cima.
  **(proposta: scegliendo oggi foto dai like di mesi fa, ognuna va nel suo mese
  invece di finire tutte in quello di oggi)**
- Un clic apre la foto grande con autore, data, testo, collegamento al post e
  Remove from gallery. Frecce, anche da tastiera, per passare alla precedente e
  alla successiva. **(proposta: le frecce)**
- Il visore delle foto nelle timeline resta com'è.
- Sul telefono valgono le stesse righe, con meno foto ciascuna.
- Testi in inglese, come il resto dell'interfaccia. Va bene in tutte le skin.

## Rispetto dell'autore

- Nessuna copia delle immagini sul nostro server: si mostrano da dove l'autore
  le tiene, come nelle timeline.
- Se l'autore cancella il post, sparisce dalla Gallery.
- Se lo modifica, si vede la versione nuova; senza più immagini, non compare.
- La pagina la vede solo l'utente che ha scelto.

## Casi particolari

- **Più immagini in un post**: si sceglie il post e compaiono tutte, vicine.
  **(proposta; tra i like con immagini sono 22 post su 349)**
- **Video e audio**: esclusi; un post con soli video non ha il pulsante.
  **(proposta)**
- **Foto sensibili**: coperte finché non si clicca, come nelle timeline.
- **Foto che non si carica più** (server chiuso, file tolto): resta un riquadro
  con la descrizione, l'autore e il modo di toglierla. **(proposta)**
- **Descrizione della foto**: letta dai lettori di schermo.
- **Autore bloccato**: come nei segnalibri.
- **Condivisioni**: si sceglie il post originale.
- **Gallery vuota**: una riga dice come si aggiunge una foto.

## Limiti accettati

- Se il server dell'autore chiude, la foto è persa.
- Se un server cancella un post senza avvisare, il post resta qui; la sua
  immagine di solito non si carica più.

## Regole da non violare

- La versione dei dati resta 2.7 e nessun file esistente cambia formato.
- Nessuna modifica alla federazione.
- Nulla che serva solo ad app esterne.
- La pulizia dopo 120 giorni non tocca i post scelti.

## Approcci

| | Come | Pro e contro |
|---|---|---|
| A | I segnalibri che hanno immagini | Poco lavoro; ci finiscono gli articoli salvati |
| **B, scelto** | Elenco a parte, solo scelte a mano | Solo foto volute; bisogna ricordarsi di scegliere |
| C | B più i post con certi hashtag, da soli | Si riempie da sé; rientrano foto non volute, servono esclusioni |

Misurato sulla Home il 31/12/2026: 5812 post con immagini, 53 con un hashtag
fotografico, 7 dei quali negli ultimi 30 giorni.

## Come (scelte di chi costruisce, correggibili)

- Un pacchetto nuovo per l'elenco; in `dasyure_mastoapi.adb` solo le rotte, sotto
  `/api/v1/dasyure/`, con accesso richiesto: aggiungi, togli, elenco a pagine.
- Nella cartella dell'utente, `gallery/` con un file piccolo per post: il suo id,
  la data di pubblicazione e quella della scelta. Non una copia del post, come
  fanno i segnalibri: così la Gallery non conserva niente di suo.
- Quando l'autore cancella, al posto del post il server tiene un segnaposto
  (`Tombstone`), e i salvataggi degli utenti non vengono toccati. L'elenco quindi
  salta i segnaposto e i post mancanti, e toglie la loro voce.
- Data di pubblicazione assente o nel futuro: vale quella della scelta.
- `gallery` va aggiunta dove il server elenca i riferimenti a un post, tutti in
  `dasyure_storage.adb`: `User_Cache_Reference_Exists_By_MD5` e
  `Probe_Legacy_User` (pulizia), `Delete_User_Copies` e `Delete_Timeline_Object`
  (eliminazione da questo server).
- Il post dato alla pagina dice se è nella Gallery e, quando si conoscono, le
  misure delle immagini: servono a disporre le righe prima che le foto arrivino.
  Tra le immagini dei like mancano in 52 casi su 396; allora il riquadro prende
  le proporzioni a foto caricata.

## Verifica

Ogni test si scrive prima del codice e si vede fallire.

- Aggiungere, togliere, aggiungere due volte; ordine e pagine; utenti separati;
  accesso negato a chi non è entrato.
- La pulizia non elimina un post scelto, e lo elimina una volta tolto.
- **L'autore cancella il post: non è più nella Gallery e la sua voce sparisce.**
- Il post eliminato da questo server sparisce anche dalla Gallery.
- Nel browser: pulsante solo sui post con immagini, mesi, foto non ritagliate,
  visore e tastiera, foto sensibile, foto che non si carica, telefono, tutte le
  skin.
- Tempo della pagina con 400 foto; se supera mezzo secondo se ne riparla prima
  di pubblicare.

## Fuori dal progetto

Gallery pubblica, copie delle foto, album, video. Gli hashtag potranno arrivare
dopo, solo come suggerimenti da confermare.
