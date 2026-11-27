# Stabbypossum durable spool

Status: design and migration document, started 2026-08-25. This file is the
canonical restart point for the queue refactor. `TODO.md` says which phase is
active; the newest matching `JOURNAL.md` entry says the last verified fact and
the next action.

Implementation checkpoint: phases 0a, 0b, 1, 2a, 2b, 3a, 3b1, 3b2a, and 3b2b
are complete. The pure
`Stabbypossum_Spool_Helpers` state/decision model is present, registered in
`spark_helpers.gpr`, proved with checks-as-errors, and protected by a smoke
contract. The canonical FS boundary now provides fail-closed directory scans
and durable exact-write, rename, and delete primitives that synchronize the
file and affected directories under the reentrant mutation gate. The private
`Stabbypossum_Spool_IO` boundary now owns partition layout and all lifecycle
transitions; its runtime test covers FIFO choice, defer, acknowledgement,
quarantine, and recovery of an orphaned active job. Typed, versioned,
secret-free envelopes and a single `Stabbypossum_Durable_Spool` facade own schema,
ordering, job IDs, and transitions. `Stabbypossum_Queue_Publisher` now owns every
new producer shape without seeing physical paths. Phase 3b2c must connect live
producers only as part of the coordinated importer/worker activation; no live
producer or worker uses the new layout yet.

## Scope and guarantees

Stabbypossum shall use a mail-transfer-agent-style disk spool, conceptually like
Postfix/sendmail: work is represented by durable control files that move
between explicit lifecycle directories. A directory listing is not itself a
queue protocol.

The supported deployment has exactly one Stabbypossum server process. Its basedir
may reside on NFS. The design therefore uses same-filesystem atomic rename and
the process-local canonical filesystem mutation gate, but does not use NFS
advisory locks, distributed leases, replicas, or multiple consumers on
different hosts.

The promised delivery model is **at least once**. Stabbypossum cannot atomically
commit both a remote HTTP side effect and a local NFS acknowledgement. If the
remote accepts a delivery and the process dies before local acknowledgement,
the job will be retried. ActivityPub-facing effects and local storage effects
must therefore remain idempotent wherever possible.

## What happens on disk today

There are three independent directory-spool mechanisms:

| Purpose | Current path | Contents |
| --- | --- | --- |
| Global work | `<basedir>/queue/*.json` | outbound federation, shared input, webmention, purge, fsck, RSS poll |
| Per-user work | `<basedir>/user/<uid>/queue/*.json` | inbox input, local fanout messages, actor/object refresh, link verification, collection/reply work, question close |
| Scheduled posts | `<basedir>/user/<uid>/sched/*.json` | references to objects whose `published` time is checked separately |

Queue filenames are `<ntid>.json`. `ntid` is wall-clock Unix seconds padded to
at least ten digits, a dot, and six microsecond digits. A retry adds Fibonacci
backoff to the wall clock before constructing the name. Some per-user requests
add a fixed or host-hashed forward offset. There is no collision discriminator:
two writes in the same microsecond to the same directory select the same path.

The worker wakes continuously and sleeps three seconds after an idle cycle. It
enumerates user directories in filesystem order, processes each user's queue
in filesystem order, checks that user's scheduled directory separately, then
enumerates the global queue. Enumeration is not sorted, so chronological
filenames do not currently create FIFO behavior. A filename is considered due
when the seconds before its first dot are no later than the current time;
malformed names are generally treated as due.

### Current publication primitive

All observed queue producers call `Stabbypossum_FS.Write_Text_File_Under`. That
helper validates that temp and target remain under the assigned root, acquires
the process-local mutation gate, creates the parent path, writes a temporary
file, closes it, then renames it to the target. It does not fsync the file or
parent directory. When overwriting an existing path, the current helper deletes
the target before rename, creating a disappearance window. The queue producers
do not request `Overwrite => False`. The queue payload is exact enough for JSON
parsing, but it uses the line-oriented API instead of the required exact-text
API.

The newer retrying FS primitives and the older `_Under` primitives coexist in
the helper. The `_Under` write, rename, and delete functions used here catch an
exception and return `False`, but do not retry the mutation. Reads use bounded
retries. The mutation gate is process-local and deliberately supplies no
cross-host exclusion.

