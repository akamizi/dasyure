# Four states in memory

Status: built in 1.4.31.  ingress, validation, ready and local are queues
in memory with a journal; every other state is a folder, as before.  The
long-term plan is doc/spool-journal.md; this is the step that runs.

## The invariants

1. Every state has one worker thread, and only it takes messages out of
   its state.  A memory state's worker waits on its queue; nothing lists
   a memory state's folder while the server runs.
2. A transition is one act: one queue move and one journal line (memory),
   one rename (folders).  A stop at any instant leaves the message in
   exactly one state.
3. Between the workers of two states nothing is shared but a state's
   queue (a channel from its producers to its worker), the journal's
   hand-off (hand a line, wait for it to be durable) and atomic cells
   with one writer.  None is held across a filesystem call.
4. A blocked call blocks the state that made it.
5. Workers wait on their queue; they do not poll for work.
6. Every external wait is bounded and, when it runs out, said.
7. The queue is the state; the journal is read only at start-up.
8. Every queue is bounded; a full state refuses a place and the producer
   keeps the message, visibly.
9. Deliveries, retries, lanes: unchanged.

## The pieces

| piece | file |
|---|---|
| queues and their places | src/storage/dasyure_spool_queues.ad[sb] |
| the journal and its writer | src/storage/dasyure_spool_journal.ad[sb] |
| the moves, Take, start-up, legacy drain | src/storage/dasyure_spool_io-v2.adb (Memory_Move, Take, Start_Memory, Drain_Legacy) |
| the replay rule, proved | spark/dasyure_spool_memory_helpers.ad[sb] |
| gauges and watchdog | src/storage/dasyure_spool_gauges.ad[sb], dasyure_spool_watchdog.ad[sb] |
| test-only hangs | src/helpers/dasyure_fault_hang.ad[sb] |

A queue is Ada.Containers.Bounded_Synchronized_Queues behind
Dasyure_Spool_Queues; next to it is its place count.  A message
takes a place in a state before anything about it is written into that
state, and gives it back only once it has left; so putting a message into
a queue never waits, and a full state is known before anything is
promised.

The journal is spool/journal/segment-NNNNNNNNNN.log: JSON lines, one
writer task, group commit (the lines handed while the last batch was
written and fsynced go in the next write and fsync).  The writer counts,
per segment, the lines that are still some message's record (an enter,
move, checkpoint or gone line, until the message's next line); a segment
is removed when its count and every older segment's are zero.  It keeps
no table of messages.

## The crossings

Exactly one thread holds a message at every step: the worker of the
state it is in.

**folder -> memory** (tmp, tarpit, rate, scheduling, deferred-k, stalled
into a memory state), by the folder's worker:

1. a place in the target (waited for, one bounded wait at a time: the
   folder's worker stands on its file while the target is full);
2. hand `enter` (content, source file) and wait until it is durable;
3. remove the source file (until it is gone);
4. put the message into the target's queue.

A stop before 2 is durable: the message is in the folder.  After: it is
in memory, and the start-up removes the source file if it is still
there.  The file goes before the message is queued, so nothing
downstream can end it while its file is still there.

**memory -> memory**, by the source's worker: a place in the target; hand
`move` (with the content); put; give back the source's place.  Not
waited for: a stop before it is written leaves the message in the
source, and the job runs again, which every job allows.

**memory -> folder** (to tarpit, rate, scheduling, egress-k, deferred-k,
stalled, terminal), by the source's worker:

1. write the content as spool/journal/staging/<id>.json (no worker reads
   that directory);
2. hand `gone` (target file, staging file) and wait until it is durable;
3. rename the staging file into the target folder (until it is there);
4. hand `done`; give back the source's place.

A stop before 2 is durable: the message is in memory, and the start-up
removes the staging file.  After: it is in the folder; the start-up
renames the staging file in if it is still there.  A staging file no
`gone` line names is removed.  The staging file exists before the line is
written, so a written `gone` with no staging file means the rename was
done.

**A new content in the same state** (the sanitizer counts its attempt
before it parses): `rewrite` with the content, waited for; the replace
succeeds only once it is on the disk.

**A line refused.**  The writer writes a batch whole or not at all: a
write or fsync that fails is cut from the file (ftruncate and fsync), and
tried again; after three tries the batch is refused whole, and every
waiter on it learns that its line is not on the disk and never will be,
so its step did not happen: the source file stays, the staging file
goes, the place goes back, the job stays its worker's.  If the cut
itself cannot be made sure of, nothing is refused and nothing new is
taken: the batch stays, and the waiters keep waiting, each wait bounded
and said.  No ticket is ever marked durable past one not written.

**memory -> delivered**: `end`, no file.  If the stop comes first, the
job runs again.

**A legacy folder** of a memory state (what an earlier release left) is
drained by that state's worker at start, a batch of 64 at a time between
turns of work: each file a `checkpoint` line naming the file, one wait
for the batch, then each file removed and queued.

**Promised outside.**  Everything from outside -- an inbox, a client's
post -- is written into tmp, a folder, durably, before it is answered;
the journal is never on that path, so a hung journal never holds an HTTP
task.  A full spool shows in the inbox's admission count (tmp +
ingress + validation, from the gauges) and is answered as before.

## Start-up

Before any spool thread runs: read every segment, fold each message's
lines through Step (spark/dasyure_spool_memory_helpers.ads, which
applies a line only when V2_Transition_Allowed allows its move), settle
the cut crossings as above, then stream the live messages into one new
segment (`checkpoint` lines through a bounded 64 KiB handle, fsynced and
finished before the old segments are removed), queue the live messages,
and drop each replayed payload from the book as soon as its queue copy is
made.  Replay holds no full journal text and no full list of checkpoint
lines in memory.  Every spool thread waits for this: Spool_Starter runs
it, and on failure says so at ERROR and tries again every five seconds,
for as long as it takes.  The memory states are never served from their
folders instead.  The HTTP server does not wait: what comes in is
written, durable, into tmp, and waits there.

## Watching

Each worker writes its row of gauges (backlog, progress, operation),
atomic cells it alone writes.  The watchdog reads them every five
seconds and says `spool.watchdog state-stalled` at ERROR for a state
with a backlog and no progress for 60 s, naming the operation.

## Tests

- tests/dasyure_spool_memory_selftest.adb: the real writer and moves,
  legacy drain; a stop at each instruction of each crossing, then two
  starts; places, the watchdog's verdict, durability within a second.
- smoketest/smoke.py `stall_tests`: the server with four hangs armed
  (journal fsync, a lane's listing, a rename into a lane, a timeline
  write), traffic through every state during each.
- tools/shared_objects.pl with tests/shared_objects.allow: every
  package-level object, each with why it may be shared.

## Logical identities

A logical identity is the file logical/<id> of its partition, naming the
control that carries it, as before: written by the publisher before the
control is in tmp, so before it can be in memory.  It is taken for as
long as its message lives: a marker naming a control found in no folder
is a message in memory, and counts as taken.  It is removed when the
message ends, by the worker that ends it, after the end is on the disk:
an end into delivered waits for its `end` line, an end into terminal for
its `gone` line, an end in a folder is its rename.  A stop between the
end and the removal leaves a marker of a message that is gone: the
start-up, once the journal is read, removes every marker that names a
message neither in memory nor in a folder.  A stop before the end leaves
the message alive in the journal, and its marker with it.

## Where the spool is going (owner's decision, 2026-11-19)

