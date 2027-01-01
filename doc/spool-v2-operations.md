# Spool-v2 activation and migration diagnostics

This describes the spool-v2 implementation. Release validation on 2026-09-12
passed the production Docker build, full SPARK level-2 check, and both authentic
three-peer federation gates (Dasyure/snac/GTS and Dasyure/snac/Honk).
Smoke coverage completed in phases: offline/component stages, HTTP/UI through
the final reference component, and the remaining four original HTTP tests.
The SNAC-only reference component passed separately with an isolated fixture.
The original monolithic smoke invocation did not pass; its fixture failures
were corrected and the affected checks rerun. Tests used tmpfs, not a physical
NFS durability test. The older `durable-spool.md` records the previous migration.

## Startup

Exactly one server process owns a basedir. Startup prepares the spool and local
delivery before enabling HTTP producers or background workers. If `spool-v2`
does not exist, the filesystem boundary creates it.

The single-owner rule also applies to mutating one-shot CLI commands: do not
run a separate CLI publisher/worker against a running server's basedir. Use
authenticated C2S while the server is running, or stop it before invoking an
offline CLI command. A staging file is told apart from a dead write only at
startup, before any folder has a thread; a second process breaks that.

Without `spool-v2/ACTIVE`, startup imports legacy work and materializes legacy
timeline entries, then normalizes the layout of every partition. Only after
these barriers does it publish the activation marker. A valid marker is a
permanent cutover: later startups normalize the layout again, without executing
old queue files or reading old timeline indexes as the live timeline.

Normalizing is the only thing startup does to the spool. Like `mkdir -p` it
creates the folders this release expects, drains folders earlier releases used
into the ones they became, and clears what a stopped process left behind:
a `.new.tmp` staging file is deleted, a `.replace.tmp` is deleted when its
payload is still there (kept and reported otherwise), a payload no step can
name goes to `terminal`, an emptied bucket is removed. Nothing about the spool
is kept in memory afterwards: every folder's thread lists `spool/` at every
pass, and a payload a thread finds it cannot name is moved to `terminal` by
that thread.

The exact accepted marker contents are:

```json
{"schema":2,"state":"active"}
```

An unreadable or invalid marker is not treated as an absent marker. Structural
failures to initialize or validate the authoritative storage are logged at
ERR and the server starts degraded. They must not authorize a second import or an empty replacement spool.
The marker's file and directory must also pass synchronization before startup
accepts an existing marker. An exact reread after an ambiguous NFS write proves
its identity, not its durability; an unconfirmed sync keeps startup closed.

## A partially successful migration

One bad legacy post must not prevent healthy items from migrating. A
content-level failure leaves the original source in place and logs what could
not be imported. A successful startup can therefore include migration residues.
This is a one-release transition: retain the evidence and fix the specific
migration defect, rather than introducing a permanent legacy runtime reader.

These diagnostics are emitted even with debug disabled:

- `info=item-retained`: the exact `source`, an `entry` reference where
  applicable, and the failure `reason` identify the residue. These records do
  not include the raw content or signing secrets.
- `info=complete-with-residuals`: the importer or local timeline migration
  completed with items retained for repair.
- `context=spool-v2.activation`, `info=complete`: activation completed; the
  fields `legacy-residuals` and `v2-residuals` summarize the queue import stages.
  Local timeline migration emits its own summary; these counters must not be
  mistaken for a combined count of all migration defects.

Examples of failure classes include `legacy-item-invalid-json`,
`legacy-control-v2-contract-rejected`, `legacy-status-object-missing`, and
`legacy-status-inspection-exception`. A v1 control rejected by the v2 contract
also records its source SHA-256 so a repair can identify the exact input.

For older layout upgrades that retire source files, destination file and parent
directory synchronization must succeed before retirement. A failure is logged
as `legacy-follower-sync-failed` or `legacy-timeline-sync-failed`; the original
source remains byte-for-byte intact.

## Repair precautions

Preserve the retained source and its matching diagnostic. Check the precise
failure against the source, repair the migration code, and reproduce it with a
focused test before arranging a targeted recovery.

Do **not** remove `ACTIVE` or replay all old indexes/queues to recover a residue.
Completed outbound work could be sent again and an old timeline could restore
posts that have since been edited or deleted. Automatic targeted repair after
cutover is not currently implemented. An old source still present on disk is
evidence, not permission for a live worker to execute it.

Do not run an old binary against an active v2 basedir as a normal rollback.
The previous runtime does not understand the new authoritative local delivery
state. Preserve a pre-upgrade backup and plan restoration separately; it is not
equivalent to changing an image tag while keeping the mutated volume.

## Focused checks

