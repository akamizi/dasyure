# The tarpit, and how an instance earns one

Status: agreed 2026-09-22, not implemented. This file says what the
thing is for and what shape it has. The authority, once it exists, is
`spark/stabbypossum_tarpit_policy.ads`; when the two disagree, the code is
right and this file is stale.

## What it is for

One case, and it is meant to be rare: an instance whose users troll,
persistently, enough that the people here notice. Not a scoring system
for the federation, not a way to rank 455 known hosts, not something
that fires because somebody disliked a post.

A tool that does nothing almost all of the time is working as intended.

## The principle everything rests on

**The penalty is delay. Never refusal.**

That is not only a matter of proportion. It is what makes the whole
thing self-correcting, and it is easy to lose by accident.

A block opens the loop: no more messages arrive, so no more votes are
cast, so the evidence that convicted an instance is the last evidence
there will ever be. The verdict becomes permanent because the verdict
removed the means of revising it.

A delay keeps the loop closed. The messages still arrive -- late, worth
less, which is the penalty -- and people still react to them. An
instance that stops trolling accumulates likes, the score falls, and
the delay lifts on its own. Nobody has to notice and nobody has to
intervene.

So there is no decay rule, and there does not need to be one. The decay
is the stream of new evidence.

One asymmetry, stated because it is real: a delay lowers the chance of
a like. A post that lands three weeks late is worth less, which is the
point, but it also means the penalty suppresses the very signal that
would lift it. An instance climbs back more slowly than it fell. What
makes the climb finite is that the score is a probability and cannot
run away -- see below.

## The evidence

Two counters per remote host, aggregated over **all** local users:

| | |
|---|---|
| **L** | distinct objects from that host a local user liked |
| **D** | distinct objects from that host a local user disliked |

Nothing else counts. A post nobody reacted to is not evidence in either
direction -- what matters is not how much a host posts but how people
reacted when they reacted. So `L + D` is the denominator, and the two
are complementary: `star = 1 - shit`.

Distinct **objects**, not distinct clicks: five dislikes inside one
thread are one argument, five across five posts are a pattern.

## The score

The question is not *how many dislikes has this host collected* -- that
depends on its volume and on how many local users there are, and is not
comparable between hosts. The question is:

> If the next person reacts to something from this host, how likely is
> that reaction to be a dislike?

That is a probability, it lives in `[0, 1]`, and it means the same
thing on a one-user instance and on a two-hundred-user instance. Being
dimensionless is the whole reason for using it: no threshold has to be
recalibrated when the community grows.

Dividing naively does not work. `D / (L + D)` says 100% for a host with
one dislike and no likes, and is undefined for a host with neither --
and most of the 455 known hosts live exactly there, in the small
numbers.

So start from what is already known. Before learning anything about a
particular host, we know what the federation looks like in general: at
the time of writing, 5 dislikes in 416 reactions, a base rate `p₀` of
1.2%. A host is assumed to look like everybody else until it shows
otherwise.

The concrete way to write that: **the prior is a number of imaginary
reactions already seen**, distributed at the base rate. With `W = 10`
it reads "pretend ten reactions to this host already happened, of which
0.12 were dislikes". Then add the real ones and divide:

```
shit = (D + W·p₀) / (L + D + W)
```

This is not an analogy. For a Beta distribution the prior parameters
*are* pseudo-counts, and the expression above is the mean of the
Beta(α+D, β+L) posterior that follows from a Beta(α, β) prior, written
out in full. `W` is the only knob.

What it buys, watching one host get worse:

| | L | D | shit |
|---|---|---|---|
| never seen | 0 | 0 | 0.012 |
| first dislike | 0 | 1 | 0.10 |
| second | 0 | 2 | 0.18 |
| someone likes one | 1 | 2 | 0.16 |
| five more dislikes | 1 | 7 | 0.40 |
| ten more | 1 | 17 | 0.61 |
| twenty more | 1 | 37 | 0.77 |

