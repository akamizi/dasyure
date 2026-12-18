# Timelines as Maildirs

Each local timeline is a folder of messages, delivered the way an SMTP
server delivers mail into a Maildir. A post seen by three timelines is
three files, one in each folder. No file is shared between jobs, and no
file holds state for other files: each copy knows its own state, from
the folder it sits in and from its name.

This replaces the earlier store:

- `local-delivery-state-v1/` (`meta.json`, `pending.json`, `ACTIVE`,
  the `entries/`, `objects/` and `keys/` index);
- `local-delivery-journal-v1/`;
- `local-delivery-reservations-v1/`;
- `timeline-v1/` (`head.json`, `pages/`, `watermark.json`).

Those kept counters and pages that every job rewrote, and a second copy
of what the entries already said. The two copies drifted apart: 8,166
entries in the pages against 12,616 stored, so the purge never saw
4,400 posts. Because every job wrote the same counters, the store also
needed one worker per folder, and one Home with a backlog held every
other timeline for hours.

User data is not messages and stays where it is: `user.json`, profiles,
keys, avatars, settings, lists and markers. So does `object/`, the copy
of remote posts and actors that federation fetches; it is not a
timeline.

The Mastodon API and the web UI do not change. The package
`Dasyure_Local_Delivery` keeps the procedures they call, and only
what is under them changes.

## Layout

```
<root>/maildir-v1/<timeline>/
    tmp/                 a copy being written; renamed away when complete
    new/0001/ … 0002/    delivered copies
    cur/0001/ …          seen copies: notifications a client cleared
    gone/0001/ …         tombstones: deleted copies, kept for a while
```

`<root>` is the user's folder for `home`, `notifications`, `groups` and
`authored`, and the instance folder for `federated`.

`new`, `cur` and `tmp` mean what they mean in Maildir. A copy is
delivered to `tmp`, then renamed into `new`. Clearing notifications
renames them from `new` to `cur` (asynchronously, through the local
worker). Deleting a copy renames its tombstone into `gone`, which Maildir
lacks: a tombstone stops a late or stale delivery of the same post from
bringing it back.

Each state folder is split into numbered folders, `0001`, `0002`, …,
holding at most 1,000 files each. A new copy goes to the lowest-numbered
folder that has room, so folders emptied by the purge fill again. The
order of a timeline comes from the file names, not from the folders.

## The name

```
<arrival>_<posted>_<entry md5>_<object md5>_<kind>_<version>.json
1793188865450805-000_20260912T101500Z_0c1f…_9ab3…_status_1793190000000000-000.json
```

| field | meaning |
|---|---|
| arrival | the entry key: when the entry came into this timeline. It gives the order. |
| posted | the post's `created_at` in UTC, or `0` when it has none |
| entry md5 | MD5 of the entry identity (the activity, for a notification) |
| object md5 | MD5 of the object the entry shows |
| kind | `status`, or `notification-<type>` with `_` written as `-` |
| version | the mutation key of this copy; a newer copy has a later one |

Everything except the projection and the counters is in the name. As a
result, these can be done by listing names, without opening a file:

- **the order of a timeline**: sort the names by arrival;
- **how many posts are live**: count the names in `new` and `cur`;
- **which copy is current**: the one with the latest version;
- **whether an entry is here, and its state**: the names carrying its
  md5, and the folder they are in;
- **what the purge removes**: the names whose earlier date, posted or
  arrival, is older than the user's days.

## Operations

All writes to one timeline are made by the local worker in spool order:
deliveries, counter deltas and deletes are local-delivery jobs, while
clearing notifications and the retention purge are local action jobs. The
HTTP request and the maintenance task only publish the job and answer
without listing or changing the timeline themselves.

**Deliver (upsert).** Look for a copy with the same entry md5 in `new`,
`cur` or `gone`.

- If there is none, write the file to `tmp`, then rename it into `new`.
- If there is one, the existing decision rule applies: an older version
  is stale, the same version is a replay, a newer version replaces it.
  A replacement is written to `tmp`, renamed into the folder the old copy
  was in (into `new` if the old copy was a tombstone), and then the old
  copy is removed.
- The arrival of an existing copy wins: a second delivery keeps the
  position of the first.