Only `tarpit` and `rate` stay on the storage, as folders: they use it
well.  Everything else possible goes into memory (owner, same day):
`tmp` too (the HTTP handler's publication becomes a journal line it
waits durable for, before answering 202).  `terminal` stays a folder
too (owner: a crash must not lose what is kept to be looked at), kept 7
days or 1024 per partition, whichever is fewer.  A worker that
blocks its state on one message is bounded: a verifiable limit of how
many times one message can block a queue, kept in the journal and
proved in SPARK.  Their messages
wait on purpose, for hours or days, and need neither many I/O operations
nor low latency.  Every other state is to become a queue in memory with
its record in the journal, as ingress, validation, ready and local are
now.  Not built yet; each step gets its own spec, agreed first.

Durability, owner's decision (2026-11-19): like Redis.  The journal is
fsynced every 1024 lines or every 5 minutes, whichever comes first, and
no worker waits for it; a crash may lose the last minutes of moves and
messages, and that is accepted.  A clean stop (SIGTERM, a deploy) fsyncs
the journal before it exits, so a deploy loses nothing.  What stays
waited for is consistency, not durability: a move between a memory state
and a folder (tarpit, rate) keeps its crossing protocol, so after any
crash a message is in exactly one state.

What matters most (owner): after any stop, clean or not, the server
comes back up and its state is recoverable.  Each step is accepted only
with a test that kills the process with SIGKILL at random moments under
load, starts it again on that disk, and finds: the start-up finishes in
bounded time on a production-size spool, every message is in exactly one
state, and the spool moves again.

The rule behind it (owner): what is slow stays on the disk, and is kept
small; what is fast goes into memory.  Slow: tarpit, rate, terminal, and
by the same rule the timed waits, deferred-0..7 (retries minutes to hours
away) and scheduling (posts due later).  Fast: tmp, ingress, validation,
ready, local, egress-0..7.

## Roadmap, reset by the owner (2026-11-20)

The blocks of 2026-11-19 had one cause: the hourly purge ran as a job of
ready and held every delivery for 23 minutes; it now runs in a
maintenance task of its own (1.4.31+tanto).  With that gone, the plan is:

1. Watch the next purges: they must block nothing.
2. Move into memory the fast states still on the disk -- egress-0..7 and
   tmp -- and nothing slow (tarpit, rate, terminal, deferred-0..7 and
   scheduling stay folders).  Test well (SIGKILL under load with full
   queues included), publish.

The strike limit and the Redis-like fsync are dropped from the plan; the
journal keeps waiting for its lines as it does now.

## Egress and tmp in memory

Status: design, not built (2026-11-20).  To be reviewed before any code.
The next step of the roadmap above: the fast states left on the disk,
`tmp` and the eight lanes `egress-0` .. `egress-7`, become queues in
memory with their record in the journal, as ingress, validation, ready
and local are.  The slow states stay folders and do not change:
`tarpit`, `rate`, `terminal`, `deferred-0` .. `deferred-7`, `scheduling`,
`stalled`.  Durability stays as it runs: every batch of the journal is
fsynced, and every line a step depends on is waited for (the roadmap
reset dropped the Redis-like policy).

### What is added

| what | where |
|---|---|
| nine memory states: `tmp`, `egress-0` .. `egress-7` | `Memory_State` in dasyure_spool_queues.ads, `Is_Memory` in spark/dasyure_spool_memory_helpers.ads |
| one queue and one place count per new state: nine queue objects, nine place counts, each its own protected object | dasyure_spool_queues.adb |
| a second instance of the proved ring, for the smaller lanes (capacity is a generic parameter; the proof is the generic's) | dasyure_spool_queues.adb |
| one field of a queued message, `Settle_Pending`: a publication handed over before its line was known durable | `Message` in dasyure_spool_queues.ads |
| one journal line kind, `publish` | `Memory_Publish` beside `Memory_Move` in dasyure_spool_io-v2.adb; `Publish_Line` in the replay rule |
| one logical presence, "in flight" (a publication not yet durable), and its decision, answered "try again" | spark/dasyure_spool_helpers.ads |
| one atomic cell of the journal writer: when the batch it is writing began, 0 when idle | dasyure_spool_journal.adb |
| one count of the HTTP tasks waiting on the journal, with a fixed cap (below) | dasyure_spool_io-v2.adb |
| a batch publication for fan-out jobs: N lines handed, one wait | `Memory_Publish_Batch` in dasyure_spool_io-v2.adb |
| one flag set once at start: this process is the server, not a command-line tool | dasyure_spool_io-v2.adb |
| a test-only cap on a state's places, a test-only hold of a state's worker, and a test-only slowing of every journal fsync (`journal-fsync-slow`) | dasyure_fault_hang.ad[sb] |

Limits.  Owner's decision: 512 MiB of payloads for all thirteen memory
states together.  The split, and places to match it (a place is taken
only while its state's bytes are under the budget, so a state passes it
by at most one message):

| state | places | payload bytes | ring |
|---|---|---|---|
| tmp | 4,096 | 64 MiB | 4,096 |
| ingress | 4,096 | 64 MiB | 10,000 |
| validation | 4,096 | 64 MiB | 10,000 |
| ready | 8,192 | 128 MiB | 20,000 |
| local | 8,192 | 64 MiB | 20,000 |
| egress-k, each of 8 | 2,048 | 16 MiB | 2,048 |
| total | 45,056 | 512 MiB | |

The places follow the payloads each state holds: an inbound activity
is 2 to 20 KB (16 KB a place in tmp, ingress, validation), ready holds
jobs of every size (16 KB), local and the lanes hold copies, 8 KB a
place.  The worst case is 512 MiB plus one largest control per state.

The places are what admission counts; the ring is how many messages
the queue can hold, and is sized to the most any journal can hold, not
to the places.  This lowers the places of the four states already in
memory (ingress and validation from 10,000, ready and local from
20,000, each from 256 MiB), so a journal written by 1.4.31 may hold
more live messages in them than the new places -- never more than the
old limits, which were the only way in.  Their rings keep the old
limits: 10,000 for ingress and validation, 20,000 for ready and local.
tmp and the lanes are new states: no earlier journal holds them in
memory, and in this release no message enters them past their places,
so their rings are their places.  Four instances of the proved ring
(20,000, 10,000, 4,096, 2,048), allocated whole at about 72 bytes a
message: about 5.8 MB, what the one ring of 20,000 for four states
costs now.

At the replay, a state may get more live messages than its places: it
takes places past its limit (said at WARN with the count), every
message is queued, and the state refuses new places until it is back
under its limit.  Queueing cannot wait: the replay counts the live
messages of each state before it puts any, and a count above the
state's ring -- which no release can have written -- fails the start,
said at ERROR, before anything is queued, instead of an `Enqueue` that
would wait for ever on a full ring.  Today's `replay-over-capacity`
path, which leaves the extra messages out of their queue, goes: a
message the journal says is in a state is always in its queue.

The invariant: a state's ring is never smaller than the most places any
release has shipped for that state.  A change to the limits keeps it,
or ships a migration that brings an older journal under the new ring
before the replay queues it.  So a journal over a ring is a corrupt
journal, and test 18(b) guards only that case.

### What does not change

The transition table (`V2_Next_State`, `V2_Can_Leave`,
`V2_Transition_Allowed`) gains one reason and nothing else:
`V2_Lane_Full` (below).  No state and no other edge is added or
removed.  The lane of a message is still `V2_Lane_Of_Host`
(FNV-1a of the host, lower case, mod 8), chosen once when the message is
put at the door.  A lane worker still sends one message at a time, with
the same timeouts and the same answers: sent, a retry into its own
`deferred-k` with the same backoff and retry count, or terminal.
Broadcast stayed one try (it is gone since: a post goes only to its
readers, each delivery as any other).  Tarpit and rate are not touched.  The routing
decision of tmp (`Route_One`: untrusted to ingress, trusted to
validation, undecodable to terminal) is kept as it is; only where it
takes its message from changes.

### The crossings

Every crossing below is one of the four kinds above (folder -> memory,
memory -> memory, memory -> folder, memory -> final), done by
`Memory_Move` exactly as it is now, except the publication, which is
new.  Lines are shown as their kind, from -> to, reason.

**Into tmp: the publication (new).**  Today a producer -- an HTTP
handler (inbox, C2S), a job of ready, local or egress, the queue loop's
maintenance -- writes a file into tmp and is answered once it is durable.
In memory, by the producer's own thread:

1. the logical identity, if any, is reserved as today: the marker
   `logical/<id>` is created holding `pending <generation>`;
2. a queue id is reserved and the envelope encoded, as today;
3. a place in tmp.  An HTTP handler asks without waiting; an internal
   producer waits, one second at a time, at most 30 s.  Refused: the
   marker is let go, and the answer is "spool full"
   (`Admission_Global_Full`);
4. an HTTP handler then passes two gates, each answered at once with
   "spool unavailable" (429, Retry-After) and the place and the marker
   given back:
   - the journal writer's cell: a batch begun more than 1 s ago means
     the journal is stuck;
   - the count of HTTP tasks waiting on the journal: a protected object
     with no I/O inside (`Journal_Waiters`: `Try_Take (Granted)`, never
     waiting, and `Give_Back`), taken only if fewer than 4 hold it, and
     given back when the handler's wait ends, whatever its outcome
     (exceptions included: a controlled guard gives it back).  Its count
     is copied, inside its own operations, to an atomic cell the stats
     page reads.  The HTTP server is
     16 tasks (`Worker_Array`, 1 .. 16, in
     dasyure_http_service.ads), each serving one request at a time
     (`Connection_Limit => 1`); a quarter of them may wait on the
     journal, so twelve always serve everything else -- reads, logins,
     the admin, other inboxes -- whatever the journal does;
5. hand `publish tmp -> tmp PUBLISH` with the content (bounded: 0.5 s for
   HTTP, 5 s slices up to 30 s for an internal producer).  Not taken: the
   place and the marker go back, "spool unavailable";
6. wait until the line is settled, within the producer's budget (2 s for
   HTTP, the hand-off included; 30 s internal; in slices of 0.25 s):
   - **durable**: the marker is rewritten from `pending <generation>` to
     the queue id -- only if it still holds that pending text; a marker
     that is gone is not created again (see below) -- then the message
     is put into tmp's queue, the delivery receipt is noted (`Follow`,
     as `Publish_Typed` does now), and the producer is told "published"
     (HTTP: 202);
   - **refused**: never written, so never promised: the place and the
     marker go back, "spool unavailable" (HTTP: 429);
   - **budget run out, still pending**: the message is put into tmp's
     queue with `Settle_Pending` set -- from this instant it is the tmp
     worker's, which waits for the settlement itself -- and the producer
     is told "pending" (HTTP: 429 with Retry-After; an internal producer
     takes it as a transient failure of its job).

