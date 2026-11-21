# One index file per timeline

Status: design, agreed with the owner in principle (2026-11-20: "something
in a single file on disk, like Dovecot"); details below to be confirmed,
then reviewed by the guardian before any code.

## The problem, measured

Every message that goes into a timeline (`Stabbypossum_Local_Delivery.Apply`,
`Find_Entry_Key`, `Find_Entry_State`) first lists the whole Maildir
(`Stabbypossum_Maildir.Read`: every numbered folder, every name) and scans
it (`Newest`), to know whether the entry is there and which copy is newest.
The cost of one insert grows with the timeline: in a 2026-11-20 run, 2,000
notes took 43 s into an empty Home and 272 s at about 8,000 notes; past
10,000 the rate fell to about 25 a minute, with `ready` and `local` near
100 % CPU, mostly in `Maildir.Read`, `Maildir_Names.Parse` and malloc.

## What stays as it is

The timeline is a Maildir and its names are the truth: one file per copy,
everything in the name, the state in the folder (`new`, `cur`, `gone`),
numbered folders of at most 1,000 files (`doc` of 1cb7c75). The index is
derived from them, can always be thrown away and rebuilt from them, and
is never read to decide something the names contradict.

## The file

`<timeline root>/index`, one per timeline, as Dovecot's
`dovecot.index.log`: text, one line per change, appended.

    stabbypossum-timeline-index 1
    A <copy file name> <state> <bucket>   a copy placed
    S <copy file name> <state> <bucket>   a copy moved (e.g. new -> cur)
    R <copy file name>                    a copy removed

Every line names a copy by its whole file name (arrival, entry md5,
object md5, version, kind): the arrival alone does not, because an
update places the new version beside the old one under the same arrival
and then removes the old one, and a line naming the arrival could not
tell the two apart.

## One writer, and the lookups ready makes

The index, and the timeline, have one owner, the `local` worker. The
lookups `ready`'s jobs make today on a timeline (`Find_Entry_Key`,
`Reserve_Entry_Key`, `Find_Entry_State`, `Recover_Journal`, each a full
listing) move into the local job: `ready` publishes the mutation without
looking, and the local worker decides the entry key and finds the copy
with its own index. Nothing of the index, in memory or on disk, is read
by another state's worker.

### Who changes a timeline

The index has one owner, the `local` worker, as each spool state has one
worker: nobody else appends to it, and nobody else changes the Maildir.
Today three threads change timelines; two move to the worker:

- `Apply` (new copies, updates, removals): already the `local` worker.
- `Clear_Notifications` (an HTTP request moves notifications to `cur`):
  becomes a local job; the HTTP answer is immediate and the move is done
  by the worker a moment later.
- `Scan_Expired` (the retention purge, run by the maintenance task):
  becomes local jobs, one per timeline, so the purge of old copies goes
  through the same worker and the same index.
- `Migrate` runs at start-up before any worker, alone, as today.
- Deleting an account removes its timelines: it goes through the worker
  too, which drops the timeline's index from memory with it.
- The maintenance task publishes the retention jobs as an internal
  producer (bounded wait for a place in `local`, a failure retried at the
  next purge).

## Order of a change, and a stop in the middle

The file first (Place, Move or Remove, as today), then the index line.
Lines are appended without an fsync of their own: the index can be
rebuilt, so losing its tail costs a rebuild, not a message. The index is
fsynced when it is compacted and at a clean stop.

A stop between the file and its line, or the loss of unsynced lines,
leaves the index behind the folders. Folder mtimes cannot tell (one
second's granularity on some exports, NFS attribute caches), so a clean
marker does: `<timeline root>/index.clean`, written and fsynced when the
index is fsynced (a clean stop, a compaction, an eviction from memory
with nothing changed since), and removed, with the removal fsynced,
before every change to the timeline while it exists: the marker means
"nothing has changed since the last fsync of the index". On first use an index
without its clean marker is not trusted: it is rebuilt from one listing,
written as `index.new`, fsynced, renamed into place, the directory
fsynced, and the marker written. After a crash each timeline is rebuilt
once, on its first use: today's cost of every insert, paid once.

## Compaction

When removed lines pass half of the live ones, the worker writes the live
copies as a new `index.new`, fsyncs it and renames it over `index`, as the
spool journal's checkpoint does.

## In memory (my proposal; the owner left it to me)

Reading the whole index for every insert would still grow with the
timeline, one file instead of a listing. So the worker keeps, per
timeline in use:

- two Bloom filters, of entry md5s and of object md5s, about 10 bits a
  copy each (24 KB for 10,000 copies): "surely absent" for a new message,
  which then never reads the index, and for a lookup by object;
- the copies of the newest 1,000 entries by arrival, every version and
  state of each, for updates, counters and deletes, which touch recent
  posts; the newest copy is chosen as `Newest` does, by version, then by
  live state when asked;
- anything else, and any entry whose arrival is outside the window, is
  looked up by reading the index file once, sequentially: never "absent"
  without the filter saying so.

Built on first use from the index file, dropped after an hour without
use, and all timelines together under one cap (proposed 32 MB, least
recently used first). Memory grows with active users, not with users.

## Tests

- an insert costs the same in a timeline of 100 and of 20,000 copies
  (count index reads and listings, not time);
- a stop between a file and its line: the next use rebuilds, and the
  index matches a listing;
- compaction under a stop at each step;
- `Clear_Notifications` and the retention purge as local jobs: same
  result as today;
- the cap and the eviction: memory stays under the cap with more
  timelines than fit;
- the smoke's Home phase: 10,000 notes at a constant rate.

## Compaction, fsync

The rename of `index.new` is followed by an fsync of the directory and
the clean marker is written again.

## For the owner to confirm

1. Clearing notifications becomes asynchronous (done by the worker a
   moment after the HTTP answer).
2. The retention purge of timelines goes through the `local` worker.
3. The memory cap (32 MB proposed) and the recent window (1,000 copies).
4. After any crash, each timeline is rebuilt once, on its first use.
