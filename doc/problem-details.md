# Refusals as Problem Details (FEP-c180)

When the inbox refuses a delivery, it says why in the RFC 9457 format,
`application/problem+json`:

```json
{"type": "https://w3id.org/fep/c180#no-applicable-addressees",
 "title": "no applicable destination", "status": 422}
```

Only `type`, `title` and `status` are sent. The FEP defines further
members, such as `actor`, `resource` and `principal`, which would name
accounts and can reveal a block; they are left out.

The status codes are the ones this server always answered: a refusal is
final for the sender whatever its number, so nobody's behaviour
changes. Where the FEP has no kind for a refusal, `type` is
`about:blank` and the title says it.

| Refusal | Status | `type` |
|---|---|---|
| nobody here is addressed | 422 | `#no-applicable-addressees` |
| an alias host given nothing for its alias | 403 | `#actor-not-authorized` |
| the sender's share of the spool is full | 429, with `Retry-After` | `#rate-limit-exceeded` |
| `followers_synchronization` asked unsigned | 401 | `#principal-not-authorized` |
| authorized fetch: a document asked unsigned, or with a signature that does not verify | 401 | `#principal-not-authorized` |
| authorized fetch: a signer the account's or the instance's rules block | 403 | `#principal-not-authorized` |
| authorized fetch: the signature could not be checked now | 503 | `about:blank` |
| bad signature or digest, bad JSON or content type, too large, unavailable | 400, 401, 413, 415, 421, 422 or 503 | `about:blank` |

What stays as it was:

- a delivery received twice is accepted again (202), since taking it is
  idempotent;
- the Mastodon API keeps its own `{"error": …}` answers;
- a deleted account's address answers 410 with its `Tombstone`.

When another server refuses one of our deliveries in this format, the
log line of the delivery carries its `type` and `title`. Nothing else
changes: a 4xx is final, as before.
