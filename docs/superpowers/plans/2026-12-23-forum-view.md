# Vista forum: piano di lavoro

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Nella Home e nelle pagine degli hashtag, una vista con una riga per discussione che dice quali hanno risposte nuove e, aprendola, porta alla prima non letta.

**Architecture:** Quando si apre la vista il server legge le voci più recenti della timeline, risale al primo post di ognuna, conta le risposte che ha e le confronta con i segni di lettura dell'utente. Il raggruppamento non conosce HTTP: riceve da `dasyure_mastoapi` la regola "chi legge può vedere questo post" e una funzione che dà le voci successive. L'interfaccia disegna le righe e, quando si apre un post, comunica quali risposte ha mostrato.

**Tech Stack:** Ada 2022 e SPARK, `Dasyure_JSON`, `Dasyure_FS`, JavaScript senza librerie in `static/dasyure/ui.js`, Playwright per i controlli nel browser, `smoketest/smoke.py`.

**Spec:** `docs/superpowers/specs/2026-12-23-forum-view-design.md`

## Global Constraints

- Nessuna modifica alla federazione né alla ricezione dei messaggi.
- Versione dei dati invariata (2.7), nessun file esistente cambiato. L'unico dato nuovo è un file per utente: `user/<uid>/forum.json`.
- La timeline attuale resta com'è ed è la vista predefinita. Nulla che serva solo ad app esterne.
- Rotte sotto `/api/v1/dasyure/forum/`, tutte con accesso richiesto (`HTML_Unauthorized` senza).
- Limiti: 200 voci di timeline per pagina, 20 discussioni per pagina, 100 passi di risalita, 200 risposte visitate per discussione, "50+" oltre 50, 500 discussioni nei segni di lettura.
- Testi dell'interfaccia in inglese: `Timeline`, `Forum`, `Discussions`, `Recent activity grouped by conversation.`, `New discussion`, `N new`, `N replies`, `1 reply`, `no replies`.
- Ogni `*_XULF` ha un `Site => "xulf-<uuid>"` proprio, `File`, `Line`, `Required_Fields`. Oggetti condivisi a livello di pacchetto solo se elencati in `tests/shared_objects.allow`.
- Commit locali in stile Conventional Commits, senza trailer di attribuzione, su un ramo `forum-view` creato dopo il commit delle citazioni. Nessun push.

Comandi usati sotto, con `S=/tmp/claude-1000/s/600248540324/scratchpad`:

- **unit** `<nome>`: `J=4 bash $S/one.sh <nome>`; passa con `exit 0` e nessun `FAIL`.
- **spark**: `docker build -f Dockerfile.spark -t dasyure:spark-check .`; passa con exit 0 e nessun messaggio `medium` o `high`.
- **immagine**: `docker build -f Dockerfile.amd64 --build-arg DASYURE_BUILD=test-forum -t dasyure:forum .`

## Scelte fatte scrivendo il piano

- **Ordine:** quello della timeline, cioè la voce più recente di ogni discussione. Corrisponde a "attività più recente in cima" e una data falsa nel futuro non può tenere un post in cima.
- **Discussione:** è identificata dal post più in alto, fra quelli che chi legge può vedere, a cui si arriva risalendo. Un post di un bloccato si attraversa ma non si mostra, come nelle conversazioni.
- **Mai aperta:** è nuova una risposta pubblicata dopo il primo uso della vista. **Già aperta:** è nuova ogni risposta non ancora mostrata, anche se vecchia e arrivata tardi.
- **Doppioni fra pagine:** li scarta il browser, che sa cosa ha già disegnato.

## Review Focus

1. Una discussione tolta dai segni di lettura perché oltre le 500 non deve tornare tutta "nuova". → Task 2
2. Dopo aver scritto una "New discussion", la riga compare nell'elenco senza ricaricare la pagina. → Task 5
3. Una risposta a un post di una persona bloccata si legge nella pagina aperta: se è contata ma non mostrata resterebbe nuova per sempre. → Task 5
4. Due post che si rispondono a vicenda non bloccano né la vista né la pagina della conversazione. → Task 3 e 4
5. Se l'ultima pagina ha solo discussioni già viste, "More" non sembra rotto. → Task 5

---

### Task 1: Regole pure in SPARK

