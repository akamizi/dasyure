# The federated user

Status: built on 2026-11-24.

## The rule

A message that comes in reaches **either** the timelines of the local users it
is for, **or** the federated timeline. Never both.

- A message is **for a user** when the delivery rules would put it in one of
  that user's timelines (Home, notifications, groups): today's
  `Is_Message_For_User`. That includes a public post of an account the user
  follows, and a reply that names the user or is addressed to them, as
  Mastodon's replies are. A reply to the user's post that names nobody here
  is for nobody, and goes to the federated user.
- A message that is for nobody goes to the **federated user**, a system user
  named `federated`. Its Home is the federated timeline.
- Every user, the federated one included, has its own partition, with its own
  `rate` and `tarpit` folders.
  - A real user's partition obeys the user's own flags on the sender and the
    instance's flags.
  - The federated user's partition obeys only the instance's flags, and
    the administrator's Purge rows: an account the administrator purged
    stays out of the federated timeline too.
- There is no central rate or tarpit any more. A flag on a single remote
  account never touches the federated timeline; a flag on an instance touches
  every partition, the federated one too.

## Why

On 23–24 November a user put an account under a 5-day flag. Its next reply
was held 5 days in the user's own tarpit, and still showed at once: the
shared-inbox job had stored the post and published it in the federated
timeline before any user's rules were asked, and the thread view reads the
stored post. A per-view filter would patch that view by view; this rule
removes the second road.

## What changes

1. **Shared-inbox job (global partition).** It only routes.
   - It finds the users the message is for, as today, and publishes a child
     job into each one's partition.
   - When there is none and the message is one the federated timeline takes
     (today's `Plan.Federated`), it publishes the child into the federated
     user's partition instead.
   - It no longer stores the object or publishes to the federated timeline
     itself (`Store_Public_Federated` moves, see 3).
   - A message for nobody and not federable is archived in `ignored/` as
     today.
   - Its validation gate keeps of the instance's rules only a block, which
     no partition would let through; every other instance rule is applied in
     the partitions, so a message held by an instance flag is held once, not
     twice.
2. **Per-user partitions.** Unchanged for real users; the gate already takes
   the harsher of the user's row on the sender and the instance's row.
3. **The federated user's partition.** Its job runs today's
   `Store_Public_Federated`: store the object, publish into the federated
   timeline (which is its Home), community posts kept out as today. Its gate
   asks only the instance table.
4. **Deletes and updates** of content already in the federated timeline go to
   the federated user's partition the same way, so they reach what it
   published.
5. **The federated user is not an account.**
   - No login, no actor document, no WebFinger, no keys, no outbox.
   - It does not appear on the Users page, and is not counted in nodeinfo or
     the instance's user count.
   - The name `federated` is reserved: no account can be created with it.
   - Code that walks every user to clean timelines (Purge, the administrator's
     erase, the consistency run) includes it. Code that lists accounts
     (Users page, nodeinfo, notifications, mail) leaves it out.
6. **The federated timeline API** (`/api/v1/timelines/public`) reads the
   federated user's Home. The per-viewer block filter on it stays.

## Size

The federated timeline keeps the newest **256** entries: eight pages of 32,
the page the web interface asks for in its endless scroll. The maintenance loop trims
it once an hour: every entry after the 256th, newest first, leaves the
timeline by the same delete a Delete from its author makes. The stored posts
stay, for threads and search, and age out by the usual purge.

## Migration

At start, once: the current federated timeline (`maildir-v1/federated`,
21 MB in production) is moved into the federated user's folder as its Home,
`user/federated/maildir-v1/home/`, in the same Maildir format every user's
Home has (`tmp`, `new`, `cur`, `gone`, numbered folders, the state and dates
in the names). Nothing in it is dropped; the old folder goes once the move is
complete, and a move cut short is finished at the next start. No user is
called `federated` in production today (checked on 2026-11-24), and none can
be from now on: account creation refuses the name. Jobs already
waiting in the global partition's `rate` or `tarpit` are left to finish
there; new ones are no longer filed there.

## What is known and accepted

- **The federated timeline gets much smaller.** It keeps only what reaches no
  user: boosts and posts of accounts nobody here follows, unfollowed groups,
  relays. Posts of followed accounts are in their followers' Home.
- **Threads.** The post is stored when the first copy of it leaves its
  partition. When it is for two users with different rules, the thread view
  shows it to both from then on, the one with the longer rule included.

- **Jobs parked at the upgrade.** What waits in the global partition's rate
  or tarpit when the new version starts is released at the next pass (no
  hold is left there), and its copies wait their instance's rule again in
  their partitions: up to twice the wait, once.
- **An Update after the audience changed.** A post in the federated timeline
  whose author somebody here starts following afterwards gets its Updates in
  that user's Home only; the federated copy keeps the earlier text until it
  leaves the 256.
- **An instance's maximum** is counted in each partition: "10 a day" from an
  instance is ten for every user, the federated one included.

## Logs

- The routing line says where a message went: the users, or `federated`, or
  `ignored`, with the activity id.
- The lines of rate and tarpit (expired, blocked, block after tarpit) name the
  partition's user, `federated` included.

## Tests

The smoke, before the release:

- an account under a user's latency flag replies to that user's post: it is
  in neither the federated timeline nor the thread for that user until the
  latency is over, and it is in the user's tarpit;
- a public post of an account a user follows is in that user's Home and not
  in the federated timeline;
- a public post nobody here is concerned by is in the federated timeline, and
  an instance flag on its sender's instance holds it in the federated user's
  tarpit;
- the federated user cannot log in, has no WebFinger, and is not on the Users
  page;
- the migration moves an existing federated timeline whole.

It touches the spool's routing: the guardian reviews it before the push.
