# Five flags

Status: built on 2026-11-24, with the federated user
(doc/federated-user.md).

## The rule

A flag is one of five, the same for everybody, never changed:

| flag   | tarpit (latency) | rate (maximum)   | expiry in rate |
|--------|------------------|------------------|----------------|
| Direct | none             | no limit         | —              |
| Fast   | 1 hour           | 2 an hour        | 1 hour         |
| Chill  | 1 day            | 3 a day          | 1 day          |
| Slow   | 3 days           | 10 a week        | 3 days         |
| None   | 30 days          | 0 a month        | —              |

A row (on an account in a user's table, on a host in the instance's table)
carries one of the five and nothing else about its numbers. There is no
reason text: a user takes a decision, and it has to be easy.

The default is **Direct**: a row added without choosing a flag, and the
first entry of the menu, is Direct.

The Flags page shows this table, to read. Nothing on it can be changed.

The Purge box stays on the row, as it is.

## What goes

- The administrator's added flags (flags/), their UUIDs, renaming, export and
  import (built in STILETTO, 1.4.31).
- The fifteen built-in reasons and their numbers.
- Numbers of a row's own (latency, maximum, period, expiry on the row).
- The reason menu becomes a menu of the five.

## What the code wrote, and now writes

The code itself writes rows; they get a flag of the five, and what the code
needs to recognise them by is the row's `origin`, which every row already
has.

| written by the code for         | flag  | recognised by            |
|---------------------------------|-------|--------------------------|
| a block from a client app       | None  | its flag (see below)     |
| a mute from a client app        | Slow  | its flag (see below)     |
| an automatic block (Antisocial) | None  | origin as today          |
| Missing Host                    | None  | origin `missing-host`    |
| Not ActivityPub                 | None  | origin `protocol-check`  |
| Malformed ActivityPub           | Slow  | origin `protocol-check`  |
| Unresponsive (follow, probe)    | Chill | origin as today          |
| Boost Spam (hide boosts)        | Slow  | — (hiding boosts goes)   |

## What a client app does (the Mastodon API)

Block and mute from a phone are flags like any other:

| the app sends | the row becomes                                         |
|---------------|---------------------------------------------------------|
| block         | None                                                     |
| unblock       | Direct, if it was None; anything else is left as it is |
| mute          | Slow, unless it is None (a mute never softens a block) |
| unmute        | Direct, if it was Fast, Chill or Slow; None is left    |

Only block and unblock set or lift None.

What the apps read back: the blocked list and `blocking` are the accounts on
None; the muted list and `muting` are the accounts on Fast, Chill or Slow.

## Migration

At start, once: every row and every added flag is put on the nearest of the
five by its numbers -- the latency first, then the maximum per day; on a tie,
the harsher. A maximum of 0 is None. The added flags' files go once every row
that named them is moved.

A row that names nothing known (a flag file that cannot be read, a
damaged row) is read as None and left as it is; the administrator's
flags stay until every row is moved, and the next start tries again.

**No rollback.** A release before this one reads `"flag":"Slow"` as an
unknown flag, and an unknown flag was a block: every row, Direct and
Missing Host included, would hold as a block. Going back means restoring
`policy/`, `user/*/policy/` and `flags/` from before the upgrade.

## Tests

Unit: the nearest-of-five rule on the boundaries and on a tie; the migration
of a row of each kind (built-in, added flag, numbers of its own, client mute,
Missing Host). Smoke: the Flags page shows the table and no form; the reason
menu has the five; a row on each flag holds as its table says.
