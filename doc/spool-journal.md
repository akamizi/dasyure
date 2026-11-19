# The spool in memory, with a journal

Status: agreed with the owner 2026-11-19, not built yet. When built it
replaces the folder spool described in spool-state-machine.md and
spool-threads.md; until then those two describe what runs.

## Why

The spool is a state machine and should cost what a state machine
costs: a transition is moving one thing from one place to another, and a
worker waits until something is there. The folder spool made every
transition a rename on the shared filesystem, every wait a scan of a
directory, and grew around them a layer that behaved like a database
looking after itself: folders checked and chmodded and fsynced on every
pass of every thread, directories listed again and again to find out
whether anything had arrived. On 2026-11-19 that layer kept the NAS at
about 11,800 NFS operations a second, 94% of them from the node running
this process, and the outgoing lanes waited, empty, for work that crawled
through it.

The machine does not change. Its states, its transitions and the SPARK
function that says which transitions are legal stay as they are. What
changes is where a state is kept: in memory, where a task can wait for
it, with a journal on disk so that a restart finds every message where
it was.

## The rule

**The queue is the state. The journal is its record.**

Every state of the machine is one queue in memory. A message is in
exactly one queue at every instant. A transition is one call that takes
it out of one queue and puts it into another, under the rule
`V2_Next_State` / `V2_Can_Leave` that is already proved. Nothing else
moves a message.

Every transition is also written as one line at the end of the journal.
The journal is never read while the program runs: it is read once, at
start-up, to put every message back in the queue it was in. So there is
no second copy that could disagree with the first while the program
runs -- the trap of 2026-10-02, an index in memory drifting from the
folders, cannot happen, because the disk is not consulted.

## The queues

One Ada protected object per state, the same states as today: `tarpit`,
`rate`, `ingress`, `validation`, `ready`, `scheduling`, `egress-0` ..
`egress-7`, `deferred-0` .. `deferred-7`, `local`, `stalled`, and the
final states, which are not queues but a count and the last lines of
their history (see below).

A queue is ordered as its state's claim rule says today: arrival for
`ingress` and `validation`, due time then arrival for the others.

A worker takes a message with an entry call whose barrier is "the head
of my queue is due". It blocks, without a timer and without reading
anything, until that is true. Putting a message into a queue opens the
barrier at once. A timed state's worker waits on the entry with a
timeout equal to the due time of its head, so it wakes when the hour
comes and not before. There is no scan, no polling, no sleep loop.

A worker holds the message it took. If the worker's task dies with it,
the message is not lost: its last journal line still says it is in the
queue it was taken from, and the next start puts it back there. While
the program runs, a task that ends with a message in its hands puts it
back before ending (every task has a handler). The rule of the folder
spool stays: **every job must be safe to run twice on the same
message.**

One thread per state, as today, and eight for the eight lanes. Lanes are
chosen as today: a hash of the destination's host, once, when the
message is put at the door, and never changed.

## The journal

One file, `spool/journal`, appended to and never rewritten in place.
One line per event, JSON, ending in a newline:

- `{"m":"<id>","to":"<state>","r":"<reason>","due":<us>,"try":<n>}` --
  a transition, or an entry when the message is new;
- the first line of a message carries its envelope (job kind, partition,
  destination, lane, last error) and its payload, or the name of a file
  written once beside the journal (`spool/payload/<id>`), never renamed,
  deleted when the message is final (see "Long waits" below);
- `{"m":"<id>","end":"<final state>"}` -- the message is done.

One task writes the journal. A transition hands it its line and goes
on; the writer gathers the lines of a few milliseconds and writes them
with one `write` and one `fsync`. Hundreds of transitions become one
operation on the NAS.

**What waits for the disk.** A transition that only matters to us does
not wait: if the process dies before its line is written, the message is
found in its earlier state and the work is done again, which is safe by
the rule above. A transition that someone outside is told about waits
for its line to be on the disk first: an activity received from another
server is answered 202 only once its entry is written; a post the owner
publishes is confirmed only once its entry is written. Nothing that was
promised is lost; at worst, something is done twice.

**Compaction.** The journal grows with every transition. When it is
larger than a threshold (by default ten times the live messages' size,
and at least 64 MB), the writer writes a new file holding only the live
messages, one entry line each with their current state, fsyncs it, and
renames it over the journal. A crash at any point leaves either the old
journal or the new one, both complete. Payload files of messages that
ended are deleted after the rename.

