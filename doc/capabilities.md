# Declared capabilities (FEP-844e)

Some of what a server can do cannot be seen in the objects it serves:
which HTTP signatures it accepts is one. FEP-844e lets a server say so,
in an `implements` list on the `Application` an actor names as its
`generator`.

Every actor here carries one:

```json
"generator": {
  "type": "Application",
  "name": "stabbypossum",
  "implements": [
    {"href": "https://datatracker.ietf.org/doc/html/rfc9421",
     "name": "RFC-9421: HTTP Message Signatures"}
  ]
}
```

The term `implements` is defined in the actor's own `@context`, so a
reader has no other document to fetch.

The list holds only what is true and cannot be told otherwise. Today
that is RFC 9421: deliveries signed that way are verified, with
`rsa-v1_5-sha256`, as are the older draft-cavage signatures. Ed25519 is
not verified and is not listed. What the objects show, such as quote
policies or intents in the WebFinger, is never listed, as the FEP asks.

There is no server-level actor, so FEP-d556 is not served: the
`generator` of each actor is where the list is read.
