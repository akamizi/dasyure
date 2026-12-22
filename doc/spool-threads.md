# One folder, one thread

Status: agreed 2026-09-23. This is the target shape. The current code
does not have it; the gap is recorded at the bottom.

## What must be true

Two properties. Everything below exists to make them hold.

**Liveness.** For every payload that enters `tmp`, there is a finite
time at which it is in `sent`, or in `delivered`, or in `terminal`.
Always. No exception.

**Safety.** At every instant before that, the payload exists, and is in
exactly one folder. It is never destroyed.

## The rule

**One folder, one thread. One and only one.**

A folder is a state. Every folder has exactly one thread. No folder has
two, and no folder has none.

Every thread has the same shape:

```
loop
   for each file in the folder:
      decision := look at the payload (file)
      carry it out          -- move | leave
   sleep until signalled
end loop
```

A thread takes exactly one decision per file, and carries it out. It
reads only the payload in front of it. It knows nothing about the other
threads.

**A thread has two decisions: move, or leave.** Only three threads have
a third one — `Sent_Worker`, `Delivered_Worker` and `Terminal_Worker`
delete. They are the only three places in the program where a payload
stops existing.

A payload that is not valid is **not deleted**. It is moved to
`terminal`, which is the state of everything that has stopped, whatever
the reason. Deleting it instead would put safety at the mercy of a
judgement: "not valid" is an opinion, and a wrong opinion would destroy
a payload. Moving it to `terminal` costs a folder entry for seven days
and cannot lose anything.

## The table

| state n | job | state n+1 | rule |
|---|---|---|---|
| `tmp` | `Tmp_Worker` | `terminal` | it does not decode |
| `tmp` | `Tmp_Worker` | `tarpit` | from another instance, and that instance is opaque or badly rated by the Bayesian. Opaque: hour = now + 48h. Badly rated: the Bayesian sets the delay |
| `tmp` | `Tmp_Worker` | `ingress` | from another instance, hour passed, well formed |
| `tmp` | `Tmp_Worker` | `scheduling` | written here, hour in the future |
| `tmp` | `Tmp_Worker` | `ready` | written here, hour passed |
| `tarpit` | `Tarpit_Worker` | `ingress` | the hour has passed |
| `tarpit` | `Tarpit_Worker` | `tarpit` | it has not, it stays |
| `ingress` | `Ingress_Worker` | `validation` | the sender must be checked |
| `ingress` | `Ingress_Worker` | `scheduling` | cleaned, hour in the future |
| `ingress` | `Ingress_Worker` | `ready` | cleaned, hour passed |
| `validation` | `Validation_Worker` | `terminal` | the sender is blocked, or the recipient is blocked |
| `validation` | `Validation_Worker` | `terminal` | the destination instance is blocked, or auto-blocked |
| `validation` | `Validation_Worker` | `terminal` | the sending instance is blocked, or auto-blocked |
| `validation` | `Validation_Worker` | `ready` | the sender is acceptable |
| `ready` | `Ready_Worker` | `egress-k` | it goes to a remote instance; *k* is a hash of its host, modulo 8 |
| `ready` | `Ready_Worker` | `local` | it goes to a local reader |
| `ready` | `Ready_Worker` | `audience-k` | a public post for the servers we know, one control per door ([audience.md](audience.md)) |
| `ready` | `Ready_Worker` | `terminal` | otherwise |
| `scheduling` | `Scheduling_Worker` | `ready` | the hour has passed |
| `scheduling` | `Scheduling_Worker` | `scheduling` | it has not, it stays |
| `egress-k` | `Egress_Worker (k)` | `sent` | sent |
| `egress-k` | `Egress_Worker (k)` | `deferred-k` | no answer, attempts remain |
| `egress-k` | `Egress_Worker (k)` | `terminal` | otherwise |
| `deferred-k` | `Deferred_Worker (k)` | `egress-k` | the hour has passed |
| `deferred-k` | `Deferred_Worker (k)` | `deferred-k` | it has not, it stays |
| `audience-k` | `Audience_Workers (k)` | `terminal` | it waited three days, or its post was deleted |
| `audience-k` | `Audience_Workers (k)` | `sent` | sent to the door's servers in turn, whatever they answered |
| `audience-k` | `Audience_Workers (k)` | `terminal` | an error: one try |
| `local` | `Local_Worker` | `delivered` | delivered |
| `local` | `Local_Worker` | `stalled` | storage down, attempts remain |
| `local` | `Local_Worker` | `terminal` | otherwise |
| `stalled` | `Stalled_Worker` | `local` | the hour has passed |
| `stalled` | `Stalled_Worker` | `stalled` | it has not, it stays |
| `sent` | `Sent_Worker` | deleted | it has been sent |
| `delivered` | `Delivered_Worker` | deleted | it has been delivered |
| `terminal` | `Terminal_Worker` | deleted | it has been there seven days |