**Files:**
- Create: `spark/dasyure_forum_helpers.ads`, `spark/dasyure_forum_helpers.adb`
- Modify: `spark_helpers.gpr`, `application_tests.gpr`
- Test: `tests/dasyure_forum_helpers_selftest.adb`

**Interfaces:**
- Produces, nel pacchetto `Dasyure_Forum_Helpers` (`SPARK_Mode`, `Pure`):
  - `Max_Entries = 200`, `Page_Size = 20`, `Max_Climb = 100`, `Max_Walk = 200`, `Max_Shown_Replies = 50`, `Max_Discussions = 500`, `Max_Title = 120` (byte)
  - `type Media_Kind is (None, Image, Video, Audio, Poll)`
  - `function Title_Of (Warning, HTML : String; Media : Media_Kind) return String`
  - `function Is_New (By_Reader, Read, Opened : Boolean; Published, Since : Long_Long_Integer) return Boolean`
  - `function Next_Window (Found, Scanned : Natural) return Natural`

- [ ] **Step 1: Scrivere il test**

```ada
Check (Title_Of ("Spoiler", "<p>Text</p>", None) = "Spoiler", "warning first");
Check (Title_Of ("", "<p>First</p><p>Second</p>", None) = "First", "first line");
Check (Title_Of ("", "<p><br>  </p><p>A &amp; B</p>", None) = "A & B", "empty lines skipped");
Check (Title_Of ("", "", Image) = "Image", "no text, a picture");
Check (Title_Of ("", "", None) = "Post", "nothing at all");
--  200 "è", two bytes each: cut at 120 bytes, never inside a letter.
Check (Title_Of ("", Repeated_E_Grave (200), None) = Repeated_E_Grave (60) & "…", "long title");

Check (not Is_New (True,  False, True,  20, 10), "one's own reply is not new");
Check (not Is_New (False, True,  True,  20, 10), "a reply read is not new");
Check (Is_New     (False, False, True,   5, 10), "opened: a late old reply is new");
Check (Is_New     (False, False, False, 20, 10), "never opened: after the first use");
Check (not Is_New (False, False, False,  5, 10), "never opened: before the first use");
Check (not Is_New (False, False, False, 20,  0), "the forum was never used");

Check (Next_Window (0, 0) = 20,    "first window");
Check (Next_Window (15, 60) = 5,   "no more than the page still takes");
Check (Next_Window (3, 195) = 5,   "no more than 200 entries");
Check (Next_Window (20, 60) = 0,   "page full");
```

Le "…" e le "è" del sorgente vanno scritte come byte UTF-8, come fanno gli altri selftest.

- [ ] **Step 2:** **unit** `dasyure_forum_helpers_selftest`. Atteso: non compila, il pacchetto non esiste.
- [ ] **Step 3: Implementare.** La prima riga finisce al primo `<br` o `</p` dopo del testo; i tag si saltano; si traducono `&amp; &lt; &gt; &quot; &#39; &nbsp;`. `Title_Of` ha come postcondizione `Title_Of'Result'Length in 1 .. Max_Title + 3`. `Is_New` è falso quando `Since = 0`.
- [ ] **Step 4:** **unit** `dasyure_forum_helpers_selftest`, poi **spark**. Attesi: entrambi passano.
- [ ] **Step 5:** Commit `feat(forum): add the rules of the forum view`, con dentro anche progetto e piano.

---

### Task 2: Segni di lettura

**Files:**
- Create: `src/storage/dasyure_forum_marks.ads`, `src/storage/dasyure_forum_marks.adb`
- Modify: `application_tests.gpr`
- Test: `tests/dasyure_forum_marks_selftest.adb`

**Interfaces:**
- Consumes: `Max_Discussions`, `Max_Walk` dal Task 1.
- Produces, nel pacchetto `Dasyure_Forum_Marks`:
  - `type Marks is private;`
  - `package ID_Vectors is new Ada.Containers.Vectors (Positive, Unbounded_String);` con gli id ActivityPub completi
  - `function Load (Config : Server_Config; UID : String) return Marks`
  - `function Start (Config : Server_Config; UID : String; Now : Long_Long_Integer) return Marks`: come `Load`, ma al primo uso scrive `since = Now`
  - `procedure Mark (Config : Server_Config; UID, Root : String; Shown, Known : ID_Vectors.Vector; Now : Long_Long_Integer)`
  - `function Since (Item : Marks) return Long_Long_Integer` (0: vista mai usata)
  - `function Is_Opened (Item : Marks; Root : String) return Boolean`
  - `function Is_Read (Item : Marks; ID : String) return Boolean`

