# Feed actors

Status: built 2026-12-09.

## The rule

An RSS or Atom feed is a **local account** of a special kind: an ActivityPub
`Service` with `bot: true`, one per feed, whoever follows it. Following a
feed is following that account; every new entry is a post of that account.
Everything else — Home, notifications, replies, likes, boosts, Delete,
remote followers — is the ActivityPub path we already have.

Today (`src/feeds/`) a feed lives in the subscriber's `feeds.json` and its
entries are published as **public posts of the subscriber**: subscribing to
a newspaper republishes it to the subscriber's followers. This spec replaces
that.

## Identity

- **Name**: a readable slug plus a short hash of the feed URL, e.g.
  `@la_repubblica_3f9a@x.keinpfusch.net`.
  - Slug: from the feed title, else the host; lower case, `a-z0-9`, words
    joined by `_`, at most 24 characters.
  - Hash: hex of sha256 of the URL, 4 characters; longer when the name is
    taken or buried (a deleted name is never given again).
  - The account's `feed.json` holds the URL, so there is no URL→account
    table.
- **Profile**, from the feed:
  - display name = feed `<title>`;
  - bio = the feed's own description (`<description>` / Atom `<subtitle>`);
  - a profile field with the site link;
  - avatar = the feed `<image>` / Atom `<logo>`/`<icon>` / `itunes:image`,
    else the site's `/favicon.ico` (a PNG inside an ICO is taken out of it),
    else the RSS sign (`static/dasyure/feed-icon.png`). Downloaded
    into the account's `static/`, never hot-linked.
  - With its own picture, the name ends with `:xeno_rss:`, the small RSS
    sign, so the account still reads as a feed.
  - header = `static/dasyure/feed-header.jpg`, the same for every feed.
  - The profile follows the feed at every reading that changes it, with an
    Update of the actor.
- **Disk**: `user/<name>/user.json` with `"kind": "feed"`; `feed.json`
  beside it with the URL, ETag, Last-Modified, the NSFW flag, the entries
  seen, the posts kept with their pictures, the last reading and since when
  it fails. The timelines are the usual Maildirs.

## No login

- No password, no OAuth token, no app login: every login path refuses an
  account of kind feed, whatever is sent.
- Not on the landing page.
- It counts as an account wherever the instance counts accounts (nodeinfo,
  reputation thresholds): it is one, and the instance says so.
- Skipped by account expiry (inactivity, incomplete profile): only the
  administrator removes it. Skipped by the social-graph repair.
- Its notifications are not kept: nobody reads them.

## Adding a feed

- **Only the administrator** adds a feed, on the Feeds page (Settings →
  Feeds, the administrator's only): a URL that answers RSS or Atom, or an
  HTML page with
  `<link rel="alternate" type="application/rss+xml|application/atom+xml">`.
  The server creates the feed account; nobody follows it yet, the
  administrator included.
- The Feeds page also sets how often every feed is read (15 minutes to a
  day) and how many new entries one reading may post per feed (1 to 20);
  it lists the feeds with their NSFW switch and when each was last read.
- Each feed on the Feeds page has a Follow (or Unfollow) button for the
  administrator reading it: the follow of the API, from the page where the
  feeds are, so a new feed need not be looked up to be followed.
- To the administrator feed accounts are also local users, listed on the
  Users page with a feed mark; that is where one is deleted.
- Everybody, the administrator too, follows or not like any local
  account: a Follow, accepted at once. No other user and nothing from
  outside creates a feed account.
- First subscription: the entries already in the feed are marked seen
  (today's baseline); only newer entries are posted.

## Remote followers

- Allowed: a remote account may follow a feed account like any other; the
  Follow is accepted at once and posts are delivered to its inbox.
- The administrator is responsible for which feeds live here.

## Going away

A feed account disappears, with its posts, timelines and folder, only when
the **administrator deletes it** from the Users page, followed or not.
Unfollowing never removes it: an account with no followers keeps polling
and posting to its own profile.

The deletion takes three steps, one per reading, because what the account
sends goes through its own queue, signed with its own key; removed at once,
the Deletes of its posts died in the queue with it.

1. The click: every post is deleted and the Delete sent; the account is no
   longer read and no longer shown on the Users and Feeds pages. A reading is
   queued.
2. A reading that finds every deleted post gone from the server (or a day
   after the click): the local followers forget it on both sides, the remote
   ones get a Reject.
3. The next reading: `Delete_Local_User`, the account and its folder go and
   the name is buried.

Adding the same URL again, even during the steps, creates a new account.

## Polling

- One fetch per feed account, not per subscriber, at the interval of the
  Feeds page; conditional GET (ETag, If-Modified-Since).
- The first 50 entries are read. Of the unseen ones, the newest up to the
  page's limit are posted, oldest first; the other unseen ones of a fast
  feed are passed over. An entry that fails to post is tried again.
- After 3 days without a reading the profile says "Status=unreachable
  since …"; the account is not removed. A good reading takes it away.
- Outbound fetches go through the same guards as every other fetch.

## A post

- Each new entry becomes `Create(Note)` of the feed account through the
  normal local outbound path, as if written by hand.
- Content: the title in bold, the entry's text, the link. The text is the
  full body (`content:encoded`, Atom `content`) when the feed gives it, else
  its summary, without HTML; up to 500 words it is posted whole, longer it
  is cut at the full stop nearest to word 300. The link to the article
  always closes the post.
- `url` = the entry link; `published` = the entry date, never in the future,
  else the fetch time.
- `language` = the entry's language, else the feed's `<language>` /
  `dc:language`, else null — so "Show only posts written in these
  languages" applies to feeds too.
- Images (enclosure, `media:thumbnail`, `media:content`, at most 4, 2 MiB
  each): downloaded into the account's `static/` and attached; never
  hot-linked, so readers' addresses do not reach the site. No webmention is
  sent to the article's site.
- Visibility: public (owner, 2026-12-26), so a reader can boost it; it goes
  to audience like any public post ([audience.md](audience.md)). From
  2026-12-20 to 2026-12-26 it was followers only.
- `sensitive` when the administrator set the feed's NSFW flag (Users page);
  the flag belongs to the account, not to a subscription.
- The feed account never replies; replies, likes and boosts work as on any
  local post. Its notifications are not kept.

## Retention

A feed account keeps at most **40 posts**. A new post beyond 40 removes the
oldest, with its pictures and a Delete to whoever received it. The
day-based purge of the instance still applies on top.

## Migration

- At the first reading after the upgrade, every URL in every `feeds.json`
  becomes a feed account (feeds already in the system were added with the
  instance's consent) plus a Follow by that user; an NSFW flag on any
  subscription is set on the account.
- `feeds.json` is removed once every feed in it moved; one that could not
  stays in the file and is tried again at the next reading.
- The posts already imported as the user stay the user's and go with the
  user's retention.
- The per-user Feeds panel and its `/api/v1/dasyure/feeds` endpoints
  are gone; a followed feed is in Following like any account.

## Parser

`Parsed_Feed` carries the feed's title, description, link, image and
language; each entry its identity, title, URL, summary, content, date,
language and up to four images. The stream parser stops after the first 50
entries.