**The prior protects the sparse and yields to the abundant.** At the
start the ten imaginary reactions dominate and one angry click barely
moves anything; after forty real ones the imaginary ones are noise and
the number tells the truth. No hand-written rule says "ignore hosts
with few votes" -- the arithmetic does it, smoothly, with no cliff.

There is no training and no model to persist: the two counters **are**
the model. A vote is an increment; the score is one division, computed
when needed.

## The curve

```
delay = 30 days × (shit − 0.5) / 0.5      for shit > 0.5
      = 0                                  for shit ≤ 0.5
```

Below one half, nothing. Ever.

With `W = 10` and no likes at all -- the worst case:

| dislikes | shit | delay |
|---|---|---|
| 10 | 0.51 | ~10 hours |
| 15 | 0.61 | 6 days |
| 20 | 0.67 | 10 days |
| 30 | 0.75 | 15 days |
| 50 | 0.84 | 20 days |
| 90 | 0.90 | 24 days |
| 200 | 0.95 | 27 days |

The entry is deliberately imperceptible: crossing the threshold costs
hours, not days, and it grows from there. Likes pull back for real --
thirty dislikes with ten likes gives 0.60, six days instead of fifteen.

`shit = 1` is an asymptote and is never reached: the `+W` in the
denominator keeps any finite number of dislikes below it, so the
practical ceiling is around 27 days. That is a property, not a bug --
the penalty approaches the maximum without ever spending it. If an
extreme case should reach the full thirty days, map `[0.5, 0.95]`
rather than `[0.5, 1]`.

## What the score cannot see

`shit` is a proportion and does not know who voted. Ten dislikes from
one person and ten from ten people give exactly the same number. On a
twenty-user instance a single furious user can push a host to 0.8 --
two and a half weeks of delay imposed on everyone else -- which is the
case this feature was explicitly not meant to catch.

The score cannot fix that, because breadth is not a proportion. It
needs a separate precondition: **dislikes from at least a quarter of
local users, never fewer than one and never more than three.**

Accounts, not active accounts. Every account is a voice that could be
cast, and tying the threshold to recent behaviour would let a quiet
roster lower the bar for everybody. `Storage.Local_User_Count` counts
directories under `user/` that open as a user -- the same set the
landing page lists.

| instance | people required |
|---|---|
| 1-4 users | the score does not apply at all |
| 5 users | 2 |
| 8 users | 2 |
| 20 users | 3 |
| 100 users | 3 |

The floor is so that on a single-reader instance the question
degenerates and repetition carries the weight instead. The ceiling
matters more, and it exists because a bare fraction becomes a quorum
nobody can reach: a pile-on aimed at two people, or coming from a host
only a corner of the instance follows, is seen by three and never by a
quarter of a hundred. That is exactly when the tarpit is most needed,
so a rule that sleeps through it is the wrong rule. One person cannot
do this; three can, at any size.

**The posterior decides how long; breadth decides whether.**

## Where it is switched off entirely

Below five readers the score delays nothing at all, whatever it says.

The reason is not that one reader cannot be trusted. It is that on an
instance that small, the reader doing the voting **is the admin, and
the admin already has the nuke**. There is nothing to democratise about
one person's decision: they can say no outright, and saying no is a
button they already hold. A graduated, reversible, community-weighted
delay is machinery for settling what a group thinks, and a group of one
has nothing to settle.

Five is not a number anybody picked. It is where a quarter of the
community first exceeds one person -- the first size at which breadth
asks for anything at all.

Votes are still recorded below the line. An instance that grows past
four starts with the history it already gathered rather than from
nothing, and the base rate is already formed by the time the score
first matters.

Opacity is untouched by this. It was never a verdict about conduct and
never needed a community to reach one: a host nobody can see is held on
an instance of one, exactly as before.

## Speed, which is the other half of the point

The second thing this is for is making the instance liveable during a
pile-on, and the shape happens to serve it: **the response is as fast
as the anger.** More people annoyed means dislikes accumulating faster
means the score climbing faster. Twenty readers on one host reach ten
dislikes in minutes, thirty or fifty within the hour -- fifteen to
twenty days of delay by the time a real storm has been going for an
afternoon. Nobody has to declare an emergency and nobody has to reach
for an admin button; the delay grows at the rate the storm does.