Formato: `{"since": n, "discussions": [{"root": "<16 hex>", "opened": n, "read": ["<16 hex>", …]}]}`; le impronte sono i primi 16 caratteri dell'MD5 dell'id.

- [ ] **Step 1: Scrivere il test**

```ada
Mark (Config, "alice", Root, Shown => +R1, Known => +R1, Now => 50);
Check (not Exists (Path), "nothing is written before the forum is used");

M := Start (Config, "alice", 100);
Check (Since (M) = 100 and then Since (Start (Config, "alice", 200)) = 100, "first use kept");

Mark (Config, "alice", Root, Shown => R1 & R2, Known => R1 & R2 & R3, Now => 110);
M := Load (Config, "alice");
Check (Is_Opened (M, Root) and then not Is_Opened (M, Other), "opened");
Check (Is_Read (M, R1) and then Is_Read (M, R2) and then not Is_Read (M, R3), "read");

--  A second opening adds; what the discussion no longer has is dropped.
Mark (Config, "alice", Root, Shown => +R3, Known => R2 & R3, Now => 120);
M := Load (Config, "alice");
Check (Is_Read (M, R2) and then Is_Read (M, R3) and then not Is_Read (M, R1), "merged and pruned");

--  Review Focus 1.  500 more, opened at 1001 .. 1500: Root goes, and
--  Since moves to when it was last opened.
Check (not Is_Opened (M, Root) and then Is_Opened (M, Discussion (500)), "oldest dropped");
Check (Since (M) = 120, "what was read before does not come back as new");

--  A damaged file reads as never used and is replaced by the next Start.
Write (Path, "{""since"":");
Check (Since (Load (Config, "alice")) = 0, "damaged file");
Check (Since (Start (Config, "alice", 2000)) = 2000, "damaged file replaced");
```

- [ ] **Step 2:** **unit** `dasyure_forum_marks_selftest`. Atteso: non compila.
- [ ] **Step 3: Implementare.** Lettura, modifica e scrittura dentro `Dasyure_FS.Acquire (Path)` / `Release (Path)`; scrittura con `Write_Durable_Exact_Storage_File_Under`, come `Dasyure_Quotes.Save`. `Mark` salva `(già letti ∪ Shown) ∩ Known`, non fa nulla se `Since = 0`, e quando toglie una discussione porta `since` a `max (since, opened di quella tolta)`. `Is_Read` guarda i segni di tutte le discussioni, così se arriva il post iniziale mancante e la discussione cambia radice le risposte lette restano lette.
- [ ] **Step 4:** **unit** `dasyure_forum_marks_selftest`. Atteso: passa.
- [ ] **Step 5:** Commit `feat(forum): keep which replies were read`.

---

### Task 3: Raggruppamento

**Files:**
- Create: `src/http/dasyure_forum.ads`, `src/http/dasyure_forum.adb`
- Modify: `application_tests.gpr`
- Test: `tests/dasyure_forum_selftest.adb`

**Interfaces:**
- Consumes: Task 1 e 2 per intero; `Dasyure_Storage.Get_Object`, `Object_Children`; `Dasyure_Queue_Common.Parse_ISO_UTC`.
- Produces, nel pacchetto `Dasyure_Forum`:

