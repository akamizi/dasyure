# Authorized fetch and the instance's actor (FEP-d556)

Authorized fetch is what Mastodon calls Secure Mode: a GET for this
server's ActivityPub documents has to be signed, so the server knows
who reads them and can refuse whom it blocks. It is not part of
ActivityPub; Mastodon made it common.

## The instance's actor

`/actor` is the server's own actor, an `Application`. It has a key,
made at the first start and kept in the signing keystore like an
account's, so it can sign. WebFinger finds it (FEP-d556):

```
GET /.well-known/webfinger?resource=https://example.org/
```

answers a link with the `rel` `https://www.w3.org/ns/activitystreams#Service`
to `/actor`, and the same with `self`. With one or more `rel` in the
query, only the links of those relations are given (RFC 7033).

`/actor` is always served, signed or not: a server checking a signature
from it reads its key there.

## Who signs a GET this server makes

| The GET is made | Signed by |
|---|---|
| for an account: a thread it opens, a search, a follow, its timeline | that account, so a followers-only post it may read is given |
| for nobody: the key of a signature received, a boost for the Federated timeline, the followers of FEP-8fcf, a report sent to another instance | `/actor` |

A key behind authorized fetch is asked for unsigned first and, on 401
or 403, again signed. Without the instance's key the administrator
signs, as before.

Two jobs still sign as the administrator: the check that refills the
Federated timeline and the purge of a whole instance, whose work runs
in the administrator's queue.

## Turning it on

On the administrator's page of rules on remote instances, the box
**Authorized fetch**. It takes effect from the next request. While it is
ticked, a GET with `Accept: application/activity+json` for an account's
documents (posts, outbox, followers and following, featured, threads,
replies) gets:

| The request | The answer |
|---|---|
| from somebody signed in here | as always |
| unsigned, or a signature that does not verify | 401 |
| signed by an account, or from an instance, that the account's rules or the instance's block | 403 |
| signed, and the signature cannot be checked now | 503 |
| signed by anybody else | as always, with the usual visibility |

The account itself, asked unsigned, is given reduced to what checks a
signature from it: `id`, `type`, `preferredUsername`, `inbox`, `outbox`
and `publicKey`. A server that reads keys without signing can still
check what this server delivers. Signed, it is given whole; signed by
somebody the rules block, it is given reduced, never refused. Handing
out the key and the flags are two layers apart: a server that cannot
read the key cannot check what is delivered to it.

Every such answer carries `Vary: Signature`, so a cache does not give
one reader what was meant for another.

Web pages, WebFinger and NodeInfo stay public.