Thirty-six rules.

Read it as delta: for each state the rules are the case analysis of
delta(q, sigma). They must be **disjoint** -- two cannot hold at once,
or delta is not single-valued -- and **exhaustive** -- one always holds,
or delta is not total. "It stays" is delta(q, sigma) = q, not a case
outside the machine.

`tarpit` is a delay, not a refusal. The payload arrives, late, so the
people whose votes set the delay keep seeing what they are voting on. A
block would cut that and freeze the standing at whatever it was when
the block went up.

`ingress` cleans; it does not judge. It has no rule to `terminal`: a
payload it cannot clean goes to `validation`, which is the state whose
whole job is to decide whether something stops.

`ready` routes, and touches nothing outside this process, so it has no
transient failure worth waiting to retry. The two states that do touch
the outside -- `egress` and `local` -- each have their own timed state.

The four timed states have two rules each, and the second is
themselves. They read a clock and nothing else.

Seventeen folders, seventeen threads. The log context of each thread is
`spool.<folder>`.

Threads are named after their folder on purpose. A second thread on a
folder would have to invent a second name for the same thing, and that
shows up at once.

## What each folder means

| folder | a payload is here because |
|---|---|
| `tmp` | it arrived from outside and nobody has looked at it yet |
| `tarpit` | its sender is being slowed down by this instance |
| `ingress` | it came from a peer and has not been examined |
| `validation` | it is being examined |
| `ready` | it is due now |
| `scheduling` | its hour has not come |
| `egress` | it is going out to a remote machine |
| `deferred` | the remote machine did not answer |
| `local` | it is going to a reader here |
| `audience-k` | it is a public post for the servers we know, at its door |
| `stalled` | the storage did not answer |
| `sent` | it reached the remote machine |
| `delivered` | it reached the reader's timeline |
| `terminal` | it stopped, and will not move again |

## Timed folders

Four folders hold a payload until its hour comes: `tarpit`,
`scheduling`, `deferred` and `stalled`. Their threads have one
condition and one decision: the hour has come, or the file stays.

`terminal` is timed too, but by age rather than by an hour written into
the payload: seven days after it stopped.

They are separate folders and not one, because someone reading a folder
must see why the payload is in it. A tarpitted sender, a feed poll due
at dawn, a peer that is down and storage that is down are four
different situations with four different things to do about them.

## Where payloads come in

Everything that arrives from outside is written into `tmp`, and nowhere
else. `Tmp_Worker` reads the payload and moves it on:

| entry point | goes to |
|---|---|
| S2S | `ingress`, or `tarpit` if the sender is being slowed down |
| C2S | `ready` |
| RSS | `scheduling` |

## Where payloads go out

`sent`, `delivered` and `terminal` are the three final states. A payload
there does not move again.

`Sent_Worker` deletes a payload because it has been sent, and
`Delivered_Worker` because it has been delivered. Only `terminal` keeps
its payloads for seven days.

The folder is what makes the outcome durable. Moving the payload into
`sent` records on disk that the send succeeded, and the delete is a
separate step: a crash between the two leaves the payload in `sent`,
and the next pass deletes it. Nothing is sent twice. Unlinking at the
moment of success, which is what the code does today, means a crash
between the send and the unlink sends it again.

