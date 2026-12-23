# Quotes

A quote shows somebody else's post inside one's own. Dasyure follows
[FEP-044f](https://codeberg.org/fediverse/fep/src/branch/main/fep/044f/fep-044f.md):
the author of the quoted post has a say, and can change their mind.

## What a reader sees

| State | Meaning | The quoted post |
|---|---|---|
| `accepted` | The quoted author agreed, or quotes themselves | shown |
| `pending` | Nobody has said yes, or the consent was not read yet | not shown |
| `rejected` | The author said no, or the consent is for another post | not shown |
| `revoked` | The author withdrew the post from the quote | not shown |

The text of the quote always stays, with its link to the quoted post. Quotes
that name no consent, from software that does not know FEP-044f, stay `pending`.

## Quoting

A quote written here goes to the author's followers only. A few seconds after
it is published, a `QuoteRequest` goes to the author of the quoted post.

- An `Accept` carries the consent (`QuoteAuthorization`, the "stamp"). The post
  gets it as `quoteAuthorization`, and an `Update` tells the followers. It is
  not marked as an edit.
- A `Reject` leaves the quote without the quoted post.
- A server that never answers leaves it `pending`.

## Being quoted

*Settings, Publishing, "Who may quote my public posts"*: everyone (the default),
followers, or nobody. Every public or unlisted post says so in its
`interactionPolicy`; the setting in force when a request comes decides the
answer. Followers-only and direct posts cannot be quoted by others, and a
silenced account is refused.

A granted request makes a `quote` notification. The stamp is served at
`<actor>/q/<md5 of the quoting post's id>` while it holds and the quoted post
is public.

**Withdraw my post from this quote**, on a quote of one's own post, takes the
stamp down and sends its `Delete` to the quoting author and to one's followers.
The same quote is not granted again.

## Quotes from elsewhere

The stamp named by a quote is read from the quoted author's server, never
believed from the quote itself: it must be of that author, for that quote and
that post. A stamp that cannot be read is tried again every hour for three days.
One that was read is read again after a week.

A `Delete` of a stamp counts at once when its author signed it. Handed on by
another server, it only makes the stamp be read again. When the stamp is of a
quote written here, the `Delete` is handed on to those who received the quote.

## Where it is

- `spark/dasyure_quote_helpers`: who may quote, which stamp is valid, how the
  state moves.
- `src/storage/dasyure_quotes`: one record for each quote, and the queue of
  those to look at.
- `src/activitypub/dasyure_quote_consent`: requests, answers, withdrawals, and
  the maintenance step that asks and reads.
- `POST /api/v1/statuses/:id/quotes/:quoting_id/revoke`: used by the web pages.

`python3 smoketest/smoke.py --only-quotes` runs the federation checks alone.
