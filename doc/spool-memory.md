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
| queues and their places | src/storage/stabbypossum_spool_queues.ad[sb] |
| the journal and its writer | src/storage/stabbypossum_spool_journal.ad[sb] |
| the moves, Take, start-up, legacy drain | src/storage/stabbypossum_spool_io-v2.adb (Memory_Move, Take, Start_Memory, Drain_Legacy) |
| the replay rule, proved | spark/stabbypossum_spool_memory_helpers.ad[sb] |
| gauges and watchdog | src/storage/stabbypossum_spool_gauges.ad[sb], stabbypossum_spool_watchdog.ad[sb] |
| test-only hangs | src/helpers/stabbypossum_fault_hang.ad[sb] |

A queue is Ada.Containers.Bounded_Synchronized_Queues behind
Stabbypossum_Spool_Queues; next to it is its place count.  A message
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
lines through Step (spark/stabbypossum_spool_memory_helpers.ads, which
applies a line only when V2_Transition_Allowed allows its move), settle
the cut crossings as above, write the live messages as one new segment
(`checkpoint` lines), remove the old segments, queue the live messages.
Every spool thread waits for this: Spool_Starter runs it, and on failure
says so at ERROR and tries again every five seconds, for as long as it
takes.  The memory states are never served from their folders instead.
The HTTP server does not wait: what comes in is written, durable, into
tmp, and waits there.

## Watching

Each worker writes its row of gauges (backlog, progress, operation),
atomic cells it alone writes.  The watchdog reads them every five
seconds and says `spool.watchdog state-stalled` at ERROR for a state
with a backlog and no progress for 60 s, naming the operation.

## Tests

- tests/stabbypossum_spool_memory_selftest.adb: the real writer and moves,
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
