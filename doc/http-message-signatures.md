# HTTP message signatures in Stabbypossum

This document is the implementation contract for ActivityPub server-to-server
request signatures. It deliberately separates the two wire formats that exist
in the Fediverse. They have different grammars and different canonicalization
rules and must never be guessed from one another.

## Supported wire profiles

### Fediverse legacy profile (draft-cavage-http-signatures-12)

Stabbypossum accepts the `Signature` header and the
`Authorization: Signature ...` form. Parameters are parsed as a bounded,
comma-separated parameter list with quoted-string escaping. Duplicate,
missing, malformed, or unknown security parameters fail closed.

The supported algorithms are `rsa-sha256` and `hs2019` when the resolved actor
key is RSA. Both are verified as RSASSA-PKCS1-v1_5 with SHA-256. Stabbypossum does
not accept RSA-SHA1, HMAC, or an algorithm label that disagrees with the key
and verification primitive.

The declared `headers` order is preserved exactly when constructing the
signature base. Header names are compared case-insensitively and serialized in
lowercase. `(request-target)` uses the actual lowercase HTTP method and the
received request target, including an undecoded query. `(created)` and
`(expires)` use the corresponding signature parameters. Ordinary fields use
the received combined field value after HTTP whitespace normalization. A
declared component that cannot be reconstructed fails closed.

For ActivityPub POST requests, the signature must cover `(request-target)`,
`host`, `date`, and `digest`. The legacy `Digest` value must independently
match the received body. A signed `content-length` must also equal the raw
received field, AWS's parsed content length, the buffered binary size, and the
payload byte count; Stabbypossum never invents or trusts a framing length.

### RFC 9421 profile

Stabbypossum accepts matching dictionary members in `Signature-Input` and
`Signature`. The fields are parsed as RFC 8941 Structured Fields; legacy
parameter parsing is never applied to them. Multiple signatures may be
present. Stabbypossum selects a signature only when one label has a complete,
supported, policy-compliant input/value pair; ambiguity fails closed.

The initial cryptographic profile uses RSASSA-PKCS1-v1_5 with SHA-256, matching
Stabbypossum's existing RSA actor keys. The optional `alg` signature parameter may
be absent; when present it must be `rsa-v1_5-sha256`. Other RFC 9421 algorithms
are accepted only after the actor key model and cryptographic boundary implement
and test the exact primitive. Merely changing the `alg` string is forbidden.

For inbound ActivityPub requests, the covered components must include
`@method`, `content-digest`, and either the complete `@target-uri` or both
`@authority` and `@path`. `created` and `keyid` signature parameters are
required. Creation must be within the replay window; an optional `expires` must
be coherent and unexpired. `Content-Digest` uses RFC 9530 Structured Fields and
SHA-256 and must independently match the body.

The ordered covered-component inner list and the ordered signature parameters
are serialized canonically after validated Structured Field parsing, without
changing their declared order. Component identifiers are never sorted. Duplicate
equivalent identifiers, unknown derived components, incompatible parameters,
missing values, newlines, non-ASCII canonical values, and unsupported request
context fail closed.

As a narrow Fediverse compatibility concession, the parser tolerates optional
HTTP whitespace around a top-level Structured Field dictionary `=`. RFC 8941
does not serialize that whitespace. It is discarded before the canonical
`@signature-params` value is reconstructed, so a peer must still have signed
the strict RFC serialization; this tolerance cannot change the signature base.

Stabbypossum supports the RFC 9421 request components observable at its AWS
boundary: `@method`, `@target-uri`, `@authority`, `@scheme`,
`@request-target`, `@path`, `@query`, and `@query-param`; ordinary HTTP header
fields are also supported. `@status`, response `req` components, and trailer
`tr` components are not request-signature inputs and are rejected here.
Structured-field modifiers (`sf`, `key`, and `bs`) are currently rejected. The
AWS request boundary does not expose the raw/type-aware representation needed
to reproduce their RFC-defined value exactly, and Stabbypossum does not guess.

## Boundary and persistence rules

The HTTP boundary captures a bounded, ephemeral snapshot of the actual method,
request target, framing sizes, and all received fields. Duplicate field lines
are combined using HTTP field rules without reordering their values. The
snapshot exists only until verification completes.

Raw `Signature`, `Signature-Input`, `Authorization`, cookies, arbitrary request
headers, signature values, and canonical signature bases must never enter the
durable spool or logs. After verification, only the verified actor/key owner
may cross the spool boundary; its strict request-field allowlist remains the
second, independent safety barrier.

Actor-key discovery first performs the normal anonymous GET. A `401` or `403`
is treated as an Authorized Fetch challenge and retried once as a signed GET,
using the inbox's local user when available and otherwise the configured local
administrator. Other status codes retain their ordinary permanent/transient
classification and never trigger this fallback.

Debug logs identify the selected wire profile, label, algorithm, key ID,
ordered component names, freshness decision, digest decision, and final
classification. They never contain a signature value, private key, complete
canonical base, Authorization value, or payload.

## Rollout compatibility

Outbound ActivityPub requests remain draft-cavage `rsa-sha256` by default,
because this is still the broadly deployed Fediverse profile. RFC 9421 signing
is tested symmetrically and may be enabled only by an explicit peer capability
or configuration decision; accepting RFC 9421 inbound does not silently change
the production wire format sent to existing peers.