What it does not do is retract what already arrived. It slows what
comes next, which is the whole of what a delay can honestly promise.

## Where it plugs in

`Stabbypossum_Tarpit_Policy` was built for this. `Sender_Standing` is a
record rather than a parameter list precisely so the next thing we
learn to measure is a field with a default and every existing caller
keeps compiling and keeps meaning what it meant:

```ada
type Sender_Standing is record
   Instance_Is_Opaque : Boolean := False;
   Shit_Basis_Points  : Natural := 0;   --  new, 0 .. 10_000
end record;
```

Opacity stays what it is and does not merge with the score. Opaque
means *we cannot see* -- an epistemic state, not an accusation -- and
keeps its own flat 48 hours. A host can be both, and then the longer
delay wins.

`Next_Delay_Seconds` stops being a constant and becomes a function of
the score, still bounded by `Max_Hold_Seconds` over the whole hold.

Everything is integer. `p₀` and `shit` are held in basis points
(0..10_000), so the score is one integer division and no floating point
enters a package that is `pragma Pure` and fully proved today.

`p₀` is global -- the sum of every `D` over the sum of every `L + D`
across all hosts -- recomputed periodically and cached, the same shape
the reputation plan already specifies for its percentiles.

The queue side needs nothing new. `waiting` is already what it should
be: a delay this server chose to apply, kept apart from `deferred` and
`stalled`, which are faults. A tarpitted message is stamped with its
due time and waits there like any other scheduled work.

## The one-time rebuild, and why it is guarded by a marker

Reputation is a view of the user caches, so it can always be recomputed
from them. `Rebuild` does exactly that, and runs at startup when it has
not run before.

"Has not run before" is a marker file at the current schema, and not
the reputation directory existing -- which is the mistake the guard was
written to avoid. An ordinary vote creates that directory too. One
reader pressing a button before the first restart would have made the
instance look migrated while the rest of its history sat unread,
permanently, with the base rate computed from the single host that got
in. A marker can only be wrong in the harmless direction: losing it
costs one recomputation of something that recomputes to the same
answer.

The marker is written last, after every host file is on disk, so an
interrupted rebuild is simply one that has not happened.

Measured on the real data before shipping: 411 liked objects became 408
across 66 hosts, 3 skipped as local, none unparseable; 5 disliked
became 5 across two hosts. Base rate 5/413, 1.21%. Nothing landed near
the threshold.

## What is deliberately not used

The Beta posterior also has a **width** -- how certain the estimate is,
not just where it sits. An earlier draft used its lower bound (a Wilson
interval) so that sparse evidence could not convict. It is not needed:
the prior already does that, and does it without a square root or a
second contract. The width can be added later to scale the delay by
certainty -- a refinement of *how long*, never of *whether*.

## What must be proved

In the style of the existing package, all integer, `pragma Pure`:

- `shit ≤ 0.5` produces exactly zero delay, for every `L` and `D`;
- the delay is monotone in `shit` and never exceeds `Max_Hold_Seconds`;
- `shit` is in `[0, 10_000]` basis points for every input, including
  `L = D = 0`;
- a host with `D = 0` scores at or below the base rate whatever `L` is;
- **no input produces a refusal.** The range of the function is a
  delay, and there is no value of anything that turns it into a no.

The last one is the point of the whole file.

## Not decided

- How the two enumerations of local users stay in step.
  `Storage.Local_User_Count` counts directories under `user/` that open
  as a user; the landing page lists that same set with its own loop,
  because it needs the entries and not the total. Two copies of one
  rule, which is the shape of rot this codebase has been bitten by
  before -- consolidating them means giving the landing page a shared
  iterator, which is churn in working UI code for no change in
  behaviour.
- `W = 10` is a first guess. It is the only knob: at 10 a host needs
  about ninety dislikes to reach 0.90, at 5 about forty-five.
- Where `L` and `D` live. `TODO.md` specifies
  `reputation/<md5(host)>.json` for the reputation feature; this wants
  the same file or a stated reason not to share it.