Until its line is durable a message is in no queue but in the hands of
the thread that publishes it, exactly as a worker holds the message it
took; a stop then loses it, and nobody was told it was taken.  After,
it is in tmp: in the journal, and in tmp's queue or in its publisher's
hands on the way there.

**Why 2 s, 1 s and 4.**  The writer commits in groups: a line handed
while a batch is being written goes into the next batch, so a line is
durable after at most two write+fsync rounds.  The repository holds no
measured fsync times of the journal on the production NFS: the
five-minute gauge line has carried `journal-fsync-ms` since 1.4.31, but
no log of it is kept here, and the owner's rule is to measure on this
machine, not to read production.  The values are therefore set from the
design and checked by the smoke, which prints the fsync times it sees:

- 1 s for a stuck batch: four times the 250 ms a write+fsync of one
  batch must stay under for the spool to keep its pace (the stall test
  holds every memory state under 10 s at p99, with a dozen journal
  waits on the way of a message); a batch older than that is a journal
  in trouble, not a slow one, and a new inbox request is not let in
  behind it.
- 2 s for the HTTP wait: two rounds at the 1 s mark.  A line that is
  not durable by then waits behind a stuck batch, and the handler gives
  its message to the tmp worker and answers 429.  It also stays well
  inside the 5 s past which the inbox already warns of a slow answer
  (`Slow_Inbox`), leaving room for the signature check in front of it.
- 4 waiting HTTP tasks, a quarter of the 16: with each holding at most
  2.5 s, the inbox goes on taking up to 1.6 deliveries a second through
  a journal that has stopped, and answering 429 at once beyond that,
  while twelve tasks serve the rest.

If the smoke's measured fsync p99 on this machine is above 250 ms, the
values are revisited with the owner before the code, not stretched to
fit.

**A batch publication for fan-out jobs.**  A job that publishes many
messages at once -- a post to every follower's inbox, one copy each --
would otherwise wait for each line in turn.  It publishes them in
batches of at most 64 instead, with the same protocol for each message
and one wait for the batch:

1. for each message, steps 1 to 3 (its marker `pending`, its id, its
   place); a refusal ends the batch there, and the messages not yet in
   it are left to the job's own failure path;
2. hand every line of the batch, in order, without waiting;
3. wait for the last line, within the internal budget.  Last settled
   means all settled: the writer settles tickets in order and what is
   settled only grows.  It does not mean all durable: a publication
   batch can be split across two batches of the writer, and the first
   be refused while the second is written.  So each line's own outcome
   is read (no wait: it is settled) and each message is finished as in
   6 by its own -- durable: marker rewritten, queued, receipt; refused:
   place and marker given back; still pending when the budget ran out:
   queued with `Settle_Pending`.

Nothing is shared between the messages of a batch but the wait; each is
in the publisher's hands until its own line is settled, as for one.
The order of the copies is the order of the lines and of the puts.
HTTP handlers publish one message and never use it.

The tmp worker, taking a message with `Settle_Pending`, settles it from
the outcome of its line: if the publisher already saw one (in a batch,
a line settled while the publisher was finishing the others), it hands
that outcome with the message and the tmp worker uses it; otherwise
the tmp worker asks the writer, its own bounded waits, each one that
runs out said, as `Await_Durable` does.  Durable, it rewrites the marker as in 6 and
notes the receipt, then routes the message as any other; refused, it
gives back the place, lets the marker go, says so at ERROR
(`publication-refused`), and the message is gone -- it was never on the
disk, and its producer was answered 429.  Either way only one thread
touches the marker: the publisher when it saw the line settle, the tmp
worker when it did not.

An assumption, stated: the writer remembers the refused batches as
ticket ranges, at most 4,096 (`Max_Refused_Ranges` in
dasyure_spool_journal.adb), dropping the oldest past that.  A
refused line asked about after its range was dropped would read as
durable.  The design relies on every refused line being asked about
while its range is kept: a publisher asks within its budget, and the
tmp worker asks when it takes the message; 4,096 refused batches
between the two would need the journal to refuse batches for as long
as tmp holds 4,096 messages behind a stopped worker.  Phase B checks
this bound, or makes a dropped range answer "unknown" (the message then
waits, said, rather than counted durable).

The marker carries the in-flight state.  `pending <generation of this
process>` now means "a publication of this identity is under way and not
yet durable", and a second publication of the same identity is answered
"try again" (HTTP: 429 with Retry-After) instead of "already present"
(202, today): a 202 for an identity whose first line could still be
refused would be a promise nobody keeps.  `pending <older generation>`
is a publication a stop cut before it was durable, and holds nothing,
as today.  The queue id in the marker means durable and alive, as
today; a marker naming a control found in no folder is a message in
memory, as today.

Why a marker that is gone is not created again: the end of a message
removes its marker (`Forget_Logical`, after its `end` or `gone` is
durable) when it holds the queue id or this generation's pending text.
If a message went through all its states and ended between its
publisher seeing it durable and rewriting the marker, a rewrite that
created the file would leave a marker naming a message that ended,
refusing its identity for ever.