The formal boundary proves decisions on explicit filesystem observations; it
does not prove that an NFS server or a disk physically completed an operation.
In particular, an indeterminate metadata probe must not be treated as absence,
and a visible file is not by itself evidence of a completed durability barrier.
Fault-injection tests exercise the adapters that supply those observations.

Scheduled content has a total SPARK decision: a missing scheduling marker
acknowledges cancellation, an indeterminate probe or failed canonical read
retries, an invalid identity/owner is rejected, and only a present readable
owned status can be delivered. Delivery and poll updates keep the initiating
job's order instead of allocating a later message job that could overtake a
subsequent deletion. Component tests observe the materialization journal to
check this ordering.
Internal jobs without an optional logical identifier use their stable physical
queue identifier, qualified by their partition, as the parent identity of child
effects. Recovery therefore cannot turn such a job into an unidentifiable
parent or require a new random identifier to publish its local delivery.

Entry identity and mutation order are separate: a persistent reservation assigns
an entry key per timeline/object identity, while each mutation keeps the original
parent job's order key. The reservation frontier is synchronized before its
identity mapping. An interrupted reservation may leave a gap, but must not reuse
a key for a different object. Retries reuse the durable mapping.

The fixed-width queue key codec has an exact SPARK round-trip contract, including
the full timestamp and hexadecimal sequence, not merely a shape check. The
policy selftest additionally exercises every sequence value at timestamp
boundaries and with non-default Ada string bounds.

`application_tests.gpr` builds the activation and old-layout durability
tests with the rest; the image runs them on every build.  The activation
test runs twice on one directory, `before` and `after`, as the old release
and the next start would.

These focused checks complement, but do not replace, the exact-tree full smoke,
SPARK checks, NFS verification, and three-instance federation gates.

## Lists after cutover

Lists are private views of the owner's materialized Home timeline. Membership
comes from the existing account-list configuration. A status is selected when
its author or one of its recorded announcers is a current member. No list
content `.idx` is created or consulted. Membership changes take effect on the
next read; lists do not preserve a historical snapshot of membership or retain
content independently of Home. Home updates and tombstones therefore also
update lists and remove deleted statuses.

List requests read one bounded Home window and return its signed continuation
cursor in the next Link header. Filtering can produce a sparse or empty page
with a continuation. Cursors remain bound to the owner. Account membership and
announcer reads are limited to 1 MiB and 4,096 references; an exceeded limit
returns an error rather than an incomplete successful response. List responses
do not use Home's ETag, because membership and announcer changes are independent
of Home's generation.

## Counters in materialized entries

`favourites_count`, `reblogs_count`, `replies_count`, `favourited` and
`reblogged` of a materialized status are derived from three membership
arrays stored in the entry itself: `instance_starred_by` and
`instance_reblogged_by` (handles `@user@host`, or the actor URL when the
actor is not cached) and `instance_replies` (reply object ids). A count is
the array length; `favourited`/`reblogged` are computed at read time from the
viewer's own handle, so entries stay viewer-neutral and the shared federated
timeline needs no per-user copy. No per-object index is consulted.
The posts of an account are read by others too: there the viewer is whoever
asks, never the account, and a visitor sees every state false.

A post its reader hid, and a boost of it, is left out of Home, of the lists
and of the communities when they are read; the entry stays where it is. Like
filtering, this can make a page shorter than asked, with a continuation. The
federated timeline is one for everybody and leaves nothing out.

Every Like, Announce, reply and their undo — received over S2S or performed
by a local user over C2S — is delivered as a *counter delta*: one
`local_delivery` child per timeline that materializes a live entry for the
object (`counter: {kind, value}` with an empty projection and no revision,
mutation key = successor of the parent's key). `Apply` merges the member into
the page item under the target gate with set semantics, so a replayed delta
is idempotent and two deltas never lose each other; the merged projection is
re-digested (`revision`) while `source_revision` keeps the producer's
revision for stale/replay decisions. A delta for an absent or deleted entry
is acknowledged and skipped: it can neither create an item nor resurrect a
tombstone. An array is capped at 4,096 members. Each applied delta logs
`local.delivery counter-applied` at INFO with the sizes before and after;
the producer logs `local-delivery.counter published` with the number of
timelines reached and skipped.

## Terminal spool retention

Jobs in `quarantine`, `failed` and `exhausted` never move again. The nightly
`purge` maintenance job (and the `purge` CLI command) deletes those older
than `spool_terminal_retention_days` (default 7; 0 keeps them forever), and
the oldest past `spool_terminal_max_items` per partition (default 1024; 0
means no count limit), from
every partition, logging `spool.retention removed` per file and a
`finished` summary with the removed/retained counts.