The durable spool uses a distinct mutation domain inside the canonical FS
helper. It is confined to `basedir/spool` and does not serialize against the
ordinary storage domain used by avatar, profile, media, object, and index
writes. The spool facade releases its publication gate before executing any
job effect, so no effect can form a reverse lock dependency with a spool
transition. Legacy-file retirement during one-time import uses the ordinary
storage domain because those source files are outside `basedir/spool`.

### Current dequeue and failure behavior

`Process_Queue_File` calls `Dequeue` before it performs any job effect.
`Dequeue` reads and parses the JSON and then requests deletion of the source
file. The Boolean result of deletion is discarded.

Consequences:

- If deletion succeeds and the process crashes before or during the effect,
  the job is lost.
- If deletion fails, processing still proceeds; the same source can be run
  again on every scan.
- A transient failure is represented by creating a different future-dated
  JSON file after the original has already been deleted. Deletion and retry
  publication are not one state transition, so a crash between them loses the
  job.
- A malformed/unreadable file usually remains in place and is parsed again on
  every cycle. There is no corrupt/dead area.
- Scheduled processing performs timeline mutation and message enqueue before
  deleting its reference; its delete result is also ignored. Partial success
  can therefore be repeated.

### Current JSON control-file shapes

Every normal queue object has `type`, `retries`, and `ntid`. Depending on type
it also carries one of:

- `message`: an ActivityStreams activity or operation payload;
- `req`: saved inbound method, URI/path, host, date, digest, signature,
  content type, and accept headers;
- a dynamic request field such as an actor/object URL;
- outbound delivery fields `p_status`, `no_retry`, `inbox`, `target_actor`,
  `keyid`, and `seckey`;
- ntfy fields `ntfy_server` and `ntfy_token`;
- mail/webhook/RSS/purge/fsck-specific data inside `message`.

Known `type` branches are `input`, `output`, `message`, `actor_refresh`,
`object_request`, `verify_links`, `notify_webhook`, `collect_outbox`,
`collect_replies`, `close_question`, `webmention`, `rss_hashtag_poll`,
`purge`, `fsck`, `email`, and `ntfy`. Phase 0b records each branch's exact
completion/retry/drop behavior before worker migration.

The external notification channels (mail, webhook, ntfy, Telegram) have since
been removed. `notify_webhook`, `email` and `ntfy` stay in the envelope codec
so a file written by an older release still decodes, but the worker sends
nothing: each such job is logged at INFO (`notification-channel-removed`) and
goes to terminal unsent. At start the settings those channels kept are erased
from every `user.json`, from `server.json` and from `instance-profile.json`.

### Pre-refactor job outcome matrix (historical audit)

This table records what the legacy worker did after its initial
read-and-delete. “Lost on failure” means the code may log `retry=true`, but no
replacement control file is created by that branch.

| Type | Success today | Failure today | Target typed outcome |
| --- | --- | --- | --- |
| `message` | local fanout, then finish | logs fanout failure; lost | success / transient |
| `actor_refresh` | fetches actor, collections, overwrites cache | missing/broken/fresh are intentional finish; HTTP/storage failures are not requeued | success / permanent / transient |
| `object_request` | fetches and overwrites object, touches timeline | missing target finishes; fetch/storage failure is lost | success / corrupt / transient |
| `close_question` | updates/federates closed question | logs failure; lost | success / transient |
| `verify_links` | verifies account links | logs failure; lost | success / transient |
| `notify_webhook` | HTTP 2xx finishes | explicit Fibonacci requeue until cap; requeue-write failure loses job | success / deferred / dead |
| `collect_outbox` | collection routine returns, then finish | exceptions escape after source deletion | success / transient |
| `collect_replies` | collection routine returns, then finish | exceptions escape after source deletion | success / transient |
| `webmention` | attempts every extracted link, then finish | non-2xx is logged as retry but is not requeued | success / transient or per-link child jobs |
| `rss_hashtag_poll` | scans feeds, then finish | inner failures are logged; original poll is not requeued | success / transient |
| `purge` | maintenance call, then finish | Boolean failure is logged; lost | success / transient |
| `fsck` | maintenance call, then finish | Boolean failure is logged; lost | success / transient |
| `email` | SMTP accepted, then finish | explicit Fibonacci requeue until cap; requeue-write failure loses job | success / deferred / dead |
| `ntfy` | one HTTP attempt, then finish | status is logged but never retried | success / transient/permanent |
| `output` | signed HTTP 2xx, then finish | selected final statuses finish; other statuses explicitly requeue until cap; a requeue-write failure loses the delivery | success / permanent / deferred / dead |
| `input` | `Processed` and other terminal results finish | only `Transient_Error` explicitly requeues; cap finishes; requeue-write failure loses input | success / deferred / dead |