```ada
type Entry_Item is record
   URI        : Unbounded_String;  --  the post, or the post boosted
   Boosted_By : Unbounded_String;  --  the booster's actor, "" for none
end record;
package Entry_Vectors is new Ada.Containers.Vectors (Positive, Entry_Item);

type Discussion is record
   Lead       : Unbounded_String;            --  id of the post on the row
   Boosted_By : Unbounded_String;
   Replies    : Natural := 0;                --  at most Max_Shown_Replies
   More       : Boolean := False;            --  there are more: "50+"
   New_Count  : Natural := 0;                --  same limit
   Last_Reply : Unbounded_String;            --  "" when there is none
end record;
package Discussion_Vectors is new Ada.Containers.Vectors (Positive, Discussion);

type Visibility is not null access function (Object : Dasyure_JSON.Value) return Boolean;

function Lead_Of (Config : Server_Config; ID : String; Shown : Visibility) return String;
function Replies_Of (Config : Server_Config; Lead : String; Shown : Visibility)
  return Dasyure_Forum_Marks.ID_Vectors.Vector;
function Is_New_Reply (Config : Server_Config; Reader, Lead, ID : String;
                       Marks : Dasyure_Forum_Marks.Marks) return Boolean;
procedure Collect
  (Config : Server_Config; Reader : String; Marks : Dasyure_Forum_Marks.Marks;
   Shown  : Visibility;
   Next   : not null access procedure
     (Limit : Positive; Entries : out Entry_Vectors.Vector; More : out Boolean);
   Items    : out Discussion_Vectors.Vector;
   Has_More : out Boolean);
```

`Reader` è l'id dell'attore di chi legge. `Lead_Of` dà "" quando nessun post della catena è visibile.

- [ ] **Step 1: Scrivere il test** su un archivio temporaneo, con post salvati tramite `Dasyure_Storage`. Un controllo per ciascun caso:

| Caso | Atteso |
|---|---|
| radice A, risposte B (ad A) e C (a B); voci C, B, A | una discussione, `Lead = A`, `Replies = 2`, `Last_Reply = C` |
| post D senza risposte, voce più recente di C | due discussioni, D prima di A, `Replies = 0`, `Last_Reply = ""` |
| E risponde a un post che il server non ha | `Lead = E` |
| F e G si rispondono a vicenda | `Collect` finisce, una sola discussione, `Lead` è F o G |
| B non visibile (bloccato) | `Lead = A`, `Replies = 1` (solo C) |
| A non visibile, voce C | `Lead = B` |
| nessun post della catena visibile | nessuna riga |
| voce con `Boosted_By` | la riga lo riporta |
| 51 risposte | `Replies = 50`, `More = True` |
| 50 risposte | `Replies = 50`, `More = False` |
| B letta, C no, discussione aperta | `New_Count = 1` |
| C scritta da `Reader` | non conta in `New_Count` |
| una risposta datata 2099 | non è `Last_Reply` se ce n'è un'altra |
| 25 post separati | 20 righe, `Has_More = True`; la chiamata seguente dà le altre 5, `Has_More = False` |
| 300 voci della stessa discussione | una riga, 200 voci chieste in tutto, `Has_More = True` |

- [ ] **Step 2:** **unit** `dasyure_forum_selftest`. Atteso: non compila.
- [ ] **Step 3: Implementare.** `Collect` chiama `Next` con `Next_Window (Found, Scanned)` finché è 0 o `More` è falso: così una pagina non supera mai 20 righe e il cursore resta esatto. `Lead_Of` risale anche oltre i post non visibili, ricorda l'ultimo visibile e si ferma su un id già visto, su un post che manca o dopo `Max_Climb`. `Replies_Of` visita in ampiezza, passa attraverso i post non visibili senza contarli, salta gli id già visti, al massimo `Max_Walk`.
- [ ] **Step 4:** **unit** `dasyure_forum_selftest`. Atteso: passa.
- [ ] **Step 5:** Commit `feat(forum): group the timeline by discussion`.

---

### Task 4: Rotte, e cicli nella conversazione

**Files:**
- Modify: `src/http/dasyure_mastoapi.adb` (rotte GET accanto a `/api/v1/dasyure/groups/followed`, ~9864; POST accanto a `/api/v1/markers`, ~10432; `Status_Context`, 3612; `Language_Excluded`, 4341)
- Test: `smoketest/smoke.py`, funzione `forum (xeno, stub, token)` e opzione `--only-forum`

**Interfaces:**
- Consumes: Task 2 e 3.
- Produces:
  - `GET /api/v1/dasyure/forum/home` e `GET /api/v1/dasyure/forum/tag/<tag>`, parametro `cursor`; pagina seguente nell'intestazione `Link`, `rel="next"`. Risposta, un elenco di:

