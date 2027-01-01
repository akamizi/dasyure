# Smoke test

One command, about a minute, no real peers:

```sh
XENO_IMAGE=dasyure:counters-amd64 python3 smoketest/smoke.py
```

The phases that restart the server, with hangs armed or killed under load,
take as long as the rest. They can go at the same time, in a container of
another name:

```sh
python3 smoketest/smoke.py --no-stall --no-crash &
XENO_CONTAINER=xeno-smoke-restarts python3 smoketest/smoke.py --only-restarts &
wait
```

What runs:

1. `peer_stub.py` — a fake ActivityPub peer (S2S only): webfinger, nodeinfo
   2.0/2.1, host-meta, actors, collections, objects; it signs what it sends,
   verifies the HTTP Signature of everything Dasyure delivers to it,
   auto-accepts Follow and records every request. It never serves a C2S API.
2. Dasyure from the amd64 image, plain HTTP behind a local TLS proxy
   (`vjm_runner.tls_fixture`), advertised as https like production. The
   stub sits behind a second TLS proxy; the container trusts the smoke
   certificate through a bundle mounted over `/etc/ssl/certs/ca-certificates.crt`.
   Before the book, a few ordered phases set state up through the real
   interfaces; one of them drives the Import / export settings page: the
   four lists come out as Mastodon's CSV, and a blocked, a muted and a
   followed list go back in, each through its spool jobs, until the page
   counts them and the relationships show them.
3. `smoke.py` builds one VJM book: every use case is a session — a signed
   S2S delivery to `/inbox` as GTS/snac would send it (Create, Update,
   Delete, Like, Announce, reply, Undo, EmojiReact, Block, Flag, Move,
   Reject, bad digest, unsigned), an ordered pause for the spool, then the
   C2S read that proves the effect (home timeline, entry counters), plus
   the response-only cases of `http_cases.json`. C2S uses one OAuth bearer
   token. All sessions run in parallel.
4. After VJM: the JTL is checked (every mismatch reported), the Dasyure
   log must contain no `"level":"error"`, and every activity the stub
   received must carry a valid signature.
5. nuclei DAST: the fuzzing templates of the standard nuclei set
   (`~/nuclei-templates/dast`) run against the same instance, over the
   parameters a reader and a client really send -- WebFinger, account
   lookup, the blog, the OAuth door and the authenticated C2S reads, with
   the smoke's bearer token.  A finding at `low` or above fails the run,
   and so does any `"level":"error"` line the fuzzing drives into the
   Dasyure log: bad input is to be refused, not choked on.  The
   targets it used are in `nuclei-targets.txt`, its findings in
   `nuclei-dast.jsonl`.  About fifteen seconds; `--no-nuclei` skips it.
6. `operf -p <dasyure pid>` runs for the whole VJM phase; the per-library
   report (`opreport --long-filenames`) lands in the artifacts. It needs
   `kernel.perf_event_paranoid <= 1` (see `/tmp/fissa.sh`); without it the
   run still passes and `operf.log` says why.

The spool fsyncs every step, and the instance's data lives under the
artifacts directory: keep it on tmpfs.  On a disk filesystem each job
costs several times more, the queue falls behind the parallel sessions,
and the checks read timelines the spool has not reached yet -- the
failures look like a broken spool and are only a slow disk.

Artifacts (`DASYURE_SMOKE_ARTIFACTS`, default `/dev/shm`): `smoke.jmx`,
`results.jtl`, `dasyure.log`, `stub-inbox.json`, `stub-served.json`,
`coverage.json`, `nuclei-targets.txt`, `nuclei-dast.jsonl`,
`nuclei-dast.log`, `opreport-libraries.txt`. Each phase prints `ok <phase> +Ns`.

Options: `--settle-ms` (pause between delivery and check, default 6000),
`--no-operf`, `--no-nuclei`.

Leak rounds (after the fan-out's metadata count, before the crash): the
2,000-copy fan-out ten times in one server while alice delivers twice a
second, 120 a round; after each round, once the spool's memory states are drained,
the live heap (malloc's own count, the `data-bytes` of "heap in use" on
the Stats page), VmRSS and RssAnon are taken, in `leak-rounds.json`.
The least heap of rounds 8-10 may be at most 3 MiB over the least of
rounds 3-5; RSS is reported only (it moves with the two arenas' free
memory and the 60 s trim, not with what is held).  About fifteen
minutes.  `--leak-rounds N` (off by default; run it with `--leak-rounds 10` when memory or queue code changes), `--leak-settle S` (65 takes
memory after the trim), `--only-leak` (only them, after the start),
`--leak-prefill 2000,2000` (inbound sent first, measured stage by
stage).  For live allocation stacks run the image's unstripped twin
with `DASYURE_SMOKE_TWIN=1` and attach
`sudo memleak-bpfcc -p <pid> -O /proc/<pid>/root/usr/local/lib/dasyure/dasyure --combined-only`.

## Corpus: how real peers talk

`python3 smoketest/record_peers.py [snac|honk|gts ...]` starts each real
peer in a container on its own loopback address (behind http/https
proxies with the smoke certificate), puts the stub in front of it and
drives one relationship and one conversation both ways. Everything the
peer delivers to the stub (signed S2S, verbatim headers + body + signature
verdict) and every client call with its response (Mastodon API for snac2
and GoToSocial, Honk's `/api` for Honk) is saved under
`corpus/<peer>/`: `s2s/NN-Type.json`, `c2s.json`, `served.json`,
`peer.log`. Recorded once; rerun only to refresh the corpus (needs the
peer images `snac2-fed-test`, `honk:fed-test`, `superseriousbusiness/gotosocial`
and the snac2 checkout next to this repository). ~2 minutes for all three.

Peer quirks the corpus documents: Honk signs `host` without the port it
sends and boosts/deletes through `zonkit`; GoToSocial wants a
`User-Agent`, signed actor fetches, a `featured` collection, `@context` on
standalone objects, and finds remote accounts by URL; snac2 does not
federate Block.

`smoke.py` replays the corpus: for every recorded peer one ordered session
re-addresses each activity to Dasyure (the peer's user becomes a stub
actor, the stub's recorded note becomes a local status), keeps the body
shape and the peer's signature header set, signs it with the stub key and
verifies the effect through C2S after each step (post in Home, counters
up and down, edit, delete). The local user follows each replaying actor
first, as it followed the real peer during recording.

The recorded **C2S** calls of snac2 and GoToSocial are replayed too: one
session per peer runs its client calls in order against Dasyure (its own
stub actor and a note by it as the target; posted/reply ids captured at run
time), expecting the recorded HTTP status and, for every response object,
at least the keys that *all* recording peers returned — the Mastodon core a
client can rely on, not one implementation's extras.

## Access rules

`authz.py` starts an instance of its own behind the same TLS proxy and checks
what a peer or a client must not be able to do: sign for another actor or
domain, read a followers-only or direct post, act beyond its token's scopes,
obtain a user's token without an authorization code, post over the advertised
limit.

```sh
XENO_IMAGE=dasyure:counters-amd64 python3 smoketest/authz.py [signer forwarded domain visibility scopes grants length]
```