Before migration, shared `input` fanout created one legacy queue file per
matching user. Failure partway through the user scan can leave only a subset
published; the already-deleted shared source cannot be safely replayed without
deduplication. If no user matches, selected public Create objects are stored in
the federated timeline. This fanout must eventually become an idempotent child
publication transaction or a recoverable parent with recorded child progress.

An absent `type` currently defaults to `output`, not to an invalid-envelope
classification. An unknown non-`input` type is logged and discarded. A
non-object JSON item returns without incrementing the processed count and, if
it was parseable, has already been deleted. The target schema treats all three
as corrupt and moves them to `dead` with a non-secret reason.

The target column was the policy used by phase 4. The live worker now returns
closed outcomes and delegates retry count, due time, state transition, and
exhaustion to the spool boundary exactly once.

### Legacy queue secrets found by the audit (removed)

These were migration inputs and are not representable in a new envelope:

- Every outbound `output` file embeds the resolved private signing key as
  plaintext `seckey`, even when the source key lives in the encrypted signing
  keystore.
- Every `ntfy` file embeds the bearer token as plaintext `ntfy_token`.
- Every saved inbound `input` request embeds the raw HTTP `Signature` header.

The normal queue writer is not the 0600 secret writer. Logging records only
presence/length for the explicit secrets, which is correct, but the files
themselves contained them. The live schema retains references, never private
keys, bearer tokens, cookies, passwords, or reusable signature material.

The durable request subobject is an allowlist, not a blacklist: only `method`,
`uri`, `path`, `host`, `date`, `digest`, `content-type`, and `accept` survive
encoding. The signature is verified before publication and represented only by
the envelope's canonical `verified_key_id`; `Signature`, `Authorization`,
cookies, and unknown future headers cannot be decoded as valid durable work.
Outbound jobs carry the local UID and signer actor but never the private key.
Ntfy jobs carried the local UID plus `user.json#ntfy`; the worker no longer
sends them (see above).

## Target spool protocol

Each spool partition has directories on the same mounted filesystem:

```text
spool/<partition>/
  incoming/   safely published, eligible work
  active/     atomically claimed by this process
  deferred/   retryable work carrying a future due time
  dead/       malformed, unsupported, or retry-exhausted work
  tmp/        unpublished construction files only
```

Partitions preserve useful ordering without pretending unrelated work is one
global FIFO. The initial migration keeps a global partition and one partition
per local user; later evidence may justify finer outbound destination
partitions. Disk is authoritative. An in-memory Ada synchronized FIFO may later
index already-claimed filenames, but loss of RAM state must never lose work.

### Legal lifecycle

1. **Publish:** write a complete new control file under `tmp`, close and make
   it durable as far as the FS helper can guarantee, then atomically rename it
   into `incoming`. A failed publication is not visible to workers.
2. **Claim:** atomically rename the oldest due control file from `incoming` (or
   due `deferred`) to `active`. If rename fails, do not execute the job.
3. **Acknowledge:** only after the complete effect succeeds, delete the
   `active` file. Failure to acknowledge leaves recoverable work and may cause
   a duplicate, never silent loss.
4. **Defer:** after a transient failure, write updated retry metadata and
   atomically place the job in `deferred`; remove the old `active` copy only as
   part of a filesystem-helper-owned transition that cannot expose no copy.
5. **Quarantine:** malformed, unsupported, or exhausted work is moved from
   `active` to `dead`, with non-secret failure metadata and an XULF event.
