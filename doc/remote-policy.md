# One policy for remote instances and remote users

Status: agreed 2026-10-21, built. The two pages are Settings, Remote users
(titled "Flag remote users") and Remote instances (titled "Flag remote
instances"); both flag with the same menu. Reasons renamed
2026-10-22.

## The idea

Block, mute, nuke and defederate go away. What is left is one thing,
the tarpit, with two numbers:

- **latency**: how long a message waits before it goes through;
- **maximum**: how many messages they can send us per hour, day, week
  or month.

The aim is to take the fun out of harassment, not to cut people off.

## The two numbers

The flags hold only what comes in. What we send goes at once, whatever
the flag on the other side; only None stops it, since None on an
instance is defederation and on an account a block that severs both
ways.

**Latency**: what they send us waits.

The social graph is exempt from it. Follow, Undo Follow, Accept and
Reject pass at once.

**Maximum**: at most so many messages from them to us. A message over
the maximum waits in a queue for its turn; see below.

The maximum is one number and one period: hour, day, week or month.

**Expiry** is how long a message may wait in rate for its turn. Past
it the message goes to terminal. It is a day unless
the flag says otherwise, and nothing when the maximum is 0, since then
nothing waits. The admin sets it on the Flags page, at most 30 days.
When two rules meet, see below.

## The pages

| Who | What they see |
|---|---|
| every local user, the admin included | a page with their own rules on remote users |
| the admin only | a page with the rules on remote instances |

The user page is a table with two columns:

| User | Flag |
|---|---|
| @someone@example.org | Slow |

The instance page is the same table, for instances: when too many
users of one instance misbehave, the whole instance is flagged with the
same flags as a user.

| Instance | Flag |
|---|---|
| example.org | Chill |

A user row holds only between that remote account and the local user
who set it.

Both pages live under the settings. On each one a row can be added by
hand, by typing the remote user (`@name@host` or the actor URL) or the
instance host, and any row can be removed or changed. Adding by hand
does not need the remote profile to be open.

A user adds a flag, removes it, or changes it. The flag is a
drop-down menu with the five flags, the same on both pages, and nobody
sees or sets latency and maximum there. A row added without choosing
is Direct.

On an instance, a maximum of 0 and a latency of 30 days go together.

The profile of a remote user, where the Block and Mute buttons were,
has one link instead: **Flag**. It opens the user page from the
settings with the remote user already filled in, and the menu next to
it. The other rows are listed below, and can be removed.

For the admin, the red Nuke button on the profile becomes a red
**Limit** button. It opens the instance page, admin only, with the
instance already filled in, and the admin picks the flag.

## The five flags

A row carries one of five flags, the same for everybody and never
changed (doc/flags-five-levels.md). The numbers live in the code, in
one SPARK file.

| Flag | Latency | Maximum | Expiry in rate |
|---|---|---|---|
| Direct | none | no limit | — |
| Fast | 1 hour | 2 / hour | 1 hour |
| Chill | 1 day | 3 / day | 1 day |
| Slow | 3 days | 10 / week | 3 days |
| None | 30 days | 0 / month | — |

The Flags page, admin only, shows this table, to read.

The rows the code writes get one of the five, and the code knows them
by their origin:

| Written for | Flag | Origin |
|---|---|---|
| a block from a client app | None | `client` |
| a mute from a client app | Slow | `client` |
| an automatic block | None | `automatic` |
| Missing Host | None | `missing-host` |
| Not ActivityPub | None | `protocol-check` |
| Malformed ActivityPub | Slow | `protocol-check` |
| the unanswered follow, a failed probe | Chill | `unanswered-follow`, `probe` |

Before the five flags a row named a reason (Spam, Trolling, Client
Block and the others), a flag the admin had added (`flags/<uuid>.json`)
or numbers of its own. Such a row is still read, as the nearest of the
five: the latency first, then the maximum per day; on a tie, the
harsher; a maximum of 0 is None. At the first start every row is
written again with its flag, and the admin's flags of before go.

## When two rules meet

A message can fall under the rule on its author and the rule on the
author's instance. Then the instance's rule holds: its latency, its
maximum and its expiry. The author's rule counts only if it is a block,
a maximum of 0: a block on the account always holds, whatever the
instance's rule says.

The Bayesian score on an instance still holds only where it is harsher
than the latency.

## Purge

A row can have **Purge** ticked, on an account or on an instance,
with the flag None only: deleting somebody and keeping them out is a
block. It is for what should not stay on this server at all, found
only after it was read. Ticked with another flag, it is not saved; a
Purge already on a row with another flag -- ticked with Slow before
this rule, or carried over by a mute from a client app -- is read as
the flag alone. An unblock from a client app does not lift a None row
with Purge: it stays, the log says so at WARN, and it is removed on
this page.

A row of the instance's table or of the admin's is purged within a
minute of being saved; a row of any other user's waits until midnight,
the server's system time, when every such row still pending is purged
together, since a purge reads every object stored here. What the
account left here, or every account of the instance, is deleted:

- its posts, each the way a Delete from its server would: a tombstone
  with no text, and out of every reader's Home, groups, notifications
  and the Federated timeline;
- every copy in a timeline that shows one of its posts: a boost by
  somebody followed, a quote, a notification;
- its actors.

The row then says when: `"purged"`, seconds since 1970, shown on the
page as "purged" and the date in UTC.

From then on, while the box stays ticked, nothing of it is stored: the
row counts as a block (a maximum of 0), the spool refuses its
activities in every partition, whoever's table the row is in, and an
object of it read by a thread, a parent or a search is not written.
What the spool refused waits in terminal until that folder's
retention, at most an hour, which removes it whatever its age.

Cleared and ticked again, the purge runs again. Unticked, the row is
an ordinary row again; what was deleted stays deleted.

## Telling the other side

Status: agreed 2026-10-25, not built yet.

A flag set by hand can be told to whoever it falls on. Whether it is
told is chosen at the moment of flagging, by a check box on the page,
ticked by default. There is no setting per flag.

**A remote account flagged by a local user.** On "Flag remote users",
next to the menu, a box "Tell them". When it is ticked, the local user
sends the flagged account one direct message, from the user's own
account. With a maximum above 0:

> @someone@example.org This is an automatic notice from
> @uriel@x.keinpfusch.net. I have flagged your account as "Slow".
> On x.keinpfusch.net this means: what you send me waits 4 days before
> it reaches me, and what I send you waits as long; at most 3 of your
> messages a day reach me, the others wait their turn; a message that
> cannot get through within 1 day is dropped. Nothing is refused: it is
> slowed down. This concerns only you and me.

With a maximum of 0:

> @someone@example.org This is an automatic notice from
> @uriel@x.keinpfusch.net. I have flagged your account as "Harassment".
> On x.keinpfusch.net this means that nothing you send me reaches me
> anymore, and nothing of mine reaches you. The follows between us have
> been removed. This concerns only you and me.

**A remote instance flagged by the admin.** On "Flag remote
instances", a box "Report to their admin". When it is ticked, a
report goes to that instance: a `Flag` activity, the same that
Mastodon sends when a report is forwarded. It is sent by the
instance's own actor, the local `relay` account; if there is none, by
the admin's account. This is the only case in which we send a report.
With a maximum above 0:

> Automatic report from x.keinpfusch.net. Its administrator has flagged
> the whole instance example.org as "Flood". From now on, what your
> users send to ours waits 4 days, at most 7 messages a day get
> through, and a message that cannot get through within 1 day is
> dropped. This is a notice, not a request for action.

With a maximum of 0:

> Automatic report from x.keinpfusch.net. Its administrator has flagged
> the whole instance example.org as "Spam". From now on nothing from
> your instance reaches ours, and nothing of ours reaches yours. The
> follows between our users have been removed. This is a notice, not a
> request for action.

No contact is given. The texts are in English; translations come
later.

The `Flag` has to name at least one account of theirs, or Mastodon and
the others drop it. It names, in this order: their instance actor, as
the protocol finds it; or else the admin their nodeinfo names
(`metadata.staffAccounts`). An instance that has neither does not
speak ActivityPub as it should: no report is sent, and its row becomes
"Not ActivityPub", a built-in flag that blocks it entirely (30 days, a
maximum of 0).

A server that is there but busy is not one with nobody to report to.
When the search finds no account and some answer on the way was a 429,
a 5xx or a timeout, the busy server said nothing about who is there:
no report is sent, the log says so as a warning, and the row stays as
the admin set it, never "Not ActivityPub". Only a search where every
answer was a real one, and none named an account, counts as nobody.

**Delivery.** Each message is sent once, straight away. If the other
side does not take it, it is not retried, and the log says so.

**When.** Only for a flag set by hand: added, or changed to another
flag, once per change. Rows the code writes (an automatic block, the
unanswered follow, the protocol check, conversions, a block or a mute
from a client app) never send anything. Removing a flag sends nothing.

**A maximum of 0.** These messages go even when the flag is a block:
they are sent once, at the moment of flagging, and are the only
exception to "nothing reaches a blocked side".

## Clients

Mastodon clients still send block and mute through the API, and they
are flags like any other:

| The app sends | The row becomes |
|---|---|
| block | None |
| unblock | Direct, if it was None; anything else is left as it is |
| mute | Slow, unless it is None (a mute never softens a block) |
| unmute | Direct, if it was Fast, Chill or Slow; None is left |

What the apps read back: the blocked list and `blocking` are the
accounts on None; the muted list and `muting` are the accounts on Fast,
Chill or Slow. Hiding an account's boosts went with the five flags.

The Block and Mute buttons leave the web UI.

## What stays

- The Bayesian tarpit stays, on instances only. It acts only where it
  is harsher than the row already there, number by number.
- The count of failures that makes a host missing stays (see Missing
  Host below); its folder of dead hosts became rows.

## What goes

The code and the pages for all of these go away:

- nuke and unnuke;
- the opaque instances and their Pass and Nuke buttons;
- the automatic instance block;
- the account block and mute lists, and the Block and Mute buttons.

## Conversion

Every old file that blocks, mutes or nukes becomes a None row. This covers users and instances alike, and the automatic
blocks too.

The conversion happens when the code finds such a file. It writes the
new row first, and only then removes the old file. The old file is
never read for anything else.

If the new row cannot be written, the old file stays where it is and
the failure is logged at ERR. The next pass tries again.

## Counting and timing

What comes from someone with a row, and what goes to them, goes
through two queues, both folders of the spool, the maximum first:

1. **rate**: the message comes here as it arrives. At most the maximum
   is let on per window, per sender coming in and per receiver going
   out, oldest first; a message let on is counted. The others wait
   their turn, for at most the expiry. The window slides and ends now:
   the last hour, 24 hours, 7 days or 30 days.
2. **tarpit**: a counted message waits out what is left of its
   latency, counted from the moment it entered the spool, and then
   goes on. It is marked as counted, so it is not counted twice.

The maximum comes first so that what the maximum will never let on is
not kept for the length of a latency, which can be weeks, only to be
thrown away when it reaches rate. A message held in tarpit before this
order was the rule carries no mark, and when its latency is over it
goes through rate as it used to.

A row with a latency and no maximum only holds the message in tarpit.

A maximum of 0 is the exception: nothing passes, and the message goes
straight to terminal; a block that comes while a counted message waits
in tarpit stops it too. A message that waited in rate past its expiry
goes to terminal as well.

The queues have no limit of their own.

The social graph (Follow, Undo Follow, Accept, Reject) skips both
queues, but not a maximum of 0: from a blocked account nothing passes,
and to it nothing goes. Not even the Reject and the Undo Follow that
end the follows when the row is written: the follows end on our side
only.

Going out, a recipient under a block gets nothing, and everybody else
gets the copy at once, at the shared inbox of their instance. What
another instance shows its own users, once a copy has arrived, is up to
its own policy.

Some messages, a Follow, an Undo or an Accept, are sent at once rather
than through the spool. The same rule holds there: under a block they
are not sent.

## The unanswered follow

The three-day hold on an account that leaves our Follow unanswered
becomes a row in the table, and `tarpit-accounts/` goes away. The table
handles everything.

The row goes on the page of the local user whose Follow waits: Chill. It stays there; the user or
the admin removes it by hand. Removed by hand -- on the page, or with an
unmute -- it does not come back for the same Follow: `excused/` in the
user's folder keeps its id. A new Follow to the same account counts anew.

Nobody follows themselves. A Follow of oneself is refused; one stored
before that rule goes away at the next six-hourly check, with the row it
left.

## Follows

A row with a maximum of 0 is a block: it removes the follows in both
directions between the two sides, on our side; the other side is not
told. Every night a pass removes any
follow left under such a row.

Removing the row gives the account back: its messages pass again. The
removed follows are not put back by us; either side can follow again.

## Automatic rows

- **Probe:** the instance probe stays, but its only output is a row in
  the table: when it fails, the instance gets Chill.
- **Rejected by them:** a remote user who blocks one of our users, a
  follow that fails, or three refused deliveries give a None row, origin
  `automatic`, on that local user's page.
- **Unanswered follow:** see above.

## Protocol check

A domain can answer on 443 without speaking ActivityPub: a server turned
into a blog, a domain that changed hands, an implementation still in
development. Whether it speaks the protocol is judged from the requests
every ActivityPub server must answer: an actor's document, an object
that server pointed us to, and a delivery to an inbox.

- **Good:** a 2xx whose body is an ActivityPub document, or a delivery
  taken.
- **Bad:** a 2xx whose body is something else (HTML, text, JSON that is
  not a document), or an inbox that answers 404, 405 or 410.
- **Not counted:** timeouts, 5xx and 429, which are the network or the
  load; 401 and 403, which are authorized fetch; a 404 or 410 on a post,
  which was deleted; a refusal of the message itself, such as Lemmy's
  400 for a post outside its communities.

Requests we can do without, such as counting an actor's collections,
are not evidence: garbage in their answer is logged at debug.

Each domain keeps its outcomes by day for a week, in its own file
(`protocol-health/<md5 of the host>.json`). Once it has at least 30 of
them on at least 3 days:

- none good (Not ActivityPub): None;
- more than one in ten bad (Malformed ActivityPub): Slow;
- otherwise nothing.

The row goes on the instance's table with origin `protocol-check`. It
is not an automatic row: it stays until
somebody removes it, so an instance that grows up can be let back in. A
domain that already has a row is never touched, and nothing is sent to
it.

## Missing Host

A host that does not answer at all for days, for its own reason (no
name, no route, refused, TLS, timeout, 408, 429 or 5xx), gets a
"Missing Host" row. Each failure opens or extends a suspicion, one file
per host in `dead-instance/suspect/`; any other answer, a 404 or a 403
included, ends it. A suspicion that lasts the threshold (3 days by
default) becomes the row.

The row is None, with origin `missing-host`, which is how the code
knows it; it stays until somebody removes it. While it stands nothing
is sent to the host and nothing is asked of it: deliveries are not
queued, and their receipts say `failed`. As every None, what the host
sends is stopped and the nightly pass ends the follows; removing the
row lets it back, and either side can follow again.

A host that already has a row of any kind keeps it. The register of dead
instances this replaced, with its weekly probe and its page, is gone;
at the first start its dead hosts became Missing Host rows.

## Conversion of the remaining stores

| Old store | New row |
|---|---|
| `<user>/blocked/`, `<user>/muted/`, `<user>/auto-muted/` | None, on that user's page |
| `<user>/limited/` (hide boosts) | Slow |
| `block/`, `auto-block/` | None, instance page |
| `opaque-instance/` | Chill, instance page |
| `tarpit-accounts/` | Chill |

`instance-policy/`, `instance-policy-trigger/`, `instance-policy-pass/`
and `<user>/account-health/` are deleted: they are evidence and
counters of the old system, not decisions.

## Import and export

Export writes the table as it is. Import turns the Mastodon block list
into None rows and the mute list into Slow rows.

## Rows are kept

The table is the only place a tarpit decision is taken, so a row is
permanent. No automatic event ever deletes one.

The events that used to lift a decision now resurrect its row instead:

- an Undo(Block) from the remote user who had blocked ours;
- a delivery accepted after refused ones or a failed follow;
- an instance probe that goes well.

A resurrected row stays in the table, shown as "resurrected", with
latency 0 and a maximum of 65535 / day.

Rows are deleted only by hand, from the web UI: for example when the
instance closes or the remote account is gone.

