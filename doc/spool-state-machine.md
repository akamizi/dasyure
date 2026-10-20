# The spool as a state machine

Status: agreed 2026-09-21. This file says what shape the spool has and
what it guarantees. It is not the authority: the table is, in
`spark/stabbypossum_spool_helpers.ads` — `V2_Spool_State`,
`V2_Transition_Reason`, `V2_Next_State`, `V2_Can_Leave`. When the two
disagree, the code is right and this file is stale.

The model is an SMTP spool's, deliberately. Postfix has been running
this shape for thirty years: one queue directory per state, a message
in exactly one of them, and the directory a message sits in **is** its
state.

## The rule the whole thing rests on

**The folder is the state. The JSON is the data.**

The folder says what happens next; the envelope says why, and what we
learned — the validation verdict, the due time, the retry count. The
envelope is never consulted to decide where a control is.

That is not a matter of taste. `rename` is the only atomic operation a
filesystem offers: a move between folders either happened or it did
not, and there is no half. Put the state in the JSON instead and
every transition becomes write-then-rename or rename-then-write, each
with a window in which the two disagree — and a crash lands in it.
Reconciling them afterwards is more machinery, not less.

The price, which is a rule for every job and not a detail: the data is
written first and the rename comes last, so a crash between them leaves
the control where it was with data already updated. **Every job must be
safe to run twice on the same control.**

## The map

```
                          ┌─────┐
                          │ tmp │   the file, still incomplete
                          └──┬──┘    -- not a place a message is
      ┌──────────────┬───────┼────────┬─────────────┐
      │ untrusted    │ trusted        │ scheduled   │ quarantine
      ↓ (S2S)        ↓ (C2S)          ↓             ↓
  ┌─────────┐    ┌───────┐      ┌─────────┐    ┌──────────┐
  │ ingress │    │ ready │      │ waiting │    │ terminal │
  └──┬───┬──┘    └───┬───┘      └───┬──┬──┘    └──────────┘
     │   │           │ ↑            │  │             ↑
     │   │validation │ └────────────┘  │             │ swept after
     │   ↓           │ (work_transient)│             │ seven days
     │ ┌────────────┐│                 │             │
     │ │ validation ├┘ passed          │             │
     │ └────────────┘                  │             │
     │                                 │             │
     └──────────────┬──────────────────┘             │
                    │                                │
     the job kind in the envelope says which door     │
        ┌───────────┴───────────┐                    │
        │ dispatch_remote       │ dispatch_local     │
        ↓                       ↓                    │
   ┌────────┐              ┌───────┐                 │
   │ egress │              │ local │                 │
   └───┬────┘              └───┬───┘                 │
       │ delivery_transient    │ local_storage_      │
       ↓                       ↓   unavailable       │
  ┌──────────┐ ⟲         ┌─────────┐ ⟲               │
  │ deferred │  again    │ stalled │  again          │
  └──────────┘           └─────────┘                 │
    peer is down          storage is down            │
                                                     │
   every state above ────────────────────────────────┘
   (permanent, exhausted, invalid, startup recovery)

   success: the file is unlinked, from either door or its waiting room
```

## One way in, three ways out

**In**: `tmp`, and no transition leads back to it. Whatever arrives --
a feed, a group, a signed delivery from a peer, a post written here --
enters the same way. `tmp` is the incomplete file rather than a stage
of the journey; it is in the state type today and should leave it.

**Which door** is not a decision taken at dispatch. `Job_Kind` is in
the envelope and validated from the moment a control is published, so
the door is known before the control has moved once. It is applied at
the first move that can afford it: straight out of `ingress` when the
control is already due, which costs a delivery nothing; out of
`waiting` when its hour comes, which is the single rename a scheduled
control pays; and out of `ready`, which is where a previous version
left outbound controls and where they must still be able to leave from
after an upgrade.

**Out**, three of them:

- the control is unlinked from `egress` — it went to other instances;
- the control is unlinked from `local` — it reached readers here;
- the control reaches `terminal` and is swept seven days later.

