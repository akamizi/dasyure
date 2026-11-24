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

**Latency** works both ways: what they send us and what we send them
both wait.

The social graph is exempt from it. Follow, Undo Follow, Accept and
Reject pass at once, in both directions.

**Maximum** works both ways too, counted apart in each direction: at
most so many messages from them to us, and at most so many from us to
them. A message over the maximum waits in a queue for its turn; see
below.

The rules are symmetric: whatever happens to what comes in happens to
what goes out. In a quarrel, every answer waits the latency on the way
there and on the way back.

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
| @someone@example.org | Trolling |

The instance page is the same table, for instances: when too many
users of one instance misbehave, the whole instance is flagged with the
same flags as a user.

| Instance | Flag |
|---|---|
| example.org | Spam |

A user row holds only between that remote account and the local user
who set it.

Both pages live under the settings. On each one a row can be added by
hand, by typing the remote user (`@name@host` or the actor URL) or the
instance host, and any row can be removed or changed. Adding by hand
does not need the remote profile to be open.

A user adds a flag, removes it, or changes it. The flag is a
drop-down menu with every reason and every flag the admin added, the
same on both pages, and nobody sees or sets latency and maximum there:
a flag takes its numbers from its reason, or from the Flags page.

A row written with numbers of its own, by the code or by an older page,
keeps them, and shows its reason, until somebody picks a flag for it.

On an instance, a maximum of 0 and a latency of 30 days go together.

The profile of a remote user, where the Block and Mute buttons were,
has one link instead: **Flag**. It opens the user page from the
settings with the remote user already filled in, and the reason menu
next to it. The user picks what they hold the account guilty of and
adds the row. The other rows are listed below, and can be removed.

For the admin, the red Nuke button on the profile becomes a red
**Limit** button. It opens the instance page, admin only, with the
instance already filled in, and the admin picks the flag. Instance
rows made by the code carry a built-in flag the admin can change:
"Unresponsive" for a failed probe, "Antisocial" for a converted block.

## Reasons

Each reason gives its row a latency and a maximum. The table lives in
the code, in one file, so it is easy to change.

The weights follow one question: does the harassment live on speed or
on volume? Speed gets a longer latency, volume a lower maximum. Where
one message is enough to do harm, the maximum is 0.

| Reason | Latency | Maximum |
|---|---|---|
| Spam | 10 days | 10 / week |
| Trolling | 96 hours | 3 / day |
| Advertisement | 3 days | 3 / week |
| Propaganda | 7 days | 1 / day |
| Harassment | 14 days | 1 / week |
| Phishing | 30 days | 0 |
| Illegal Content | 30 days | 0 |
| Antisocial | 30 days | 0 |
| Boost Spam | 15 days | 3 / day |
| Client Block | 30 days | 0 |
| Client Mute | 30 days | 0 |
| Unresponsive | 7 days | 10 / day |
| Not ActivityPub | 30 days | 0 |
| Malformed ActivityPub | 20 days | 1 / week |
| Missing Host | none | no limit |

Every reason is in the menu. "Antisocial" marks the rows converted from
the old block lists and the ones the code writes when a remote account
turns us away. "Boost Spam" marks the rows converted from the old
hiding of boosts. "Client Block" and "Client Mute" are the rows a block
or a mute from a client app creates. "Unresponsive" is the unanswered
follow, below, and what a failed probe writes on an instance: both are
a side that does not answer.

Until 2026-10-22 the rows were stored with other names: "block",
"limited", "client block", "client mute", "unanswered follow", "probe
failed", "Probe Failed" and the lower-case forms of the others. Those files are still read, with the
new name.

## Flags added by the admin

The twelve reasons above are built in and stay. The admin can add
more from Settings, Flags, a page only the admin opens: each added
flag has a name, a latency and a maximum, and the admin can change
its numbers or remove it. The page lists only the added flags, not the
built-in ones.

- A flag is a UUID and its numbers; the name is only what a person
  reads. The built-in flags have fixed UUIDs, the same on every
  Stabbypossum, and their names and numbers cannot be changed. An added
  flag gets a random UUID when it is made.
- A name is printable text, in any alphabet, with signs such as § or
  parentheses, at most 40 characters, with single spaces between words.
  The comma and the double quote are refused: they would split the
  CSV line of the export. A name already shown by a built-in flag or
  by another added one gets "-2", "-3" and so on; ASCII letters are
  compared in any case. The name of an added flag can be changed on
  the page, and every row that carries the flag shows the new one.
- Each flag is one file, `flags/<uuid>.json`, holding its UUID, name,
  numbers and creation date.