6. **Recover:** before any worker starts, a single-instance startup moves every
   orphaned `active` job back to an eligible state. If layout inspection or
   recovery cannot complete because NFS is unavailable, queue processing does
   not start.

Only these transitions are legal:

```text
tmp -> incoming
incoming -> active
deferred -> active
active -> acknowledged (deleted)
active -> deferred
active -> dead
active -> incoming (startup recovery)
```

No worker may read-and-delete a queued file as a claim operation.
Acknowledgement has deliberately no destination state: it is the successful
removal of an `active` file. The SPARK model rejects attempts to ask for a
destination directory for an acknowledgement.

### Implemented phase-2 disk naming

The physical partition directory is `spool/p-<hex-encoded-partition-key>`.
Encoding makes every caller-supplied key a single safe component without
giving callers knowledge of the lifecycle paths. Each partition contains the
five directories above, created and synchronized through `Stabbypossum_FS`.

Control names have the fixed, SPARK-validated form
`<due:19>-<order:19>-<retry:10>-<job-id:32>.json`. The job ID is lowercase
hexadecimal. The parser rejects every wrong length, separator, suffix, digit,
or overflowing numeric field. Claim scans both eligible states fail-closed,
ignores filesystem enumeration order, and selects the least enqueue order with
job ID as a stable tie-breaker. Deferral preserves job ID, enqueue order, and
payload while atomically changing only the due/retry name fields.

Initialization and recovery are deliberately separate. A caller obtains an
opaque initialized partition and must successfully recover it before starting
a worker. Recovery deletes unpublished `tmp` remnants, moves valid orphaned
`active` jobs back to `incoming`, and moves malformed control files to `dead`.
Any incomplete scan, read, rename, delete, directory sync, or NFS error returns
failure; it is never interpreted as an empty spool. Failure reasons are emitted
as canonical non-secret XULF events. Persistent typed failure metadata belongs
to the phase-3 envelope schema.

### Implemented phase-3 envelope

Every new control payload is a compact, versioned envelope whose decoded type
is private to `Stabbypossum_Spool_Envelope`. The version-1 fields are `schema`,
`scope`, `kind`, `uid`, `verified_key_id`, and `data`. `scope` is explicit:
`global` covers shared work and global delivery/maintenance jobs, while `user`
covers a local user's inbox and local work. The SPARK policy enumerates exactly
which job kinds may occur in either scope. A user reference is mandatory for a
user-scoped job and for global `output`/`ntfy`; it is forbidden when a global
job has no local principal. Shared `input` is therefore represented without a
fabricated UID.

Legacy transport metadata (`ntid`, `retries`) is not copied into `data`; it is
owned by the control filename and lifecycle. Outbound private `seckey`, ntfy
bearer `ntfy_token`, and the reusable inbound HTTP `req.signature` header are
removed by the serializer and rejected by the decoder. New inbound envelopes
are invalid unless they carry the stable ID of a key whose signature was
already verified at the HTTP boundary. The identifier is evidence/reference,
not reusable signing material. Producer migration and legacy input
verification are live.

Inbound signature verification now has an explicit three-way result:
`verified`, `invalid`, or `transient`. Malformed signatures, stale dates,
canonicalization failures, missing permanent keys, and failed RSA checks are
invalid. Actor-key lookup timeouts, throttling, and server failures are
transient and therefore eligible for a later retry rather than being treated
as hostile input. The classifier is pure SPARK policy; the impure verifier
returns the stable canonical signer owner only on `verified`. It also requires
the requested key ID, the actor document's `publicKey.id`, its
`publicKey.owner`, and the document actor ID to agree. This supports both
fragment key IDs and GoToSocial's `/main-key` without guessing from URL shape.
Verified inbound work is published without retaining the signature.

### Ordering

The filesystem's enumeration order is never meaningful. Each control file
will carry validated schema version, stable job ID, partition, enqueue order,
creation time, due time, retry count, and job kind. Eligible jobs are sorted by
durable enqueue order, with stable job ID as a tie-breaker. A retry preserves
identity and original enqueue metadata while changing due/retry metadata.

