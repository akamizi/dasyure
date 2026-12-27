# Audience: public posts to the servers we know

Status: agreed 2026-12-20, built in 1.4.35.

Who wants a post at once follows its author. Everybody else gets it on a
best-effort basis: when the door has nothing else to do.

## What it is for

A public post goes, as today, to its author's followers, to the accounts
the author follows, to the groups it is sent to and to the actors it
mentions or answers. That is the social network, and it is not touched.

Since 2026-11-20 (b110d2f6) nothing else is sent, so a public post and a
followers-only one reach nearly the same servers. Audience brings back
the difference: a public post also goes to the shared inbox of up to
1024 servers we know and that answer us.

## What goes to audience

- Posts and replies written on this instance, with visibility *Public*.
- The Delete of such a post. Not its Update: an edit stays with the
  followers (owner, 2026-12-20).

Not boosts, not *Unlisted*, not followers-only, not direct. A poll is
followers-only (owner, 2026-12-20), so it is not for audience either.

A feed account (RSS or Atom, [feed-actors.md](feed-actors.md)) posts in
public (owner, 2026-12-26), so its posts go to audience too.

## The servers

Three folders under `basedir/audience`, outside the spool, one file per
server, named after its host (lower case), holding its shared inbox:

- `new/`: servers met and never tried. A server is met when we fetch an
  actor of it that names a shared inbox (a follower, an account
  followed, someone mentioned, the author of a post we read), on its own
  host: the URL we fetched, the document's id and its shared inbox are
  on one host, or nobody is met. The file's
  time is when it was met.
- `failed/`: servers that refused a copy or did not answer. The file's
  time is when.
- `active/`: servers that took the last copy we sent them. At most 1024.

`new/` and `failed/` together are the servers we know.

A server is in one of the three folders:

- **In:** a copy accepted (2xx) by a server of `new/` or `failed/` moves
  it to `active/`, with one rename, if `active/` holds fewer than 1024.
- **Out:** a copy refused or not answered writes the server's file in
  `failed/`, so its time is the failure, and removes it from where it
  was.
- **Never:** the host of this instance, a server with a None row (a
  block, Antisocial, Missing Host, Not ActivityPub). Such a server is
  skipped when the recipients are chosen; its file stays.

`new/` and `failed/` keep at most 4096 files between them; past that, the
server that failed longest ago goes first, then the one met longest ago.

Nothing else is kept: no shared file, no list in memory. The times are
the files' own, so choosing the recipients reads names and times, and
the contents only of the servers chosen.

## The recipients of one post

When a public post (or its Delete) is put out, the social
recipients are chosen as always, and then one control per door is
queued: four in all, each carrying the post, its door (`"door"`, 0..3)
and the hosts the social network took it to (`"reached"`, at most 4096
and 128 KiB). Nothing
reads the registry there, so the thread that puts the post out pays four
writes for audience, whatever the number of servers.

The door's thread chooses, when it sends:

1. every server of `active/`;
2. while fewer than 1024 are chosen, servers of `new/`, met longest ago
   first, then servers of `failed/`, failed longest ago first;
3. less every server in `reached` and every server that is never sent
   to;
4. of those, the ones behind its door (lanes 2k and 2k+1, by the host).
   The 1024 are counted over all four doors by name, so a door reads the
   file and policy row of its own servers only. The four doors run at
   once and move servers between the folders as they answer, so the
   count can be off by a few: best effort.

Door 0 also keeps `new/` and `failed/` within 4096 before it chooses:
the thread that meets a server pays only a stat or three and one write.

It sends the post to each in turn, once, to its shared inbox, signed
draft-cavage: no capability probe, and nothing noted about the server
anywhere -- not the dead-instance register, not the recent timeouts
the lanes read, not the protocol checks. Its names take at most two of
the eight resolver tasks, counting those still stuck in a lookup it gave
up on; past that the door waits for a place, within the lookup's five
seconds, and only then counts the server as not answering (`failed/`).
Its names that do not resolve are logged at debug.

## The queue

Four new folders in the spool, `audience-0` .. `audience-3`, each with
its own thread, `Audience_Workers (k)`: the doors of audience, beside
the eight lanes and never in them. A server always goes through the
same door.

| state n | job | state n+1 | rule |
|---|---|---|---|
| `ready` | `Ready_Worker` | `audience-k` | an audience control |
| `audience-k` | `Audience_Workers (k)` | `terminal` | it waited three days |
| `audience-k` | `Audience_Workers (k)` | `terminal` | the post was deleted while it waited |
| `audience-k` | `Audience_Workers (k)` | `sent` | sent to the door's servers, whatever they answered |
| `audience-k` | `Audience_Workers (k)` | `terminal` | an error |

- **Best effort.** Audience has its own doors and threads: it never
  waits for the lanes, never writes to them, and they never wait for it.
  Who wants a post at once follows its author.
- **One try.** No `deferred`, no retry, no delivery receipt, nothing
  held against the server but its move to `failed/`: not even the
  dead-instance register sees these requests. Any error, an exception
  included, ends the control in `terminal`; the table allows nothing
  else out of an audience door (`Lemma_Audience_Is_One_Try`).
- **In order.** A door takes its controls oldest first, and a server is
  always behind the same door, so the Delete of a post never
  goes before the post.
- **Withdrawn.** A Create whose post is no longer stored, or
  is a Tombstone, is not sent: the author took it back. The door asks
  before every server, so a post deleted in the middle of a turn goes
  no further, and the control ends in `terminal`.
- **Three days.** A control that has waited three days goes to
  `terminal` (one INFO line, `queue.audience expired`), which deletes it in its own time. So every control reaches
  `sent` or `terminal` within three days and one turn of its servers.
- **Twice, rarely.** If the process stops in the middle of a door's
  turn, the control is sent again from the start at the next one. A
  parent put out again while its controls are queued does not queue
  them twice (their logical id is the parent's and the door's).
- A control queued before this release has no `"audience"` field and
  goes to `egress-k` as today. There is no rollback past this release:
  an older binary does not read the audience doors.

Thirty-two rules become thirty-six, thirteen folders and threads become
seventeen.

## Known limit

A Delete goes to the servers chosen at that moment. A server that took
the post and has since gone to `failed/` gets the Delete only if it is
chosen again among the 1024.
