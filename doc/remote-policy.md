# One policy for remote instances and remote users

Status: agreed 2026-10-21. Built: the rows, the queues, the follows, the conversion, the client API and import/export. Not built yet: the two pages and the Flag and Limit buttons.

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

**Maximum** works one way only, from them to us. A message over the
maximum waits in a queue for its turn; see below.

The maximum is one number and one period: hour, day, week or month.

## The pages

| Who | What they see |
|---|---|
| every local user, the admin included | a page with their own rules on remote users |
| the admin only | a page with the rules on remote instances |

Each page is a table with four columns:

| User or instance | Latency | Maximum | Reason |
|---|---|---|---|
| @someone@example.org | 7 days | 2 / day | trolling |

A user row holds only between that remote account and the local user
who set it.

Both pages live under the settings. On each one a row can be added by
hand, by typing the remote user (`@name@host` or the actor URL) or the
instance host, and any row can be removed or changed. Adding by hand
does not need the remote profile to be open.

A user adds a row, removes it, or changes its reason. The reason is a
drop-down menu, and the user never sees latency or maximum.

The admin sees latency and maximum on both of their pages and can
change them on each row.

On the instance page, a maximum of 0 and a latency of 30 days go
together.

The profile of a remote user, where the Block and Mute buttons were,
has one link instead: **Flag**. It opens the user page from the
settings with the remote user already filled in, and the reason menu
next to it. The user picks what they hold the account guilty of and
adds the row. The other rows are listed below, and can be removed.

For the admin, the red Nuke button on the profile becomes a red
**Limit** button. It opens the instance page, admin only, with the
instance already filled in, and the admin fills in latency, maximum
and the reason. On the instance page the reason is free text, not the
menu. Instance rows made by the code carry a fixed text the
admin can rewrite: "probe failed" for a failed probe, "block" for a
converted block.

## Reasons

Each reason gives its row a latency and a maximum. The table lives in
the code, in one file, so it is easy to change.

The weights follow one question: does the harassment live on speed or
on volume? Speed gets a longer latency, volume a lower maximum. Where
one message is enough to do harm, the maximum is 0.

| Reason | Latency | Maximum |
|---|---|---|
| spam | 10 days | 10 / week |
| trolling | 96 hours | 3 / day |
| advertisement | 3 days | 3 / week |
| propaganda | 7 days | 1 / day |
| harassment | 14 days | 1 / week |
| phishing | 30 days | 0 |
| illegal content | 30 days | 0 |
| block | 30 days | 0 |
| client block | 30 days | 0 |
| client mute | 30 days | 0 |
| unanswered follow | 3 days | 3 / day |
| limited | 15 days | 3 / day |

"block", "client block", "client mute", "unanswered follow" and
"limited" are not offered in the menu. "limited" marks the rows
converted from the old hiding of boosts.
"block" marks the rows converted from the old lists; the client ones
are the rows a block or a mute from a client app creates. The user can
give such a row a reason later.

## When two rules meet

A message can fall under the rule on its author and the rule on the
author's instance. Each number is taken on its own, and the harsher one
wins:

- the longer latency;
- the lower maximum, with both compared over the same period. For
  example, 10 / week is lower than 3 / day.

## Clients

Mastodon clients still send block and mute through the API. A block
creates a "client block" row and a mute a "client mute" row, both with
30 days and 0, which can be changed later from the web UI.

The Block and Mute buttons leave the web UI.

## What stays

- The Bayesian tarpit stays, on instances only. It acts only where it
  is harsher than the row already there, number by number.
- The dead-instances registry stays as it is. It is not a sanction.

## What goes

The code and the pages for all of these go away:

- nuke and unnuke;
- the opaque instances and their Pass and Nuke buttons;
- the automatic instance block;
- the account block and mute lists, and the Block and Mute buttons.

## Conversion

Every old file that blocks, mutes or nukes becomes a "block" row with
30 days and 0. This covers users and instances alike, and the automatic
blocks too.

The conversion happens when the code finds such a file. It writes the
new row first, and only then removes the old file. The old file is
never read for anything else.

If the new row cannot be written, the old file stays where it is and
the failure is logged at ERR. The next pass tries again.

## Counting and timing

What comes from someone with a row goes through two queues, both
folders of the spool:

1. **tarpit**: the message waits the latency, counted from the moment
   it entered the spool;
2. **rate**: from here at most the maximum leaves per window, per
   sender, oldest first. The others wait their turn; nothing is thrown
   away. The window slides and ends now: the last hour, 24 hours,
   7 days or 30 days.

A maximum of 0 is the exception: nothing passes, and the message goes
straight to terminal.

The queues have no limit of their own.

The social graph (Follow, Undo Follow, Accept, Reject) skips both
queues, but not a maximum of 0: from a blocked account nothing passes.

## The unanswered follow

The three-day hold on an account that leaves our Follow unanswered
becomes a row in the table, and `tarpit-accounts/` goes away. The table
handles everything.

The row goes on the page of the local user whose Follow waits, with the
reason "unanswered follow", 3 days and 3 / day. It stays there; the
user or the admin removes it by hand. "unanswered follow" is not
offered in the menu.

## Follows

A row with a maximum of 0 is a block: it removes the follows in both
directions between the two sides. Every night a pass removes any
follow left under such a row.

Removing the row gives the account back: its messages pass again. The
removed follows are not put back by us; either side can follow again.

## Automatic rows

- **Probe:** the instance probe stays, but its only output is a row in
  the table: when it fails, the instance gets 7 days and 10 / day.
- **Rejected by them:** a remote user who blocks one of our users, a
  follow that fails, or three refused deliveries give a "block" row,
  30 days and 0, on that local user's page.
- **Unanswered follow:** see above.

## Conversion of the remaining stores

| Old store | New row |
|---|---|
| `<user>/blocked/`, `<user>/muted/`, `<user>/auto-muted/` | "block", 30 days, 0, on that user's page |
| `<user>/limited/` (hide boosts) | 15 days, 3 / day |
| `block/`, `auto-block/` | "block", 30 days, 0, instance page |
| `opaque-instance/` | 7 days, 10 / day, instance page |
| `tarpit-accounts/` | "unanswered follow" |

`instance-policy/`, `instance-policy-trigger/`, `instance-policy-pass/`
and `<user>/account-health/` are deleted: they are evidence and
counters of the old system, not decisions.

## Import and export

Export writes the table as it is. Import converts the Mastodon block
and mute lists into "block" rows.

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

