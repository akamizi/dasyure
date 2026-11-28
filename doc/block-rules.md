# Blocks, proved

Status: spec agreed on 2026-11-28 (decisions on Purge, rows of the code,
Undo Block and follows to a blocked account the same day); built.

Every decision about a block is made in one place, by SPARK functions
proved with gnatprove; the code around them only reads and writes
files, and logs every failure at ERROR with its reason. The guardian
checks that no code path decides about a block anywhere else.

A block is a row with the flag None (doc/flags-five-levels.md): on an
instance it is defederation, and it holds for everybody; on a remote
account, on a user's own table, it holds for that user only.

## The invariants

1. **Coming in.**
   - The federated timeline is one, the same for everybody. A message
     enters it or not by the instance rows alone; a user's rows never
     change what is in it.
   - A user's own things (Home, notifications, direct messages,
     mentions) never receive anything from an account or an instance
     that is None for that user. This is decided once, when the
     message comes in, in the user's partition.
   - Purge on a user's row cleans and stops that account for that
     user only. Purge for everybody, the federated timeline included,
     is the administrator's: on an instance row, or on a row of the
     administrator's own table.
     When the rows cannot be read the check fails open (the message
     is taken in) and says so at ERROR.

2. **Going out.** Nothing is ever sent to an account or an instance on
   None. The other flags hold only what comes in
   (doc/remote-policy.md).

3. **A Block that comes in.** Recording it has an explicit outcome:
   recorded, already there, ignored with a reason, or failed with a
   reason. It is never a silent temporary error. The same Block twice
   leaves the same state. The None it writes stays until a person
   removes it: an Undo of the Block does not lift it.

4. **Rows of the code and rows of a person.** Block from an app writes
   None; unblock lifts only None. A row written by the code may only
   make a person's row harsher (None over a person's Slow, say), never
   lighter, and never removes it. The None that replaced it is the row
   from then on: an unblock removes it whole, and the Slow before it is
   not kept (no history of rows).

5. **The social graph.** After a block the follows both ways end, and a
   Follow that comes in from the blocked side is refused. A Follow a
   user sends to an account they blocked is left as today: recorded
   here, never sent.

6. **The exact form of a Block.** A Block is applied only when, compared
   character by character:
   - `type` is `Block`;
   - `actor` is the owner of the key that signed it;
   - `object` is the id of a local user, or one of its known aliases;
   - `id` is a URL on the actor's host.

   Anything else is refused with its reason, before anything is
   written. This is against Blocks made to fail on purpose.

   A Block naming a `target` that is a community followed, or a Group
   known here, and sent by that community itself, is a ban: the
   community is left. A moderator's ban counts when the community
   announces it: the Announce signed by the community, and the Block's
   target that community. Nobody else can make a user leave a
   community, an account on the same host included.
   Any other Block naming a target is refused, with nothing written.
   A recorded block and a ban that left a community notify the user as
   usual.

   A forged Block -- signed by someone else than the actor it claims,
   or with its id on another host -- is told to the user with a
   notification of its own, `block_attempt`, under the name of who
   signed it; when it claimed another actor, that name too
   (`instance_claimed_actor`). The web UI shows it in bold red; apps
   that do not know the type show it plainly or not at all. One a day
   for each signer, the day and the date shown of this server's clock.
   A well-formed Block refused for its target (a moderator's copy of a
   ban, a site ban) is a real act, never called forged: it is only
   logged.

## The federated timeline as each user sees it

The federated timeline is not censored by users: what is illegal is
reported to the administrator, who stops it for everybody. A user's
blocks only mark what that user sees:

- A post by an account the reader has on None, or boosted by one,
  carries the standard `filtered` field with the action `warn`. Apps
  show it covered, with a button to see it anyway; the web UI shows it
  the same way.
- Nothing is removed. An instance on None lets nothing in, so there is
  nothing to mark.

The marks are not worked out on every read. Each user has a view on
disk, `user/<uid>/federated-view/`: one empty file per marked entry,
named after the id the entry is served with. Reading pages the
federated timeline as it is and asks, for each entry, whether its file
is there. How far each view has got is held by the worker in memory;
after a restart every view is built again at the user's first request.

One background worker keeps the views of the active users up to date:

- A user is active from the first request, web or app, until 30
  minutes without requests, or until logging out of the web UI.
- When an entry comes into the federated timeline, the worker marks it
  for each active user and adds it to their views.
- When a user's table of rows changes (a block, an unblock, any row),
  the worker rebuilds that user's view. The table's folder time is in
  seconds, so a view built in the same second as a change is built
  once more at the next pass.
- When a user comes back after a pause, the worker catches up from
  where the view stopped.
- The worker passes every 15 seconds; with nothing new in the
  federated timeline and no table changed, a pass reads only the
  timeline's file names.
- Marks of entries the federated timeline dropped are removed once
  they fall past its length; one left for an entry that is gone is
  never read, since reading starts from the timeline.

## Home timeline filters

`GET /api/v1/timelines/home` takes the four parameters of Mastodon 5:

| Parameter | When true, leaves out |
|---|---|
| `exclude_direct` | direct messages |
| `exclude_reblogs` | boosts |
| `exclude_quotes` | posts quoting another post |
| `exclude_replies` | replies to somebody else; a reply to oneself (a thread) stays |

Missing or false changes nothing. They combine.

## Tests

- Every invariant is a Post condition of a SPARK function, proved.
- Unit tests for the worker: a view built, caught up after a pause,
  rebuilt after a block, an entry dropped.
- The smoke:
  - a user blocks an account and still sees its posts in the federated
    timeline, marked `filtered` / `warn`; another user sees them
    unmarked;
  - a Block of every wrong form is refused with its reason;
  - each Home filter.

## Not in this

- Sign-up from apps (`prompt=create`): dropped.
- Threads keep what they do today.