## Long waits

Some messages wait for days: a tarpit holds a sender's activities up to
twenty days, a post can be scheduled weeks ahead, a delivery to a peer
that is down waits hours between tries. Held in memory with their
payloads, one noisy tarpitted server sending a thousand activities a day
would cost some 200 MB, and every compaction would write them all again.

So a message whose due time is more than an hour away keeps its payload
in a file, `spool/payload/<id>`, written once when it starts waiting, and
holds in memory and in the journal only its record, about 300 bytes.
When its hour comes, its state's worker reads the file -- it knows which
file and when, so nothing is ever listed or scanned -- and the message
goes on with its payload in memory. The file is deleted when the message
ends. Over its whole life a waiting payload costs the NAS three
operations: one write, one read, one delete. Compaction rewrites the
records, never the waiting payloads.

The rule is the same for every timed state: `tarpit`, `rate`,
`scheduling`, `deferred-k`, `stalled`. Twenty thousand tarpitted
activities cost about 6 MB of memory and twenty thousand files that are
read once each.

## Start-up

1. Read the journal from the beginning. For every message keep its last
   state; drop those that ended. A last line cut short by a crash is
   ignored (it was never confirmed).
2. Put every live message into its state's queue, in the queue's order.
3. Start the workers.

Replaying is applying the same transition function, line after line, to
an empty machine. That is a fold, and SPARK can prove it: the state the
replay builds is the state the transitions describe, and a line whose
transition `V2_Can_Leave` forbids is rejected and logged at ERROR, never
applied.

## The final states

`sent`, `delivered` and `terminal` were folders kept seven days so the
spool could tell what had happened. In memory they are not queues: a
message that ends is written as an `end` line and leaves memory. What
happened is kept the way the operator can read it: the log lines that
already exist for every outcome, and a count per final state and per day
in the stats. The seven-day sweep job goes.

## What is proved

Everything `stabbypossum_spool_helpers.ads` proves today still holds,
because the table does not change. Added:

- the replay of a journal rebuilds exactly the machine the transitions
  describe, and rejects a line the table forbids;
- a message is in at most one queue (the queues together are a function
  from message to state);
- the lane of a message never changes.

The protected objects are ordinary Ada; the transition rule they call is
the proved SPARK function.

## Memory

A message in memory is a small record (id, state, due time, attempts,
destination, lane, last error), about 300 bytes, plus its payload.
Outgoing copies of one post share one payload: a public post's 2,300
copies cost about 700 KB, not 2,300 payloads. Incoming payloads are 2 to
20 KB each, and the existing ceiling of 10,000 incoming messages bounds
the ones being worked on at about 200 MB in the worst case; in normal
running, a few MB. Messages that wait more than an hour -- a twenty-day
tarpit among them -- hold only their record in memory, their payload
being on disk until their hour comes.

## Looking at the spool

`ls` no longer shows it. The admin's stats page, and a line in the log
every few minutes while anything is waiting, show each queue's length
and its oldest message.

## Migration, and the way back

At the first start of this version, every control file of the folder
spool (every partition, every state) is read and written into the
journal as an entry in its state, and the folders are left as they are
until the journal holds them all; then they are removed. A control that
cannot be read is logged at ERROR and left in its folder.

The way back: a version with the folder spool does not read the
journal, so before rolling back the journal must be written back out as
folders. That is a command (`stabbypossum spool-export`) shipped with
this version, run against a stopped instance.

## Built in steps, each one deployable

1. The queues, the journal, compaction and replay, with their tests and
   proofs; not used yet.
2. The outgoing side: `ready` -> `egress-k` -> `deferred-k` -> final,
   moved to the queues; the folder spool still serves the rest.
3. The incoming side and everything else.
4. The folder spool removed, and the docs that describe it replaced.

Each step goes through the full gate; each one leaves production
working.

## Tests

- A crash at every point of a transition and of compaction, by a fault
  hook, followed by a restart: every message is found in a state it was
  in, none twice, none lost; what was confirmed outside is there.
- A burst: 10,000 incoming messages and 2,300 outgoing copies of one
  post, with the NFS operations of the spool counted: the count follows
  the number of journal flushes, not the number of messages or folders.
- Idle: the spool does no disk operation at all while nothing happens.
- Smoke: the existing phases (lanes, retries, upgrade) pass unchanged.