- A different object under the same entry is a conflict. So is another
  entry at the same arrival.

**Counter delta (star, reblog, reply).** Only a live copy takes one. The
merged copy is written as a new version, and the old one is removed. A
delta for an absent or deleted copy is stale, as before.

**Delete.** The tombstone, an empty projection, is written to `tmp` and
renamed into `gone` under the delete's version; the live copy is then
removed. A delete for an entry that is not here still leaves a
tombstone, so a late Create cannot resurrect it.

**Read a window.** List the names of `new` and `cur`, or `new` alone for
notifications. Keep the newest version per entry, sort by arrival
newest first, skip what the cursor has already given, and open only
the files the window returns. The cursor is the arrival key of the last
item, signed as before. The ETag digests the names returned, so an edit
or a counter changes it.

**Clear notifications.** The request enqueues a local action job; the
worker renames every file in `new` into the same-numbered folder in `cur`.

**Dismiss one notification.** Unchanged: it publishes a delete through
the spool.

**Purge.** The maintenance task enqueues one local action job per
timeline. The worker lists the names of `new` and `cur`; an entry whose
earlier date, posted or arrival, is older than the user's days is
expired. Only the expired files are opened, to learn their object, and a
delete is published for each through the spool. The purge itself writes
nothing in the timeline. Tombstones in `gone` older than 7 days are
removed directly, as their own names show.

**A crash.** A file left in `tmp` is incomplete and is removed at
start-up. A crash between renaming a new version in and removing the
old one leaves two versions; the read keeps the newer, and the next
delivery for that entry removes the older.

## Migration from the earlier store

The migration runs at start-up, in the background, one timeline at a
time. It reads the earlier files and never changes them. Once a
timeline's Maildir is ready, its earlier folders are removed, and then
their parents, once nothing else is in them. Since 1.3.1 a build before
1.3.0 finds no store: there is no going back past that version.

For one timeline:

1. Create `maildir-v1/<timeline>.migrating/`. Its presence means
   "migrating", as a folder state.
2. Collect the live items from the pages (`head.json` and
   `pages/*.json`). They hold the counters merged into each post.
3. Collect the entries from `local-delivery-state-v1/<timeline>/entries`,
   the record of what is stored:
   - a tombstone becomes a copy in `gone`, unless its delete is more
     than a week old, the age at which the purge would remove it anyway;
   - a live entry missing from the pages becomes a copy in `new` when its
     record carries a projection, and is logged and left out when it
     carries only a counter;
   - a live entry present in the pages takes its item from the pages.
4. Write the copies newest first. A file that already has its name is
   left alone, so a migration interrupted by a crash goes on where it
   stopped. Notifications at or below the earlier clear watermark go to
   `cur`, the rest to `new`.
5. Remove `maildir-v1/<timeline>.migrating/`. The timeline is now ready.
6. Remove the timeline's folders in `local-delivery-state-v1`,
   `local-delivery-journal-v1`, `local-delivery-reservations-v1` and
   `timeline-v1`. A folder that cannot be removed is logged as an error,
   and the next start-up tries again.

While a timeline migrates:

- the local worker does not take its jobs, which wait in the spool in
  their order;
- a lookup answers "not recovered", which the callers already treat as
  "try again later";
- the API reads what has been written so far, newest first, so the
  newest posts show at once.

A timeline with no earlier store is ready from the start.

## Tests

- **The name codec**: format and parse round-trip; names with no posted
  date; the `_` in a notification type.
- **Apply**:
  - deliver, replay, stale, update, delta, delta on a tombstone;
  - delete and a late upsert;
  - a conflict;
  - a crash left between the rename and the removal.
- **Read window**: order, cursor, limit and has-more; notifications
  before and after a clear; the ETag changes after a counter.
- **Purge**: by posted date and by arrival; tombstone expiry; only
  expired files are opened.
- **Migration**: from a store built by the earlier code, including
  entries missing from the pages, tombstones, a delta-only orphan and a
  watermark. A migration interrupted half way, then resumed.
- **Upgrade path**: the smoke test starts the earlier build, delivers,
  stops, starts the new build, and checks that the API shows the same
  timeline.
