# Search consent (FEP-5feb, FEP-268d)

An author can say whether their posts may be found by a search on a
server they were not sent to. Two FEPs carry it:

- FEP-5feb: `indexable` on the actor, true or false; absent means
  false;
- FEP-268d: `searchableBy` on a post, or on its author: everybody, the
  author's followers, or named accounts. It wins over `indexable`.

## The search here

The search, for signed-in users only, reads two timelines:

- **Home**: what was delivered to the user. It is theirs, and it is all
  searched, as before.
- **Federated**: public posts that reached this server. A post found
  only here is found when:
  - its author is the user;
  - or its `searchableBy`, else its author's, names everybody, the user,
    or the author's followers while the user follows the author;
  - or, when neither says anything, its author is `indexable`.

The author is read again at every search, so an author who stops being
indexable stops being found.

## In the name of the copy

When a post reaches a timeline, its copy's name gets one more field:
`i` when it may be found (the author is indexable, or the post has a
`searchableBy`), `n` when it may not:

    <arrival>_<posted>_<entry>_<object>_status_<version>_n.json

The search passes over `n` copies of the Federated timeline without
opening them, so its budget of 5,000 posts goes to posts that can be
found. Copies written before have no such field and are read as
before. A post kept `n` stays so if its author later becomes indexable;
posts that come after are found.

## Published here

The Account panel has "Let other servers' search find my public
posts". It is published as `indexable`, and it is off unless the user
turns it on. While it is off, the account's public pages answer with
`X-Robots-Tag: noindex`.

Posts carry no `searchableBy`: they inherit the actor's choice.

This is advisory. It is honoured by the servers that read it, and it is
not a guarantee.