Strict order applies within a chosen partition among currently eligible jobs.
A deferred head does not freeze unrelated eligible work; therefore this is an
MTA-style set of FIFO scheduling partitions, not one global head-of-line-blocked
FIFO.

`Stabbypossum_Durable_Spool` is the sole high-level facade for the new disk
queues. A publisher never chooses a filename: the facade validates and encodes
the typed envelope, obtains a 32-hex-character ID from the kernel-backed token
source, observes the greatest outstanding order across `incoming`, `active`,
and `deferred`, reserves a strictly greater order, and performs the durable
publication through `Stabbypossum_Spool_IO`. The entire observe/reserve/publish
sequence and all facade claim/state transitions share one in-process gate, so
a job cannot move between lifecycle directories and disappear between scans.
After restart, disk is authoritative; the in-memory previous-order value only
serializes calls made by the current single Stabbypossum process.

Publisher handles initialize the layout without running recovery. Worker
handles must complete recovery before claim is enabled. This distinction
prevents a short-lived producer command from moving a job that a live worker
already owns. The facade decodes every claimed envelope and quarantines an
invalid or mispartitioned job before returning it to business logic. All live
producers and both background workers use this facade. The global worker and
the user-partition worker are separate tasks; disk remains authoritative, so
no RAM FIFO is required for durability or restart recovery.

### NFS rules

- All lifecycle directories for a partition remain on the same mounted
  filesystem so claim/state transitions use rename, never copy+delete.
- Every path and mutation goes through the dedicated spool boundary layered on
  `Stabbypossum_FS`.
- A scan returns explicit success/failure; a partial directory enumeration is
  never interpreted as an empty or complete spool state.
- Control-file publication synchronizes the completed file and containing
  directory. State transitions synchronize the renamed file and both affected
  lifecycle directories before success is reported; acknowledgement
  synchronizes the containing directory after deletion.
- No correctness claim relies on directory listing order, advisory locking,
  mtime precision, or cached existence checks.
- A mutation's Boolean result is mandatory state, never an ignored value.
- Unexpected NFS errors stop or defer processing; they never authorize an
  effect whose durable ownership is unknown.
- Temporary files left by a crash are never eligible work and are cleaned or
  quarantined during startup recovery.

## Migration invariants

- Existing legacy queue files must be imported without executing them during
  conversion and without deleting the legacy source before the new copy is
  durably published.
- The live worker changes to claim/ack only after publication, recovery, and
  legacy import have focused fault tests.
- Scheduled references are migrated after ordinary queues so their existing
  semantics are not silently mixed into the first cut.
- Private signing material is resolved from the signing keystore only while an
  `output` job is active. Configuration-backed notification credentials are
  resolved at execution time. Neither enters the new control file or XULF.
- Every phase is independently prove/build/smoke clean before commit and push.
- In this repository a push triggers the production build and rollout. The
  activation gate is therefore stricter than an ordinary green fresh-install
  smoke run: test startup with populated legacy global/user/deferred/scheduled
  work, verify import occurs before workers, and verify rollback handling for
  new-format jobs. Foundation commits may remain local until this gate exists.
- The final pre-push interoperability gate starts Stabbypossum, snac2, and
  GoToSocial together. It exercises ActivityPub delivery in both directions,
  restarts Stabbypossum with durable work outstanding, and proves that the disk
  spool reconstructs scheduling state before the restarted worker resumes.

## Activated and validated

The migration is live. Startup completes idempotent import of legacy global,
per-user, delayed-retry, and scheduled work before releasing either worker.
Rollback was exercised with pending durable work: the old binary preserved it,
work created during rollback was re-imported after re-upgrade, and the final
FIFO drained once in order.

The final interoperability gate used real Stabbypossum, snac2, and GoToSocial
instances. It passed 256/256 mixed text, image, poll, and reply deliveries plus
156 authenticated C2S calls and cross-implementation follow/unfollow. During
that run Stabbypossum was killed with one job in `active` and another in
`incoming`; after restart both were recovered and delivered once, in durable
enqueue order, with no visible duplicate. Immediate restart also verifies that
the HTTP listener enables address reuse and that queue workers do not start if
the listener cannot bind.