Success leaves no record, which is worth knowing when reading the
spool: it can say what failed in the last week, not what was
delivered.

## The two waiting rooms, and why they are not one

`egress` and `local` each depend on something outside this process,
and each gets its own queue for when that thing is not there:

| door | depends on | waits in |
|---|---|---|
| `egress` | the remote instance | `deferred` |
| `local` | the storage, which on a shared filesystem is a remote machine too | `stalled` |

`deferred` also holds work that is not a delivery but could not reach
another machine: an announced post or an actor to fetch, an outbox to
collect.  The outbound HTTP layer notes, for the task running a job,
that a request failed for the remote's reason -- the name did not
resolve, the connection was refused or dropped, TLS failed, it timed
out, it answered 5xx, 408 or 429.  Such a job spends its quick retries
in `scheduling` as before; after them, instead of `terminal`, it goes
to `deferred` (`V2_Remote_Work_Transient`) and is tried again every
four hours, eighteen times, which is three days.  When its hour comes
it goes back to `ready` (`V2_Deferred_Work_Due`), not to `egress`: it
is work to do here.  Each wait and the final stop write the reason
into the envelope as `last_error`, present only when there is one.
The count, not the clock, bounds it, so `Lemma_Retrying_Is_Finite`
still holds.

Same shape, different cause, different cadence, different thing for an
operator to fix. Kept apart so that NFS being down looks like NFS
being down — every local delivery piling into one directory — rather
than mixing with peers that are merely slow.

`waiting` is neither of those. It means **not yet time** -- a control
whose hour has not come, whatever the reason: a tarpit this server
chose to apply to an opaque instance, a feed poll due at dawn, a job
somebody scheduled. It is about the clock; `deferred` and `stalled`
are about something being broken. A fault and a schedule do not belong
in one directory, because an operator reading one wants to know which
of the two they are looking at.

## Claiming: by reading, not by moving

A worker takes a control by **reading** it. The file stays where it is.
Nothing is renamed until the work is done and the outcome is known, and
then that one rename is the whole transition.

An SMTP spool has a fourth directory — `active` — and moves the message
into it while a delivery agent has it. That buys a crash-visible
distinction between "queued" and "being tried", at the cost of a second
rename per message and a recovery sweep that has to move `active` back.
We do not buy it: a crash mid-work leaves the control exactly where it
was, and the stage simply runs again. Which is the same rule as before,
now with a second reason to obey it — **every job must be safe to run
twice on the same control.**

Nothing is held in memory. Each folder has exactly one thread, and that
thread lists its folder, oldest id first, and takes the first control
that is due; nobody else reads the folder, so nobody can take the same
file. The kernel already caches the directory: a second copy in the
process could only disagree with it. One did, on 2026-10-02 — an
in-memory index of the controls drifted from the disk, the partition was
declared invalid, and it stayed stopped until a restart. An "invalid
partition" is not a folder: it was a state outside the machine with no
transition out of it, and it is gone.

**The state of a control is the folder its file is in, and nothing
else.** Every transition is one call, `Stabbypossum_FS.Durable_Move_Spool_File_Under`:
when the content changes it is replaced in place by one rename (the
state does not change), then one rename that never overwrites moves the
file. The file is in one folder at every instant. A step whose outcome
cannot be confirmed is logged at ERR and stops nothing: the file is in
one folder, and that folder's thread finds it there.

A raw control rewritten in place in `ingress` and not yet moved — the
process stopped between the two renames — is recognised by the
sanitizer, which only finishes the rename.

Which controls a stage may claim is one function,
`V2_Can_Claim (Stage, State, Due_Us, Now_Us)`:

| stage | takes | in order of |
|---|---|---|
| `V2_Claim_Sanitization` | `ingress` | arrival |
| `V2_Claim_Validation` | `validation` | arrival |
| `V2_Claim_Work` | `ready`, and `waiting` once its hour has come | due time, then arrival |
| `V2_Claim_Remote_Delivery` | `egress`, and `deferred` once its hour has come | due time, then arrival |
| `V2_Claim_Local_Delivery` | `local`, and `stalled` once its hour has come | due time, then arrival |