```json
{"id": "<id del post>", "title": "…", "account": {}, "emojis": [], "created_at": "…",
 "boosted_by": null, "replies_count": 12, "replies_more": false, "new_count": 4,
 "last_account": {}, "last_at": "…"}
```

  `account`, `boosted_by` e `last_account` sono Account completi; `boosted_by`, `last_account` e `last_at` sono `null` se non ci sono.
  - `POST /api/v1/dasyure/forum/read`, corpo `{"id": "<post aperto>", "shown": ["<id>", …]}`. Risposta `{"new": ["<id>", …]}`: quali di `shown` erano nuove prima di segnarle.

- [ ] **Step 1: Scrivere la prova `forum`** con il server vicino di `PeerStub`, sul modello di `quote_consent`:
  1. senza accesso, le tre rotte rispondono 401;
  2. `GET home` una prima volta (segna il primo uso); un attore seguito pubblica un post con `#forumtag`;
  3. un secondo attore risponde **senza** hashtag: la riga in `forum/tag/forumtag` ha `replies_count == 1` e `new_count == 1`, `last_account` è chi ha risposto; in `forum/home` la stessa riga c'è una volta sola;
  4. `POST read` con quella risposta la restituisce in `new`; ripetuto restituisce `[]`; poi `new_count == 0`;
  5. bloccato chi ha risposto, `replies_count == 0`;
  6. con 25 post, la prima pagina ha 20 righe e un `Link`; seguendolo si arriva alla fine;
  7. `cursor=xxx` dà 400;
  8. due post che si rispondono a vicenda: `GET /api/v1/statuses/<id>/context` risponde entro 5 secondi (Review Focus 4).
- [ ] **Step 2:** **immagine**, poi `XENO_IMAGE=dasyure:forum python3 smoketest/smoke.py --no-operf --only-forum`. Atteso: fallisce al punto 1, le rotte non esistono.
- [ ] **Step 3: Rotte.** `Shown` è `May_Read` e non `Is_Blocked`, `Is_Silenced`, `Is_Hidden`, `Is_Instance_Blocked`. Per la Home le voci vengono da `Dasyure_Local_Delivery.Read_Window` con lo stesso cursore cifrato di `Materialized_Timeline_Response`; `Language_Excluded` esce da quella funzione e diventa del corpo del pacchetto, con `Only` e `Reader_Actor` come parametri, perché le due viste seguano la stessa regola. Per l'hashtag vengono da `Timeline_Index_Path`, con gli stessi controlli di `Timeline` (`Is_Public`, `Is_From_Private_Local_User`, `Is_Timeline_Status_Type`), e il cursore è l'MD5 dell'ultima voce esaminata. I campi della riga si prendono da `Status (Config, Object, UID)`; il titolo da `Title_Of`. Le GET usano `Start`, la POST `Load`, `Lead_Of`, `Replies_Of` e poi `Mark`.
- [ ] **Step 4: Cicli in `Status_Context`.** La risalita e `Add_Descendants` oggi non riconoscono un ciclo: un insieme di id già visti, comune alle due.
- [ ] **Step 5:** Ripetere lo Step 2. Atteso: `PASS forum-only`.
- [ ] **Step 6:** Commit `fix(threads): stop at a reply cycle` per lo Step 4, poi `feat(forum): serve the discussions of Home and of a hashtag`.

---

### Task 5: Interfaccia

**Files:**
- Modify: `static/dasyure/ui.js` (`composeBox` 1474, `timelinePage` 1763, `statusPage` 2051, scelta della vista 2776), `static/dasyure/ui.css`
- Test: `scripts/check_forum.mjs`

**Interfaces:**
- Consumes: le rotte del Task 4; `responseLink`, `moreButton`, `accountAvatar`, `emojiFragment`, `formatDate`, `goToComposer`, `emptyState`, `errorState`.
- Produces: `forumOrTimeline(timelinePath, forumPath, options)`, `forumPage(path, { tag })`, `composeBox({ text = "", visibility = "" } = {})`; chiave `dasyure-view` in `localStorage`, valore `forum` o assente; evento `xeno:posted` su `document` dopo una pubblicazione; classi `xeno-view-switch`, `xeno-forum`, `xeno-forum-row`, `xeno-forum-new`, `xeno-reply-new`.

