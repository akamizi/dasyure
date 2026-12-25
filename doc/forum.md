# The forum view

Home and the page of a hashtag can be read in two ways, with the switch at
their top: `Timeline`, the default, and `Forum`, a row for each discussion.
The choice is kept in the browser.

A row has the title of the first post of the discussion, its author, how many
replies there are, who wrote the last one and how many are new. Opening it goes
to the first new reply. The title is the content warning, else the first line
of text, else what the post shows (an image, a poll).

"Only with replies", on at first, leaves out the discussions nobody has replied
to, but for the reader's own. That choice too is kept in the browser.

In a hashtag's page, "New discussion" opens the box for a new post with the
hashtag in it.

## What is new

- The first time a user opens the view, nothing is new.
- In a discussion never opened, the replies published after that first time are.
- In a discussion opened before, every reply that has not been on the page is,
  even an old one that arrived late. A discussion can be opened in the middle,
  as from a notification: the replies that page did not show stay as they were.
- One's own replies never are.

A reply is read when its discussion's page has shown it, whichever view that
page was opened from.

What was read is in `user/<uid>/forum.json`:

```json
{"since": 1798000000,
 "discussions": [{"root": "<key>", "opened": 1798000100, "read": ["<key>"]}]}
```

A key is the first 16 digits of the MD5 of a post's id. The 500 discussions
opened last are remembered; when one is dropped, `since` moves to when it was
last opened, so that what was read does not come back as new. The file is only
of the forum view: without it everything else works, and the version of the data
does not change.

## Routes

All three need a signed-in user.

| Route | Answer |
|---|---|
| `GET /api/v1/dasyure/forum/home` | the rows of Home |
| `GET /api/v1/dasyure/forum/tag/<tag>` | the rows of a hashtag |
| `POST /api/v1/dasyure/forum/read` | marks as read what a page shows |

A row is
`{id, title, account, emojis, created_at, boosted_by, replies_count,
replies_more, new_count, last_account, last_at}`. The next page is in the `Link`
header; a page may be empty and still have a next one. `title` is plain text.
With `?answered=1` the rows are only those with replies and the reader's own.

The body of the `POST` is `{"id": "<post opened>", "shown": ["<id>", ...]}` and
its answer `{"new": ["<id>", ...]}`, the replies that were new until then.

## Limits

- Discussions are grouped when the view is opened: a page reads at most 200
  entries of the timeline and has at most 20 discussions.
- From a reply, at most 100 steps up are made to find the first post. In a
  discussion at most 200 replies are visited; beyond 50 the row says `50+`.
- A discussion is where its newest entry on the page is. Going on with "More",
  one that was already listed is not listed again.
- "Only with replies" goes by the replies this server has, the author's own among
  them.
- A hashtag has only the posts that reached this server.
- A reply that this server has but that did not enter Home is counted, and does
  not bring an old discussion back to the top.
- Posts of people blocked or muted, and hidden posts, are neither rows nor
  counted; the replies to them are.