- The added flags come after the built-in ones in the menu of both
  pages. A row stores only the flag's UUID, so a change to the numbers
  or to the name reaches every row that carries it. A flag that
  becomes a block ends the follows at the nightly pass. A row written
  before the UUIDs named its flag: it is still read, and the start
  writes it again with the UUID, after giving each added flag its own.
- The page exports the added flags as `flags.csv`, a line each: id,
  name, latency, maximum, period, expiry. Importing such a file adds
  the flags whose id is not here; one whose id is here stays as it is
  here, and a name already taken gets a suffix.
- A flag that any row carries, on the instance page or on any user's,
  cannot be removed: the page says how many rows carry it, and they
  have to be changed first.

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
whatever its flag. It is for what should not stay on this server at
all, found only after it was read.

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
> @uriel@x.keinpfusch.net. I have flagged your account as "Trolling".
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
> dropped. The same holds for what we send to you. This is a notice,
> not a request for action.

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
flag, once per change. Rows the code writes (Antisocial from a refused
delivery, Unresponsive, conversions, Client Block and Client Mute from
a client app) never send anything. Removing a flag sends nothing.

**A maximum of 0.** These messages go even when the flag is a block:
they are sent once, at the moment of flagging, and are the only
exception to "nothing reaches a blocked side".

## Clients

Mastodon clients still send block and mute through the API. A block
creates a "Client Block" row and a mute a "Client Mute" row, both with
30 days and 0, which can be changed later from the web UI.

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

Every old file that blocks, mutes or nukes becomes an "Antisocial" row with
30 days and 0. This covers users and instances alike, and the automatic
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

Going out, a recipient with a row on the user's page gets a copy of
its own, at its own inbox, so the row holds for that account alone; a
recipient under a block gets nothing. The rules decide only what we
send and when. What another instance shows its own users, once a copy
for someone else on it has arrived, is up to its own policy.

Some messages, a Follow, an Undo or an Accept, are sent at once rather
than through the spool. The same rules hold there: under a block they
are not sent, and anything that is not social graph with a row on it
goes by the spool.

## The unanswered follow

The three-day hold on an account that leaves our Follow unanswered
becomes a row in the table, and `tarpit-accounts/` goes away. The table
handles everything.

The row goes on the page of the local user whose Follow waits, with the
reason "Unresponsive", 7 days and 10 / day. It stays there; the user or
the admin removes it by hand.

## Follows

A row with a maximum of 0 is a block: it removes the follows in both
directions between the two sides, on our side; the other side is not
told. Every night a pass removes any
follow left under such a row.

Removing the row gives the account back: its messages pass again. The
removed follows are not put back by us; either side can follow again.

## Automatic rows

- **Probe:** the instance probe stays, but its only output is a row in
  the table: when it fails, the instance gets "Unresponsive", 7 days
  and 10 / day.
- **Rejected by them:** a remote user who blocks one of our users, a
  follow that fails, or three refused deliveries give an "Antisocial" row,
  30 days and 0, on that local user's page.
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

- none good: a "Not ActivityPub" row, a block;
- more than one in ten bad: a "Malformed ActivityPub" row, 20 days and
  1 / week, in both directions;
- otherwise nothing.

The row goes on the instance's table as the admin would write it, with
origin `protocol-check`. It is not an automatic row: it stays until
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

The row is written as the admin would write it, with origin
`protocol-check`, and stays until somebody removes it. While it stands
nothing is sent to the host and nothing is asked of it: deliveries are
not queued, and their receipts say `failed`. It is no penalty: what the
host sends comes in as before, and no follow is ended, so removing the
row gives everything back.

A host that already has a row of any kind keeps it. The register of dead
instances this replaced, with its weekly probe and its page, is gone;
at the first start its dead hosts became Missing Host rows.

## Conversion of the remaining stores

| Old store | New row |
|---|---|
| `<user>/blocked/`, `<user>/muted/`, `<user>/auto-muted/` | "Antisocial", 30 days, 0, on that user's page |
| `<user>/limited/` (hide boosts) | "Boost Spam", 15 days, 3 / day |
| `block/`, `auto-block/` | "Antisocial", 30 days, 0, instance page |
| `opaque-instance/` | "Unresponsive", 7 days, 10 / day, instance page |
| `tarpit-accounts/` | "Unresponsive" |

`instance-policy/`, `instance-policy-trigger/`, `instance-policy-pass/`
and `<user>/account-health/` are deleted: they are evidence and
counters of the old system, not decisions.

## Import and export

Export writes the table as it is. Import converts the Mastodon block
and mute lists into "Antisocial" rows.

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