What a stop leaves:

| stop | journal | marker | after the start |
|---|---|---|---|
| before 5 | nothing | `pending <old gen>` | nothing; the sender's retry is taken (the marker counts as absent) |
| after 5, line not durable | nothing (or a torn last line) | `pending <old gen>` | the same |
| line durable, marker not yet rewritten | `publish` | `pending <old gen>` | the message in tmp; a retry of the sender is taken again: one duplicate, which every job allows (see the owner's decisions) |
| marker rewritten | `publish` | queue id | the message in tmp; a retry is "already present" |

**Every publication has a logical identity** (owner's decision,
2026-11-20).  A 429 for a publication whose budget ran out does not
stop it: the tmp worker settles it and, durable, routes it.  So a retry
must find the first one, and only an identity can say so.

- **S2S inbox**: as today, from the verified key and the activity id
  (or the body's digest when there is no id).
- **C2S**: the Mastodon `Idempotency-Key` header, scoped to the
  account: `SHA-256 ("c2s-key" NUL uid NUL key)`.  Without the header,
  one derived from the request: `SHA-256 ("c2s-request" NUL uid NUL
  method NUL path NUL SHA-256 (body))`.  The identity is reserved at the
  start of the handler, before it writes anything (the status file
  included), not at the publication: a retry must not make a second
  status either.  A request whose identity is already present is
  answered as the first was: the marker of a C2S identity holds, next to
  the queue id, the id of what the first request made (the status id),
  and the handler answers with that status, as Mastodon does for a
  repeated key.  One in flight is answered 429 with Retry-After.
- **Internal publications**: an id from the job that makes them, as
  `Publish_Input_Child` already does: `SHA-256 (<kind> NUL <parent queue
  id> NUL <what makes this child one of a kind>)` -- the inbox for an
  output copy, the uid for an input child, the feed and the entry for
  an RSS import.  Phase B lists every publication without one today and
  gives it one; the publication API refuses an empty identity in server
  mode.

How long an identity lives.  Today a marker goes when its message
ends.  That stays for S2S identities and for internal ones, output
copies included: nobody waits on the other side to send them again, so
there is nothing to answer once the message has ended, and a fan-out of
2,000 copies leaves no 2,000 markers behind.  Only a C2S identity is
kept after its end, because a client may send its request again: the
end rewrites its marker to `done <queue id> <status id> <until>`
instead of removing it, with `until` = the end + 1 hour (Mastodon keeps
an `Idempotency-Key` for an hour); `Logical_Presence` reads a `done`
marker before its hour as present, after it as absent.  A derived C2S
identity lives the same hour: the same text posted twice by the same
account within the hour of the first one's end is one post, which is
what a client that resends means; owner to confirm.

Removing what expired, without reading the folder.  Before it rewrites
a C2S marker to `done`, the end writes an empty file named after the
identity into the hour it expires in, `logical-expiry/<YYYYMMDDTHH>/<id>`
of its partition; then the marker.  A stop between the two leaves an
expiry entry whose marker is still live, which the sweep skips (it
removes only a `done` marker past its hour); the other order cannot
happen, so every `done` marker has its entry.  If the entry cannot be
written, the end does not rewrite the marker to `done`: it removes the
marker, as an S2S end does (the identity is then not kept for its hour,
said at WARN), so no `done` marker is ever left without its entry.

The maintenance task sweeps: once an hour it lists the expiry hours
that are over, oldest first, and for each entry takes the marker away
the way a reservation takes a stale one, so that only one of the two
can have it:

1. read the marker; unless it is `done` and past its hour (gone, or
   taken again since), remove just the entry and go to the next.
   Otherwise rename it to a name no one else uses,
   `<id>.<generation>.sweep`, without replacing (the reservation renames
   to `<id>.<generation>.stale`; one rename of the same file wins, the
   other finds no source and goes its own way);
2. read the renamed file;
3. still `done` and past its hour: delete it;
4. anything else (a reservation took the identity again between the
   listing and the rename, and wrote `pending` or a queue id): rename it
   back to `<id>` without replacing.  If a marker is there already, a
   second reservation found the identity free in the instant it was
   aside and won; the one aside is not written over it: it is left
   aside, said at ERROR, and removed by the next sweep.  That instant
   -- one rename and one read -- can let one request in twice, which
   the owner's rule for duplicates covers;

then the entry, then the hour's folder once empty.  It runs in passes of at most one second of
work, a one-second pause between them, until no hour that is over is
left; it reads only expired entries, never `logical/` whole, and never
runs at start-up.  A marker past its hour is also replaced when its
identity is reserved again (the existing rename of a stale marker).  So
`logical/` holds the live messages' markers plus at most two hours of
C2S requests.

**Legacy tmp files** (what an earlier release left in `spool/*/tmp`,
answered 202 by it) are taken in by the tmp worker with `Drain_Legacy`,
64 at a time between turns of work: `checkpoint tmp -> tmp LEGACY` with
the content and the file, one wait for the batch, then each file
removed and queued.  Their markers already hold their queue ids.

**Before the spool has started.**  In the server process, a publication
made before `Start_Memory` has set the memory states active is refused
at once: "spool starting", HTTP 503 with Retry-After.  Writing a tmp
file instead, as now, would race the tmp worker's one listing of its
legacy folders: a file written after it would wait in the folder until
the next start.  A command-line tool (no server in its process) still
writes tmp files, as now; the server takes them in as legacy at its next
start, and the drain says at INFO how many it found.

**Out of tmp.**  By the tmp worker, through `Memory_Move` as it is:

| to | kind | reason |
|---|---|---|
| ingress | `move tmp -> ingress` | `V2_PUBLISH_UNTRUSTED` |
| validation | `move tmp -> validation` | `V2_PUBLISH_TRUSTED_READY`, `V2_PUBLISH_TRUSTED_SCHEDULED` |
| terminal | `gone tmp -> terminal` (staging, rename, `done`) | `V2_INVALID` |
| any other the table allows from tmp (scheduling, ready, egress-k, local) | `move` or `gone` by the same rule | as the table says |

A full ingress or validation holds the tmp worker on its message, one
bounded wait at a time, said (`target-full`), as every memory state does.

**Into a lane.**

| from | kind | reason |
|---|---|---|
| ready (and tmp, ingress) | `move ready -> egress-k` (memory -> memory; was memory -> folder) | `V2_DISPATCH_REMOTE`, lane from the host |
| scheduling | `enter scheduling -> egress-k`, source file removed after | `V2_DISPATCH_REMOTE` |
| deferred-k | `enter deferred-k -> egress-k`, source file removed after | `V2_DEFERRED_DUE` |
| a legacy file in `spool/*/egress-k` | `checkpoint egress-k -> egress-k LEGACY` | -- |

**A full lane blocks nothing** (owner's decision, 2026-11-20).  No
producer ever waits for a place in a lane: it asks without waiting
(`Reserve` with `Wait => 0.0`), and when the lane has none:

- ready, tmp, ingress (memory states): the message goes into that
  lane's `deferred-k` folder, due now, by the existing memory -> folder
  crossing -- staging file, `gone ready -> deferred-k V2_LANE_FULL`
  waited until durable, rename, `done` -- and the worker goes on with
  its next message;
- scheduling (a folder): the same move as a rename, `scheduling ->
  deferred-k V2_LANE_FULL`, due now;
- deferred-k itself: its worker leaves the output where it is and goes
  on (below).

`V2_LANE_FULL` is a new reason, not a retry: the delivery was not tried,
so the retry count, the backoff and the last error are not touched (the
envelope's due is set to now, nothing else), and the delivery receipt
is not moved to Retry (`Follow` is not called for this reason; the
receipt stays Sending).  Its lane is the lane of the destination's
host, chosen at this move exactly as `V2_DISPATCH_REMOTE` chooses it;
it is the waiting room of the lane the message would have entered.
Nothing is lost: the message is in one folder, by the crossing that
keeps it in one state across any stop.

The way back is the room's ordinary promotion, `enter deferred-k ->
egress-k V2_DEFERRED_DUE`, when the lane has room.  `deferred-k`'s
worker asks for a lane place without waiting too.  When there is none,
it passes over the outputs (the controls the lane would take; it
already decodes each envelope to tell outputs from work) and goes on
promoting the work items, which go to ready by `V2_DEFERRED_WORK_DUE`
and do not need the lane; then it sleeps until the next hour it holds
or until the lane has room again.  The lane's worker gives that signal:
when it gives back a place and its places fall to half the lane's limit
(1,024) after having been at the limit, it signals `deferred-k`'s
wake-up gate -- the existing gate of that folder (`Gates`,
`[spool-channel]`: its producers signal, its one worker waits), the
lane worker now being one of its producers.  The "was at the limit" is
the lane worker's own local variable.  So a full lane costs its room
one read of each due output per wake, and a wake is at most one per
drain of the lane to half.

Phase-B requirement: the pass over a full lane's outputs is one listing
of the room per pass.  The room's worker lists its due controls once,
walks the list in order, promotes the work items and the outputs the
lane has room for, and leaves the rest; it does not call `Claim` again
for each control and start from the oldest each time, which would read
the passed-over outputs again for every one promoted -- quadratic in
the outputs held.  A unit test counts the reads of one pass: each due
control read at most once.

A full lane therefore holds no thread: ready, tmp, ingress and
scheduling move the message to the room and go on; the room goes on
with its work items; the lane drains at the pace of its hosts.  Its
gauge shows its places at the limit, and `spool.memory lane-full` is
said at INFO, at most once a minute per lane with the count of messages
sent to the room since the last line.  The watchdog's stall rule does
not raise on `deferred-k` for outputs held while its lane is at the
limit and moving (its backlog counts only what it could move).

Order: a message that went to the room comes back behind what reached
the lane meanwhile -- arrival order at the door, which the owner chose
(below).

**Out of a lane**, by its worker:

| to | kind | reason | then |
|---|---|---|---|
| sent | `end egress-k -> sent`, waited until durable (was a rename into `sent/` and a delete by `Sent_Worker`) | `V2_DELIVERY_SENT` | the marker goes (`Forget_Logical`), then the receipt is noted Sent |
| deferred-k | `gone egress-k -> deferred-k`, staging file, rename, `done` | `V2_DELIVERY_TRANSIENT` | receipt Retry, as now (`Follow` in the memory -> folder branch) |
| terminal | `gone egress-k -> terminal`, staging file, rename, `done` | `V2_WORK_PERMANENT`, `V2_WORK_EXHAUSTED`, `V2_WORK_INVALID`, `V2_INVALID` | receipt Failed, as now |

`end` into sent is the same step as `end` into delivered: the receipt
for sent is written after the line is durable, by the lane worker, as
its own I/O after the transition, holding nothing of the spool's.  The
`sent/` folder gets no new file; `Sent_Worker` stays only to empty what
earlier releases left there.

A job taken and neither finished nor moved (an exception) goes back to
the end of its lane's queue on the place it holds (`Abandon`), as in
every memory state.

**The lane worker.**  `Egress_Worker (k)` becomes a memory worker:
`Run_Memory_Folder (egress-k)`, which drains the legacy folders of
`egress-k` a batch at a time and otherwise waits on `Take`.  The job is
`Process_Memory (egress-k)` -> `Process_Durable_Partition (Is_Taken)`,
the same delivery code the folder pass runs now.  One thread per lane,
one message at a time: one host's deliveries keep going one by one.

Order inside a lane.  A folder lane served the oldest queue id first,
across partitions; a queue serves in the order of arrival.  For
messages that reach the door in the order they were made -- every
message ready dispatches -- the two are the same.  They differ for a
retry coming back from `deferred-k`: today it goes ahead of what is
waiting in the lane (its id is older), in memory it goes behind it.
Per-host order is not a guarantee today either (a retry waits in
`deferred-k` while newer messages to the same host go out).  Owner's
decision (2026-11-20): arrival order; a retry, and a message that went
to the room because the lane was full, goes to the back.

**The old door.**  `Move_Old_Door_Into_Lanes` (at start-up, and every
hour in the queue loop) renames what a release before 1.4.27 left in the
one `egress` folder into the lanes' doors.  With the doors in memory, a
file renamed into `egress-k` after its worker listed its legacy folders
would wait for the next start; so the sweep puts both old folders into
`deferred-k`, due now (`Sweep_Into_Lanes` with `Waiting => True` for
`egress` too), and the room's own worker enters them into the lane.

### The journal lines, all of them

| kind | from -> to | written by | waited | what the replay makes of it |
|---|---|---|---|---|
| `publish` (new) | tmp -> tmp | the producer | yes, within its budget | in memory, tmp |
| `move` | memory -> memory | the source's worker | yes | in memory, the target |
| `enter` | folder -> memory | the folder's worker | yes, before the source file goes | in memory, the target; its source file removed if there |
| `checkpoint` | state -> state | start-up, legacy drains | yes (a batch) | in memory, that state |
| `rewrite` | state -> state | the state's worker | yes | in memory, the same state |
| `gone` | memory -> folder | the source's worker | yes, before the rename | leaving into the folder; its staging file renamed in if there |
| `done` | -- | the source's worker | no | absent |
| `end` | memory -> sent, delivered | the source's worker | yes | absent |

### Start-up

1. `Prepare`, as now, before HTTP: the layout, the old layouts' sweeps
   (the old door now into `deferred-k`), `Repair_Partition`.  It lists
   each partition's folders; the folders of memory states hold only
   what earlier releases left, so they are small.
2. The process says it is the server (the flag, set once).  HTTP starts;
   publications are answered 503 "spool starting" until step 4.
3. `Spool_Starter` runs `Start_Memory`, unchanged in shape: every
   segment read and folded through `Step`; the cut crossings settled
   (an `enter`'s source file removed, a `gone`'s staging file renamed
   into its folder, a staging file no `gone` names removed -- the
   staging directory holds at most one file per memory worker); the live
   messages written as one checkpoint segment; the old segments removed;
   every live message put into its queue -- now thirteen queues.
4. `Active` is set; the journal writer starts; the workers start: tmp,
   the slow folders, ingress, validation, then the queue worker, which
   starts ready, the eight lanes and local.  Each memory worker drains
   its legacy folders, a batch of 64 at a time between turns of work.

What the start costs: reading the journal (its live messages and the
lines of the last segments not yet dropped), writing one segment, and
one `unlink` for each live message whose last line is an `enter`
(bounded by the places of the memory states, and almost always an
ENOENT).  No step walks a folder per message: the legacy drains run in
their workers, after the start, and the markers are not swept.  On
failure the start says so at ERROR and tries again every five seconds,
as now; HTTP keeps answering 503 meanwhile.

### Upgrade from 1.4.31, and no way back

A 1.4.31 journal holds two kinds of line that name tmp or a lane as a
folder: `enter tmp -> ingress` (the message entered memory from a tmp
file) and `gone ready -> egress-k` (it left for a lane's folder through
a staging file).  The replay must keep both, or the first message is
lost (its tmp file was removed) and the second is in two states (ready
in memory, and its file in the lane).  So the rule reads `enter` and
`gone` by what they say, not by what the states are now:

- `enter` is allowed from any state the table allows the move from;
  the message is then in memory, in the target;
- `gone` is allowed into any state the table allows; the message is
  then leaving into that state's folder, even when the state is now a
  memory state: there the folder is its legacy folder, which the
  state's worker drains after the start (the staging file, if still
  there, is renamed into it first).

The running server never writes an `enter` from, or a `gone` into, a
memory state; only the replay meets them, from older journals.

The other way is not possible: a 1.4.31 replay refuses `publish`, and a
`checkpoint` or `move` into tmp or a lane, and those messages would be
lost.  Once this release has run, a rollback needs the journal emptied
first (an export to folders, not built) -- as with the timelines' store
in 1.3.1, there is no rollback past it.  Accepted by the owner.

### Shared objects added (tests/shared_objects.allow)

- `Tmp_Queue`, `Tmp_Places` -- `[spool-channel]` tmp: its producers (HTTP
  handlers, jobs, the queue loop) and its one worker; no I/O inside.
- the lanes' queues and place counts (eight named objects each, or one
  array of protected objects each) -- `[spool-channel]` one protected
  object per lane: the lane's producers (ready, tmp, ingress,
  scheduling, deferred-k) and its one worker.
- `Busy_Since_Cell` in dasyure_spool_journal.adb -- `[spool-atomic]`
  written by the writer task only.
- `Journal_Waiters` in dasyure_spool_io-v2.adb -- `[no-io]` the HTTP
  tasks waiting on the journal, at most 4: taken and given back by HTTP
  tasks only, never waited on, no I/O inside.
- `Journal_Waiters_Cell` -- `[spool-atomic]` written only inside
  `Journal_Waiters`' own operations; read by the stats page.
- `Server_Mode` in dasyure_spool_io-v2.adb -- `[spool-once]` set
  before HTTP starts, read only after.
- the cap and hold tables in dasyure_fault_hang.adb -- `[test-only]`.

The HTTP tasks become users of the journal's hand-off (`Hand_Off`,
`[spool-journal]`): they hand a line and wait for it, bounded.  The
allow file's header and invariant 3 above say who may: a producer of a
memory state publishing into it.  An HTTP task writes no gauge (a gauge
has one writer); what it waits for shows in the log and on the stats
page.

The wake-up gates (`Gates` in dasyure_spool_wakeup.adb,
`[spool-channel]`) are not new; the lane worker becomes one more
producer that signals its own room's gate, and its allow line says so.

### Watching

- Gauges: `G_Tmp` and `G_Egress_k` exist; their workers write them as
  memory workers do (backlog = places, progress per message, operation).
  The watchdog's stall rule applies unchanged.
- Stats page, "Spool in memory": rows for tmp and egress-0 .. egress-7
  (messages, queued, limit, bytes, doing, last progress), from the
  atomic cells, as for the four.
- The five-minute `spool.memory gauges` INFO line: `tmp`, `tmp-bytes`,
  `egress-k`, `egress-k-bytes` added.
- Publications: a refusal for a full tmp is said at WARN, at most once
  every ten seconds with the count since the last line; a stuck journal,
  a refused line and a budget run out at ERROR, rate-limited the same
  way.  The stats store (an existing `[no-io]` object) counts them for
  the page: "tmp full", "journal unavailable", "pending" answers since
  the start.
- The existing `activitypub.post slow-answer` WARN already names the
  spool's share of a slow inbox answer.

### What HTTP answers

| case | inbox (S2S) | C2S |
|---|---|---|
| published | 202 | as today |
| already present (marker holds a queue id) | 202 | as today |
| in flight (marker pending, this generation) | 429, Retry-After: 30 | 429, Retry-After: 30 |
| tmp full, or tmp + ingress + validation over the admission limit | 429, Retry-After: 30 | 429, Retry-After: 30 |
| journal stuck (batch older than 1 s), 4 HTTP tasks already waiting on it, line not taken, line refused | 429, Retry-After: 30 | 429, Retry-After: 30 |
| budget run out, message handed to tmp's worker | 429, Retry-After: 30 | 429, Retry-After: 30 |
| spool starting | 503, Retry-After: 30 | 503, Retry-After: 30 |

The longest an inbox request waits for the spool is the 2 s budget, the
0.5 s hand-off inside it, and at most 4 of the 16 HTTP tasks wait so at
any instant.

Owner's decision (2026-11-20): overload is 429 Too Many Requests with
Retry-After -- tmp full, the admission limit, the cap of waiting HTTP
tasks, a journal over its budget or its stuck threshold, a line not
taken or refused, a publication still in flight; 503 with Retry-After
only while the spool is starting, when the service is not there yet.
Today the inbox answers a full spool or an I/O failure 503 without
Retry-After (`Durable_Input_Response`), and a source over its share
429 with Retry-After: 60; the full spool and the journal's cases become
429 with Retry-After: 30, the source's share is left as it is.  C2S
answers the same codes.

A fan-out job hands its lines 64 at a time and waits for each batch
before the next, so an inbox line handed during a fan-out waits behind
at most 64 lines per fan-out under way, not behind the whole fan-out.

### Why nothing can wait for ever in a circle

The waits for a place that remain are those of tmp for ingress and
validation, ingress for validation, validation for ready, ready for
local, and a folder's worker entering a memory state (tarpit, rate,
scheduling, stalled and deferred-k entering ingress, validation, ready,
local).  None of them is for a lane: no thread ever waits for a lane's
place (above), so a lane, full or slow, is in no chain of waits, and
its hosts' pace holds only its own worker.  Each remaining wait is
unbounded and said, as now, and goes downstream: the order tmp,
ingress, validation, ready, local is never waited against, so no
circle closes -- except through one edge.

Publishing into tmp is the one edge that goes back
upstream: a job of ready, local or a lane publishes, and tmp's messages
go on to validation and ready.  If tmp were full and its worker waited
for a place in validation, validation's for ready, and ready's worker
waited for a place in tmp, none would move.  So the upstream edge is
bounded: an internal producer waits at most 30 s for tmp, and a refusal
is a transient failure of its job, which leaves its state for a folder
by the table's own reason -- ready by `V2_WORK_TRANSIENT` to
scheduling, local by `V2_LOCAL_STORAGE_UNAVAILABLE` to stalled, a lane
by `V2_DELIVERY_TRANSIENT` to deferred-k -- and gives its place back.
Never `Abandon` for this: that would keep the place in the full state.
Phase B lists every caller of the publication API with the thread it
runs on and checks each one's failure path.

### SPARK

In spark/dasyure_spool_memory_helpers.ads:

- `Is_Memory` adds `V2_Tmp` and `V2_Egress_State`.
- `Line_Kind` adds `Publish_Line`: allowed only when nothing about the
  message was read before (`Unseen`) and `From = To = V2_Tmp`; applied,
  the message is in memory, in tmp.  It is an entry, not a move: the
  table has no edge into tmp, and `Lemma_Only_Tmp_Is_Initial` already
  proves none can be added.
- `Enter_Line` drops `not Is_Memory (E.From)`; `Gone_Line` drops
  `not Is_Memory (E.To)`; `Well_Formed` accepts `Leaving` into any
  state.  (The upgrade above.)
- `In_State` is split in two, so the proof says what the start-up does
  with each: `In_Queue (S, Q)` -- `S.Where = In_Memory` and
  `S.State = Q`: the start-up puts the message into Q's queue -- and
  `In_Folder (S, Q)` -- `S.Where = Leaving` and `S.State = Q`: the
  message is a file in Q's folder (its staging file renamed in first),
  and the start-up queues nothing; when Q is a memory state, that folder
  is its legacy folder, which Q's worker drains.  Today's `In_State`
  counts both as "in Q" and cannot tell a queued message from a file.
- `Lemma_One_State` is restated on the two: for every slot, at most one
  `Q` with `In_Queue`, at most one with `In_Folder`, and never both an
  `In_Queue` and an `In_Folder` -- a message is in one queue, or one
  folder, or nowhere.
- Lemmas, new: a publish puts a message in tmp's queue and nowhere else
  (`In_Queue (Applied, V2_Tmp)`); no line but `publish` and
  `checkpoint` puts a message into tmp (from the table);
  `Lemma_Applied_Lines_Are_Allowed_Moves` excludes `Publish_Line` with
  the other non-moves.  Kept and re-proved:
  `Lemma_Replay_Keeps_The_Lane`, `Fold`'s post.
- `Start_Memory` reads the slot through the two functions (queue the
  `In_Queue` ones, settle the staging file of the `In_Folder` ones), so
  the code's two branches are the proof's two predicates.

In spark/dasyure_spool_helpers.ads:

- `V2_Logical_Presence` adds `V2_Logical_In_Flight`,
  `V2_Logical_Decision` adds `V2_Publication_In_Flight`, and
  `Decide_V2_Logical_Identity` maps the one to the other; a kept
  identity (`done`, not yet expired, below) is `V2_Logical_Live`.
- `V2_Transition_Reason` adds `V2_Lane_Full`: `V2_Next_State
  (V2_Lane_Full, L) = V2_Deferred_Of (L)`; `V2_Picks_Lane` includes it;
  `V2_Can_Leave` allows it from `V2_Tmp | V2_Ingress | V2_Ready |
  V2_Scheduling`, the states `V2_Dispatch_Remote` leaves from, and from
  no lane and no room.  Re-proved with it: `Lemma_Only_Tmp_Is_Initial`,
  `Lemma_Terminal_Is_Final`, `Lemma_Every_State_Reaches_The_End`,
  `Lemma_Final_Is_One_Move_Away`, `Lemma_Invalid_Stops_And_Does_Not_Destroy`,
  `Lemma_A_Control_Keeps_Its_Lane` (it leaves no lane state, so it
  cannot move a message from one lane to another).  New: a lemma that
  `V2_Lane_Full` and `V2_Dispatch_Remote` from the same state with the
  same lane land in the same lane's pair (the room of the door it was
  refused), and that nothing leaves `deferred-k` back to a state
  `V2_Lane_Full` leaves from but `V2_Deferred_Work_Due` (work, to
  ready), so an output overflows at most once on its way to the door.

The ring is unchanged (other instances are not a new proof).  The
queues stay ordinary Ada around it.

### Tests

Unit, tests/dasyure_spool_memory_selftest.adb, with the real
writer:

1. publish: a stop at each step (before the hand-off, line handed and
   not durable, durable and marker not rewritten, marker rewritten and
   not queued), then two starts: the message in tmp once or nowhere, as
   the table above says, and the marker's answer;
2. publish with the journal's fsync hung past the budget: the producer
   answered "pending"; the tmp worker settles it -- durable: marker
   rewritten, routed; refused (write armed to fail): place and marker
   given back, nothing routed;
3. a second publication of the same identity while the first is in
   flight: "try again"; once durable: "already present";
4. tmp full: an HTTP publication refused at once; an internal one after
   its bounded wait; the job's failure leaves ready for scheduling;
5. ready -> egress-k for hosts of every lane: each in the lane its host
   names, and still there after a replay;
6. egress-k -> sent: `end` durable before the marker goes; receipt Sent;
   replay: absent;
7. egress-k -> deferred-k and -> terminal: a stop at each instruction
   (staging written, `gone` handed, durable, renamed, `done`), two
   starts: in one state;
8. deferred-k -> egress-k: a stop at each instruction, two starts;
9. legacy tmp and egress-k files: each taken once, in order, its file
   gone;
10. a 1.4.31 journal (an `enter tmp -> ingress`; a `gone ready ->
    egress-k` with and without its `done`, its staging file there and
    not): no line refused, each message in one state, the lane's file
    drained once;
11. a publication before the start in server mode: refused; in a
    command-line process: a tmp file;
12. the old door: a file in `egress` goes to `deferred-k` and then to
    its lane;
13. `Abandon` in a lane: back at the end of its queue, on its place;
14. the cap of waiting HTTP tasks: with the journal's fsync hung, five
    publications from five tasks -- four wait, the fifth is answered 429
    at once; each wait ends by its 2 s budget, and the count is back to
    0 after, an exception in a handler included; a batch begun more
    than 1 s ago turns a new publication away at once;
15. the batch publication: 200 messages in batches of 64, one wait
    each; a write armed to fail inside the second batch: the messages
    of the refused batch given back (place and marker), the others
    queued in order, once each; a refused writer batch that cuts one
    publication batch in two (its first lines in the refused writer
    batch, the rest in the next, written): the first part given back
    (place and marker), the second queued, in order, once each; a
    `Settle_Pending` message settled by the tmp worker from the outcome
    its publisher handed; a stop at each step, then two starts: each
    message in tmp once or nowhere;
16. a full lane: ready, tmp, ingress and scheduling each dispatch into a
    lane at its cap: the message goes to that lane's `deferred-k` by
    `V2_LANE_FULL`, due now, retry count and last error unchanged, the
    receipt still Sending, the producer's next message taken at once; a
    stop at each instruction of the crossing, two starts: in one state;
    the room passes over outputs while the lane is full, promotes work
    items to ready, and takes the outputs back, in order, once the lane
    is down to half and signals;
17. identities: a C2S request with an `Idempotency-Key` twice -- one
    status, the second answered with the first's; without the header,
    the same body twice -- the same; another account with the same key
    -- two statuses; a `done` marker before its hour present, after it
    absent; an internal child published again by its parent while it
    is alive -- once; an internal or output-copy marker gone at its
    message's end, a C2S one turned `done` with its expiry entry; the
    publication API in server mode refuses an empty identity;
18. the replay of journals over the new limits: (a) more live messages
    in ingress, validation, ready and local than their new places and
    up to their old maxima, beyond the new places' ring sizes too
    (5,000 in ingress and validation, 10,000 in ready and local): every
    message queued, nothing waits, the state over its limit said, new
    places refused until it is back under; (b) more live messages in a
    state than its ring: the start fails at once, said at ERROR, before
    anything is queued, and does not hang;
19. `logical/` returns to its steady size: with the clock moved by the
    test, more C2S publications than an hour's worth of the maintenance
    sweep's passes (5,000, each ended), then two expiry hours over: the
    sweep, in its one-second passes, removes every expired `done`
    marker and its entry and leaves the live ones; `logical/` holds
    what it held before; the sweep read no file but the expired
    entries and their markers;
20. the room's pass over a full lane: 500 due outputs and 10 work
    items, the lane full: one listing, each control read once, the work
    items promoted, the outputs left;
21. the sweep and a reservation of the same expired identity race, the
    test stopping each between its rename and its next step, in both
    orders: only one rename succeeds; a `pending` taken by the
    reservation is never deleted and ends back under `<id>`; an expired
    `done` taken by the sweep is deleted; a marker found already back
    under `<id>` is never overwritten; a marker taken again long before
    the sweep (`pending` or a queue id when the sweep reads it) is never
    renamed, only its expiry entry removed; a failed write of the expiry
    entry (armed) leaves no `done` marker: the end removed it.

Proof: gnatprove on the two SPARK units, the full proof, read to the
last line; tools/shared_objects.pl.

Smoke:

- `stall_tests`: tmp and the lanes join the states measured.  The
  hangs: the journal's fsync (every memory state, tmp and lanes
  included, stands behind it; inbox POSTs during it are answered 429
  within the budget, none waits longer); the rename of a lane's retry
  into its `deferred-k` (only that lane stops, the other lanes keep
  p99 under 10 s); a timeline write (only local).  The lane listing and
  the rename into a lane's door no longer exist and are dropped.  Then,
  with a test-only cap of 20 places on tmp: tmp full is answered 429
  with Retry-After, nothing is dropped, everything arrives.
- A full lane blocks nothing (new phase).  One lane capped at 10 places
  (test-only) and its host answering every delivery after 5 s; posts go
  to that host and to one host of each of the seven other lanes, two a
  second for 60 s.  Gated:
  - the seven other lanes: delivery latency (post to arrival at the
    stub) p99 under `MOVING_S` (10 s), as the stall test holds a moving
    state -- the same bound for the same claim, "this one is not held";
  - ready never stands still: no `target-full` on ready's gauge, and
    ready's dwell p99 under `MOVING_S`;
  - the full lane: `lane-full` said, messages moved to its room with
    `V2_LANE_FULL`, every one arrives at the slow host once the posts
    stop (within the slow host's pace plus 60 s), each exactly once,
    and none with its retry count raised by the overflow;
  - its room keeps promoting its work items while the lane is full (a
    remote-work job for a host of that lane, armed to fail once, is
    back in ready within its due time plus `MOVING_S`).
- Inbox latency during a fan-out (new phase).  The smoke has no fan-out
  of 2,000 copies today (the 2,000 of `crash_tests` are terminal files);
  this phase makes one: 2,000 followers on the stub's hosts, spread
  over the eight lanes, one public post, so ready publishes 2,000 copies
  into tmp in batches of 64 while the stub delivers activities to the
  inbox, four a second, for the whole fan-out.  Twice: as it is, and
  with the journal's fsync slowed to 1.5 s a batch (a new test-only
  point, `journal-fsync-slow`, delaying every fsync for the time armed,
  where `journal-fsync` hangs one).  What the server took for the
  spool in each inbox answer is logged at debug (`Times.Spool`, already
  measured in `Handle_Post_Timed`).  The gate enforces bounds the
  design sets, not the machine's speed:
  - every inbox answer is 202 or 429 with Retry-After, nothing else;
    every activity answered 429 is sent again after its Retry-After
    (shortened by the stub to 2 s) until 202, and each one is in the
    timeline exactly once at the end; all 2,000 copies arrive;
  - the spool's share of each inbox answer is at most 2.6 s, its p99
    included, in both runs (the 2 s budget, the 0.5 s hand-off inside
    it, and 0.1 s for the marker's write and the put): above it the
    budget did not cut, which is a bug whatever the machine;
  - the waiting HTTP tasks never pass 4: `Journal_Waiters` keeps the
    highest count it reached, inside its own operations, and the gauge
    line says it (`journal-waiters-max`).
  Reported, not gated: the end-to-end p99 of the inbox answers in each
  run, the count of 429, and the fsync times the journal saw (the
  gauge line), for the owner to judge the values above.
- `crash_tests`: the SIGKILL comes while tmp is full (its worker held by
  the test-only hold) and one lane is full (capped, its host slow), on
  the production-size disk the phase builds, with some legacy files in
  tmp and lane folders.  After the start: within `CRASH_START_S`; no
  journal line refused; every inbound answered 202 before the kill is in
  the timeline once; every post made before the kill reaches each
  server at least once (duplicates counted and reported); posts after
  the start arrive; the legacy files are drained.
- Start-up on a production-size disk: the same phase with a journal of
  about 20,000 live messages across the lanes and ready: the start's
  time is printed and held under `CRASH_START_S`.
- Upgrade: the existing upgrade phase starts from a 1.4.31 spool with
  messages in tmp files, lane folders and the journal, killed under
  load, and this release starts on it: no line refused, everything
  arrives.

All of it once, at the end, one heavy job at a time, two cores.

### Owner's decisions

Taken by the owner, 2026-11-20:

1. Order in a lane: arrival.  A retry from `deferred-k`, and a message
   that waited there because the lane was full, goes to the back.
2. A full lane blocks nothing: no producer waits for a lane's place;
   the message goes to that lane's `deferred-k`, due now, by the new
   reason `V2_LANE_FULL`, and comes back when the lane has room (above).
3. 503 with Retry-After only while the spool is starting.
4. 429 with Retry-After for overload, with the short budgets: HTTP 2 s
   (hand-off 0.5 s inside it), a batch older than 1 s turns new HTTP
   publications away, at most 4 of the 16 HTTP tasks wait on the
   journal; internal producers 30 s; Retry-After 30.  Every line stays
   waited for.
5. No rollback past this release once it has run.
6. 512 MiB of payloads for all thirteen memory states; the split above.
7. Every publication has a logical identity: C2S by `Idempotency-Key`,
   scoped to the account, or one derived from the request; internal
   ones from their job.  Only C2S identities are kept an hour after
   the message ends; S2S and internal ones go at the end, as today
   (above).

Still open, for the owner:

- the sweep's residual window: between its read of an expired `done`
  marker and its rename, a reservation may take the identity again; the
  sweep then has the new `pending` aside for one read, and a second
  request in that instant finds the identity free -- one request let in
  twice, at most once per expired identity taken again in the same
  millisecond as its sweep;
- the derived C2S identity's hour: the same text posted twice by one
  account within the hour after the first ended is one post;
- a stop between a publication's durable line and its marker's rewrite
  lets one retry in again (S2S, whose markers are not kept): processed
  twice, which every job allows;
- `sent/` gets no new file; `Sent_Worker` only empties what older
  releases left, and can go a release later;
- the budgets are set from the design, not from measured NFS fsync
  times (none are in the repository); the fan-out phase reports what
  this machine measures, and they are revisited if its fsync p99 is
  over 250 ms;
- this document's "Promised outside" paragraph and the HTTP line of
  "Start-up" describe tmp as a folder; this section replaces them when
  it is built.  Its "Logical identities" paragraph says the start-up
  removes stale markers; the code does not (a sweep was what hung a
  start), and this design keeps it so.

### As built (1.4.31+facon), where it differs

- The batch publication is used by the fan-out of a post to its
  inboxes (the loop that makes one output per inbox), the one fan-out
  of thousands; the other internal producers publish one message at a
  time.  A batch an exception leaves open is settled by its task's next
  batch or next job.
- C2S identities are kept in spool/c2s-idempotency/<uid>/<key>, with
  their expiry entries in spool/c2s-expiry/<hour>/<uid>.<key>, not in
  the partition's logical/: the identity guards the request, which
  stores the status before it publishes anything and may publish
  several messages (the Create, the copies for other communities).  The
  marker says `pending <generation>` while the request runs and
  `done <status id> <until>` after; the rules above (in flight, kept an
  hour, the entry before the marker, the sweep that renames only a
  marker read done past its hour) are those of this store.  Internal
  publications without an identity take one from the job the worker
  holds (its queue id) and a digest of what they carry, and keep the
  partition's logical/ markers, removed at their end.
- The old door's hourly sweep does not put the old egress folder into
  the rooms: the old folder is flat and the rooms are bucketed by the
  minute, and the sweep moves files shard by shard.  At start-up, before
  any lane lists its folder, it still moves the old door into the lanes'
  folders, which their workers drain; while the server runs, an old door
  found is said at WARN and left for the next start.  Nothing has been
  left there since 1.4.27.
- A lane's worker counts its lane full when, after a turn, its places
  plus the one it just gave back reach the limit (a producer may have
  been refused then), and wakes its room when they are down to half.
- The smoke's lane-full and crash phases use the seven lanes the hosts
  file gives (the stub's host takes the eighth).  The crash phase checks
  the posts made before the kill at their servers; the inbound side is
  checked by the replay refusing no line and by the stall phase's count
  of what entered ingress.