- [ ] **Step 1: Scrivere `scripts/check_forum.mjs`** sul modello di `check_quotes.mjs`, con un controllo per punto:
  1. senza scelta salvata la Home chiede `/api/v1/timelines/home` e non il forum;
  2. un clic su `Forum` mostra le righe; ricaricando la pagina il forum resta; un clic su `Timeline` torna indietro e ricaricando resta;
  3. con `localStorage` che dà errore il pulsante funziona lo stesso;
  4. la riga mostra titolo, `4 new`, `12 replies`, `50+ replies`, `1 reply`, `no replies`; un titolo `<img onerror>` compare come testo;
  5. in un hashtag `New discussion` apre il modulo con `#tag ` e `public`; nella Home porta al modulo già presente;
  6. dopo la pubblicazione la riga nuova compare (Review Focus 2);
  7. una seconda pagina che ripete una discussione non la ridisegna; se è fatta solo di ripetizioni ne viene chiesta un'altra da sola, e "More" sparisce quando non ce ne sono (Review Focus 5);
  8. aprendo un post parte `forum/read` con gli id di tutti i post mostrati; quelli in `new` hanno `xeno-reply-new` e il primo è nella finestra;
  9. una risposta il cui genitore non è fra quelle ricevute viene mostrata e inclusa in `shown` (Review Focus 3);
  10. se `forum/read` risponde 500 la conversazione si legge lo stesso, senza avvisi;
  11. con larghezza 375 px nessuno scorrimento orizzontale.
- [ ] **Step 2:** Eseguirlo con `PLAYWRIGHT` e `CHROMIUM` (build 1260). Atteso: fallisce dal punto 2.
- [ ] **Step 3: Implementare.** Il pulsante è un gruppo di due `button` con `aria-pressed`, solo in Home e hashtag. L'elenco usa `xeno-forum` e non `xeno-feed`, perché `composeBox` inserisce il post nuovo in cima a `.xeno-feed`: qui invece `xeno:posted` ricarica l'elenco. Il controllo dei doppioni chiede al massimo 5 pagine di seguito. In `statusPage`, dopo `appendReplyTree`, le risposte non ancora disegnate si aggiungono in fondo a profondità 1. I colori usano le variabili già presenti in `theme.css`, senza valori fissi.
- [ ] **Step 4:** Rieseguire `check_forum.mjs`, poi `check_new_post`, `check_quotes`, `check_reply_mentions`, `check_viewer`, `check_theme_dom` e `sh scripts/check_skins.sh`. Atteso: tutti 0 errori.
- [ ] **Step 5:** Schermate della vista con ogni skin, chiara e scura, e guardarle: testo leggibile, "new" visibile, nessuna sovrapposizione.
- [ ] **Step 6:** Commit `feat(ui): add the forum view`.

---

### Task 6: Documenti, tempi e verifica completa

**Files:**
- Create: `doc/forum.md`
- Modify: `README.md` (una voce accanto a "Quotes by consent"), `smoketest/smoke.py` (`forum` anche nel giro completo)

- [ ] **Step 1:** `doc/forum.md`, in inglese: cosa mostra, cosa è "new", le tre rotte, il formato di `forum.json`, i limiti dei Global Constraints e i due "Limiti accettati" del progetto.
- [ ] **Step 2: Misurare i tempi.** Istanza `dasyure:forum` in rete Docker `--internal`; 20 richieste per rotta, mediana e massimo di `forum/home` accanto a `timelines/home?limit=20`. Usare la copia dei dati di produzione se c'è; `~/tmp/xenomorph` ora manca, quindi in alternativa generare 2.000 post in 300 discussioni e dirlo nel resoconto. **Se la mediana supera 0,5 s ci si ferma e se ne riparla.**
- [ ] **Step 3:** Suite unitaria completa (`docker build -f Dockerfile.amd64 --target unittests -t dasyure:port-unit .`), poi **spark**. Attesi: exit 0.
- [ ] **Step 4:** **immagine**, `bash scripts/image-smoke.sh dasyure:forum`, poi da solo lo smoke completo `XENO_IMAGE=dasyure:forum python3 smoketest/smoke.py`. Attesi: exit 0.
- [ ] **Step 5:** Compatibilità: `git diff master --stat` non tocca `src/activitypub/`, e la versione 2.7 dei dati è invariata.
- [ ] **Step 6:** Commit `docs(forum): describe the forum view`.
