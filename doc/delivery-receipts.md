# Delivery receipts

A post of ours goes out as one job per remote inbox, and each job takes
its own road through the spool: it may wait in `rate` for its turn, wait
out a latency in `tarpit`, leave by `egress`, wait in `deferred` after a
remote failed to answer, and end in `sent` or in `terminal`. The web UI
shows where these jobs are, with one check mark next to the date of the
post, coloured by the state of the deliveries.

The Mastodon client API does not change. The marks are drawn by our own
web UI only, from one extra endpoint that no client asks for.

## What gets a receipt

The jobs that the UI shows with a date: a `Create` of a post (a reply
is a post too) and an `Announce` (a boost). A like, an edit, a delete,
a follow and the rest go out as before and leave no receipt. (Up to
1.4.31 a public post also went, best effort, to every shared inbox the
server had collected, and those copies left no receipt; since then a post
goes only to its readers, and every remote copy has one.)

A post that went out before this version has no receipts and no mark.
A post sent to nobody remote has none.

## The receipt

```
<user>/receipts-v1/<post md5>/<inbox md5>_<state>_<since>.json
```

| field | meaning |
|---|---|
| post md5 | MD5 of the id the status is shown under: the post for a `Create`, the `Announce` for a boost |
| inbox md5 | MD5 of the inbox the job delivers to |
| state | `sending`, `rate`, `tarpit`, `retry`, `sent` or `failed` |
| since | when the job entered that state, `YYYYMMDDTHHMMSSZ` in UTC |

The file holds the inbox and the host, for a reader of the folder; the
UI reads names only.

One file per inbox, and one writer per file: the job delivering to that
inbox. It writes the file when it is published and renames it when it
changes state. No other job opens it, and no file counts the others.

| spool folder of the job | state of its receipt |
|---|---|
| tmp, ingress, validation, ready, scheduling, egress | `sending` |
| rate | `rate` |
| tarpit | `tarpit` |
| deferred | `retry` |
| sent | `sent` |
| terminal | `failed` |

A job back in `egress` from `deferred` keeps `retry` until its next
answer: what the user wants to know is that the remote failed once.

An inbox of an instance with a "Missing Host" row gets no job, but
its receipt is written as `failed`: the post did not reach it. So does a
recipient stopped by a block before any inbox is asked, or one whose
inbox cannot be found; its receipt is named after the actor, since there
is no inbox.

The receipt follows the spool and never leads it. It is renamed after
the spool move has succeeded, and a receipt that cannot be written or
renamed is logged as an error and leaves the job as it is: a mark of
the wrong colour is a fault to read in the log, not a reason to deliver
again.

## The mark

The endpoint `GET /api/v1/statuses/:id/deliveries`, for the author only,
counts the names in the post's folder:

```json
{"sending":0,"rate":2,"tarpit":0,"retry":0,"sent":12,"failed":1,
 "colour":"yellow"}
```

A post with no receipts answers 404, and the UI draws no mark.

The colour is the share of `sent` among the inboxes that can still get
the post: every receipt but those `failed` for good, a dead instance or
a permanent refusal. A post goes to many instances, and some never
answer; counting them, the mark was yellow for ever.

| colour | when |
|---|---|
| grey | no copy has an outcome yet: none `sent`, none `failed` |
| green | over 90% |
| yellow | 75% to 90% |
| purple | 50% to under 75% |
| orange | 30% to under 50% |
| blue | 10% to under 30% |
| red | under 10%, or every inbox `failed` |

A threshold belongs to the colour above it. The title adds the share:
"sent to 12, waiting in rate 2, failed 1 (85%)".

The UI draws a `✔` coloured by CSS next to the date of the user's own
posts and boosts, and the title, shown on hover or a long press, gives
the counts in words: "sent to 12, waiting in rate 2, failed 1". It asks
when the page draws the post, and again once a day while a copy still
waits in `sending`, `rate`, `tarpit` or `retry`; nothing else asks the
server.

## Removal

The folder of a post is removed when the post is deleted. The purge
removes the folder of a post whose newest receipt is older than the
user's days, as the names show.

## Tests

- **Names**: format and parse; a state renamed; a second publication to
  the same inbox replaces the first.
- **Colour**: every row of the table above, and the "furthest behind"
  order.
- **The road**: a post to a remote that answers ends `sent`; one held in
  rate shows `rate`; a delivery that fails shows `retry`, then `failed`
  when exhausted; a Missing Host shows `failed`.
- **Smoke**: the endpoint answers green for a post delivered to the
  stub peer, and purple for one held in rate.