## Why everything is written into tmp first

`rename` is the only atomic operation a filesystem offers. Writing is
not: a file being written is already visible to anyone reading that
directory.

A payload is built in `tmp` and moved out with one rename, so a reader
sees either nothing or the whole thing. `Tmp_Worker` is the only thread
that reads `tmp`, so a file that is not valid yet and a file that is not
valid at all are the same observation to it: it leaves the first, and
moves the second to `terminal` once it has been there long enough. It
does not delete either of them.

## Eight lanes out (agreed 2026-11-19, built in 1.4.27)

The door to other servers is eight lanes, `egress-0` .. `egress-7`, each
with its own waiting room `deferred-k` and its own thread; *k* is chosen
once, from the destination's host, when the control is put at the door,
and never changes. One server is always in one lane, so its deliveries
still go one at a time and in order; eight servers are served at once.
No folder is read by two threads. See
[spool-state-machine.md](spool-state-machine.md#eight-lanes-out).

## Sleeping, waking, and the folders themselves (1.4.29)

"Sleep until signalled" is literal. Every step that puts a file in a
folder signals that folder's thread after its rename; a signal given
while the thread is busy is kept, so a file that lands after the thread
looked and before it waits wakes it at once. A thread with nothing to
do waits for that signal, and looks again after a minute without one:
the net under the steps that do not signal, the start-up sweeps. A
timed folder's thread knows, from its last look, the earliest hour any
payload in it falls due -- the minute bucket it is in, or the due date
of one in the current minute -- and sleeps until then, never longer
than the minute.

The folders are made, and checked, at start-up: every partition's
whole layout, with its shards. During work nothing makes them again. A
step that finds the folder it writes into missing makes it then and is
tried once more: a minute bucket used for the first time, said at
debug, or a folder removed while the server ran, said as a warning.

Before 1.4.29 every pass of every folder thread made every partition's
layout again -- about 240 directories each, every one a probe, a
chmod and two fsyncs -- every move made its target's sixteen shards
again, and the timed folders were looked at every second. On NFS each
of those is a round trip to the NAS: an idle server asked about twelve
thousand a second of it, and the deliveries waited behind them. The
smoke counts the metadata calls of an idle server for thirty seconds
and fails above a ceiling.

## One thread per folder, not per partition

A folder exists once per partition (`p-g`, `p-u-<uid>`,
`p-l-u-<uid>-h`, and so on). The thread is one per folder and walks that
folder across every partition. Otherwise an instance with N accounts
would run 13×N threads.

## What the code does today

Four threads, not thirteen:

| thread | folders it reads |
|---|---|
| `Sanitizer_Worker` | `ingress` |
| `Validation_Worker` | `validation` |
| `queue-loop` | `ready`, `waiting`, `egress`, `deferred`, `local`, `stalled` (user partitions) |
| `global-queue-loop` | the same six (global partition) |

The rule is broken in both directions. Six folders are read by two
threads. `tmp` and `terminal` are read by none — the publisher moves
files out of `tmp` itself, and nothing cleans `terminal` at all.

Three folders do not exist yet: `tarpit`, `sent`, `delivered`. A fourth,
`terminal`, exists and is never swept. The tarpit is applied today as a
number of seconds added at publication time, which hides a state inside
a due date and puts tarpitted payloads in `waiting` next to feed polls.

`waiting` is today's name for `scheduling`. The folder holds payloads
whose hour has not come, and the job that reads it is a scheduler: the
new name says what it is rather than what the payload is doing.

Splitting the door threads from their waiting rooms costs one rename per
retry: today the delivery stage reads `deferred` as well, so a retrying
payload never moves; afterwards `Deferred_Worker` moves it back to
`egress` when its hour comes. That is the price of the rule, and it is
accepted.

See [spool-state-machine.md](spool-state-machine.md) for the transition
table in the code, which is the authority on which move is legal.
