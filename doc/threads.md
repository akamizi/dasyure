# Threads read from their servers (FEP-f228, FEP-7458)

A reply reaches this server only when somebody here follows its author
or is named in it. When a thread is opened, the replies that never got
here are read from the servers they live on.

## When

When a user opens a thread (`/api/v1/statuses/<id>/context`), a job
reads it in the background; the replies show the next time the thread
is opened. The same thread is read at most once every six hours,
whoever opens it: a mark under `thread-fetch/`, named after the
thread's context, says when it was last read. The six-hourly
maintenance removes the old marks.

A thread begun here is not read: its replies are here already.

A reply can also come forwarded: Mastodon sends the replies to a post
on to the followers of the post's author. Such a reply is signed by the
server that forwards it and not by whoever wrote it, so its words are
not taken: when it is public and answers a post that is here, a job
reads it from its author's own server at once, by the rules below. It
goes in its thread, not in Home, and notifies nobody. A reply to a post
that is not here is dropped.

## How

1. The posts above the one opened that are missing here are read, one
   after the other, up to the first post of the thread.
2. When the post has a `context` that answers a collection, its items
   are the thread. An item may be the post itself, its id, or an
   activity (`Create`, `Add`) that holds it, as a history of the thread
   does.
3. When it has none, the post's `replies` are read, and the replies of
   those, down to three levels.

Limits:

| What | Limit |
|---|---|
| posts read per thread | 200 |
| pages of each collection | 5 |
| levels of replies | 3 |
| the same thread | once every six hours |

Every post is read from its own server. One written out whole in a
collection is taken as it is only when the collection comes from the
post's own server. A post must be one of `Note`, `Page`, `Article`,
`Question`, `Audio`, `Video`, `Event`, its id must be the address it
was read from, and its author must be on the same server. A post
deleted here stays deleted. A server blocked here is not read.

A server that does not answer is left alone: it is not asked again
until the thread is read again.

## Served

A new post here has `<actor>/c/<id>` as its `context`, and its replies
inherit it. That address answers an `OrderedCollection` of the post and
its public and unlisted replies, in the order they were written, 50 a
page:

```json
{"id": "https://example.org/alice/c/42",
 "type": "OrderedCollection", "totalItems": 2,
 "first": "https://example.org/alice/c/42?page=1"}
```

Older posts keep the context they had.

Not done: the `Add` and `Remove` activities FEP-7458 sends to the
followers of a thread, and the owner of a thread of FEP-171b.
