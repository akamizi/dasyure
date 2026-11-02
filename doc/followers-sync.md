# Followers synchronization (FEP-8fcf)

Two servers can disagree about who follows whom: one lost a Follow, an
Accept, or an Undo. Mastodon and others put a small header on what
they deliver, so the other side can notice and mend it.

## The header

`Collection-Synchronization` carries three values:

- `collectionId`: the sender's followers collection;
- `url`: a page on the sender's server listing those of its followers
  who live on the receiving server, and nobody else;
- `digest`: those followers' ids, each hashed with SHA-256, the hashes
  xored together, in hex.

## What this server sends

Every `Create` addressed to a user's followers carries the header, for
the followers who live on the server it is delivered to; none when
nobody there follows the user. It is inside the signature, both the
draft-cavage and the RFC 9421 one.

`url` is `<actor>/followers_synchronization`. It answers only a signed
request, and lists only the followers on the signer's own server: a
server learns nothing it does not already hold. Unsigned, it answers
401.

The follower ids are kept in memory per user, and read again from the
followers folder when the folder changes.

## What this server does with one it receives

The inbox notes the header only when it is inside the signature, and
when `url` and `collectionId` are on the signer's own server. One file
per sender is kept under `followers-sync/`; the queue loop reads them
once a minute.

The loop computes the same digest from the follows kept here; only the
accepted ones count. When the two agree, nothing else is done. When
they differ, the actor that signed is checked: `collectionId` has to
be its `followers`. Then the list
is read, signed by one of the users here. A sender's list is read at
most once an hour.

| The sender's list | What is here | What is done |
|---|---|---|
| does not name the user | an accepted follow | the follow is forgotten; with the graph repair on, the Follow is sent again, once per account |
| names the user | a Follow still waiting | it is taken as accepted |
| names the user | nothing | the follow is written back, unless the user unfollowed them or a row stands on them |

A follow written after the header was sent is left alone: the sender
could not count it yet.

The FEP says to send an `Undo Follow` in the last case. This server
does not: if it lost its own files, it would otherwise unfollow, on
every server that sends the header, everybody its users follow there.
Writing the follow back is the repair that can be undone.