A stage reads **both** its door and that door's waiting room. It does
not move a due control back to the door first — Postfix does, and pays
a rename per retry for the convenience of finding every due message in
one directory. We read two directories instead, and the retry costs
nothing.

`Now_Us` is ignored by the first two: a control in ingress or validation
is not waiting for anything, so its due date says nothing about which
should go first, and arrival order is the honest one. This was three
procedures that differed only in this, each carrying its own copy of the
rule and none of them asking for it.

Delivery is two stages and not one for the same reason `deferred` and
`stalled` are two directories: a peer being down and storage being down
are unrelated faults, and a stage that could not tell them apart would
put them in the same queue again.

## What is proved, and what is not

Four lemmas in `stabbypossum_spool_helpers.ads`, proved against the table
rather than read off it. Adding a state without a way out, or removing
the reason that was its way out, fails the build instead of stranding
messages in a directory nobody looks at.

- `Lemma_Only_Tmp_Is_Initial` — no transition leads to `tmp`, so there
  is one way in.
- `Lemma_Terminal_Is_Final` — nothing leaves `terminal`, so it cannot
  quietly become a stage.
- `Lemma_Every_State_Reaches_The_End` — from every state a path to the
  end exists. Reachability, not one edge: an earlier version demanded a
  direct move to `terminal` from everywhere, which was a wheel with
  `terminal` at the hub, and would have forbidden a state whose honest
  exits go deeper in first.
- `Lemma_Retrying_Is_Finite` — every deferral counts one more attempt
  and the ceiling ends it, so a retry loop is taken a bounded number of
  times.
- `Lemma_Claimable_Is_Schedulable` — nothing a stage may claim is
  outside the worker folders.

What these do **not** prove is the IO layer: that the code moves a file
the way the table says. The in-memory index broke the machine while the
lemmas still held, because they were about the table and not about the
code. Proving the move itself is the next step.

The third says an ending is always **reachable**, not always
**reached**. What makes it eventually taken is the fourth, and that one
is about a number in the envelope rather than the shape of the machine.
They are separate on purpose.

The causes are deliberately outside all of this. Which reason ended a
control is business, and business changes; that everything which comes
in has somewhere to go and somewhere to stop must not.

## The upgrade, and the way back

An existing spool has outbound controls sitting in `ready` and
`waiting`, because that is where the previous version left them. They
are not stranded: the worker claims one, sees it has not reached its
door, moves it there, and the stage that reads that door takes it on
the same pass. Nothing is in `egress`, `local`, `deferred` or `stalled`
at the moment of the upgrade, because nothing could put a control
there before.

The way back is the part to be careful about. Roll back to a version
that does not know the four directories and any control sitting in one
of them is invisible to it -- present on the disk, absent from the
machine. A rollback is safe while the doors are empty and stops being
safe the moment they are not.

## Not done yet

**`tmp` should leave the state type.** It is the incomplete file, not a
place a control is. A file in `tmp` at an upgrade is an interrupted
publish and discarding it is correct, but that has to be a decision
somebody takes rather than a consequence of changing a type.

**Which kinds leave by the remote door is still narrow.**
`V2_Route_For_Kind` sends `Output_Job` out and `Local_Delivery_Job` in,
and calls everything else internal work. The work that talks to a
remote machine now waits in `deferred` when that machine is
unreachable (see the waiting rooms above), but it is still decided by
what failed, not by its kind: it does not leave by `egress`.

## Outside the machine

Two checks decide whether a file is created in `tmp` at all; they are
filters on the input, not states.

- **Duplicates.** A logical identity is a file, `logical/<id>` in the
  partition, naming the control that carries it. Whether it is taken is
  what the disk says of that control. Taking one is a create that never
  overwrites, so of two writers only one succeeds.
- **The entry limit.** Before a file is created for input from another
  server, the files in `tmp`, `tarpit`, `ingress` and `validation` are
  counted by reading those folders; past 10 000 nothing is created and
  the sender tries again later. There is no per-server limit.
