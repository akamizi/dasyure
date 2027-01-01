# Dasyure

Dasyure is a usable ActivityPub server written in Ada.

At this stage it starts as a source-guided port of [snac2](https://codeberg.org/grunfink/snac2), especially for the visible interfaces and filesystem behavior. The long-term goal is not to pretend that Ada is C, but to carry the same small-server idea into a codebase with stronger type safety, better modularity, and a maintenance model that fits exposed Internet software.

The short version is: Daddy is Snac.

## Origin

Dasyure is a fork of [Stabbypossum](https://git.keinpfusch.net/loweel/stabbypossum),
an Ada/SPARK ActivityPub server by Uriel Fanelli, forked on 2026-12-16.
The original project's history, copyright and licence notices are retained;
see [LICENSE.md](LICENSE.md) and [NOTICE](NOTICE).

## Differences From Stabbypossum

Dasyure follows Stabbypossum's releases (currently 1.4.52+shamshir) and reads
its data unchanged. On top of that:

- **Skins.** Pika, Next, Paper, Modern and White, besides the default look,
  chosen in the browser; pages are built from blocks that a skin can move with
  CSS alone. See [docs/themes.md](docs/themes.md).
- **Installable web app.** A manifest and a service worker that caches static
  files only.
- **Stricter federation.** A signature speaks only for its own actor, and an
  object is believed only from its author's origin.
- **Quotes by consent.** A quoted post is shown when its author agreed, and a
  user chooses who may quote them and can withdraw a post from a quote
  (FEP-044f). See [doc/quotes.md](doc/quotes.md).
- **Forum view.** Home and hashtags can be shown as a list of discussions, with
  the replies that are new since the last visit. The followed hashtags are its
  sections, and "Your discussions" lists those the user started or wrote in.
  See [doc/forum.md](doc/forum.md).

  ![The forum view: discussions with their replies, the new ones marked, and
  the followed hashtags as sections](doc/pic/dasyure_forum.png)

  Thanks to the developers of [littleFedi](https://littlefedi.org/) for the
  idea.

- **Gallery.** A private page with the photos a user chose to see again, whole and
  by month. The starting idea is
  [littleFedi](https://littlefedi.org/)'s, whose Gallery shows every post with
  pictures or videos; this one has only the photos chosen by hand, shows them to
  nobody else and keeps no copies: what an author deletes is gone from here too.
  See [doc/gallery.md](doc/gallery.md).
- **Hashtags stay here.** A hashtag in a post opens its page on this server,
  where a button follows or unfollows it.
- **Stricter API.** Followers-only and direct posts are hidden from whoever
  they do not address, token scopes are enforced, and authorization codes work
  once.
- **Bounded input.** Each kind of request has its own body limit, and a post holds
  at most 50,000 characters, as advertised.
- **Storage.** The timeline has an index, the queue journal commits in groups,
  and its directory is synced on arm64 too.
- **Published images.** GitHub Actions tests and publishes `akamizi/dasyure`
  for amd64 and arm64.

Clients written for Stabbypossum's own extensions need one change: the old
`/api/v1/stabbypossum/` paths still work, but the form fields are now named
`dasyure_*` (`dasyure_draft`, `dasyure_group`, `dasyure_attachment_urls`,
`dasyure_attachment_descriptions`).

## Why

snac2 is fascinating because it proves that a single-person project can still implement a practical ActivityPub server without turning into a large platform. ActivityPub federation is difficult, and the protocol often feels much more complicated than it needs to be. snac2 approaches that problem with discipline: plain storage, small moving parts, and a bias toward direct, understandable behavior.

Dasyure exists because that approach deserves an Ada implementation.

This is not a claim that snac2 has specific security problems. It is a different engineering bet: C can be used extremely well by expert programmers, but Internet-facing C services also live close to classes of memory and data handling bugs that Ada is designed to make harder. Dasyure tries to keep the practical minimalism of snac2 while gaining Ada type and data safety.

Also, it is fun.

## Goals

- Keep the visible behavior close to snac2 while the port is young.
- Use snac2 as the design map: simple filesystem storage, simple processes, clear HTTP behavior, and as little machinery as possible.
- Avoid a database. The filesystem is the storage model.
- Keep configuration transparent and inspectable.
- Make the project suitable for small Docker deployments.
- Fit homelab-scale servers, including very small machines and NFS-backed storage.
- Stay aligned with snac2 development where that makes sense.
- Eventually let Dasyure grow its own features once the port has legs.

## Current Status

Current version: `Dasyure/1.4.52+shamshir`.

Dasyure runs live instances and is the software behind the author's own.

The project currently has working ActivityPub federation for the implemented
S2S flows, filesystem storage, Web UI work, WebFinger and actor output,
login/admin scaffolding, and the subset of the Mastodon client API implemented
by snac2. Comparative smoke tests exercise Dasyure and a real snac2 server
side by side.

If this sounds interesting, follow the project and expect the feature list and release notes to become useful as the implementation matures.

## Implemented So Far

The implemented list is intentionally conservative. It should only describe what exists in the code today.

- Ada project built with Alire.
- Filesystem-based server and user storage.
- User creation with local key material.
- WebFinger responses for local users.
- ActivityPub actor endpoint with local profile data.
- Web login and a Semantic UI client for home, federated and hashtag
  timelines, notifications, conversations, profiles, people, follow requests,
  bookmarks, pinned posts, followed hashtags, lists, and search.
- Installable progressive-web-app shell with a root-scoped manifest, icons
  and service worker. The service worker caches only static assets;
  authenticated HTML and API responses stay network-only, and logout clears
  the cache.
- The Web UI uses locally vendored Atkinson Hyperlegible Mono by default.
- Web composer and status controls for replies, media, content warnings,
  polls, scheduling, visibility, language, likes, reposts, bookmarks, pins,
  edits, deletion, and emoji reactions.
- Remote media attachments and remote custom emoji caching for inbound S2S
  posts.
- Settings UI for Mastodon-compatible profile fields and advanced local
  settings, including CSV contact-list import and asynchronous resettling.
- Inbox and shared-inbox request handling.
- Input, shared input, output, and local user queues.
- Signed ActivityPub delivery for S2S output, to the author's followers,
  the accounts the author follows (for a public post), the groups a post
  is sent to and the actors it mentions or answers, and nobody else; one
  copy per server through its shared inbox.
- HTTP signature checking for queued inbound S2S messages.
- Basic S2S handling for Follow, Accept Follow, Undo Follow, Create, Update, Delete, Like, Announce, EmojiReact, Ping/Pong, and Move behavior.
- Filesystem indexes for timeline objects, replies, likes, announces, emoji reactions, public objects, blocked instances, failed instances, and public hashtags.
- snac-style handling for content rejection filters, blocked hashtags, followed hashtag distribution, dropped DMs from unknown actors, and blocked/muted actors.
- The Mastodon client API subset implemented by snac2, including its OAuth
  authorization flow.
- A Debian 12 multi-stage container image and a single-replica Docker Swarm
  deployment with separate data and configuration mounts.
- Smoke tests that exercise the implemented HTTP and storage behavior and keep selected responses aligned with snac2.

## What It Is Not Yet

- It is not a complete ActivityPub server.
- It is not yet a conservative production recommendation for unattended public
  instances.
- It does not implement Mastodon's entire API, only the subset implemented by
  snac2.

Development installation is documented in [INSTALL.md](INSTALL.md). Container
and Docker Swarm deployment is documented in [DOCKER.md](DOCKER.md). Container
images use `akamizi/dasyure` as their example/publication target.

The interface can be given a light or dark mode and, independently, a skin:
how a skin is written, listed and checked is in [docs/themes.md](docs/themes.md).

An existing Stabbypossum instance can move to Dasyure without losing data:
the storage layout, accounts, posts, keys and sessions are read unchanged.
See [MIGRATION.md](MIGRATION.md) for the procedure and the compatibility
redirects/aliases kept for old URLs, environment variables and generated
files.

## Design Shape

Dasyure is meant to stay small.

The intended deployment model is a tiny ActivityPub instance for one person or a few users, especially in a homelab. The concrete target environment is Docker on small machines, such as ODROID-class nodes, with storage that can live on NFS. Ada plus Docker should make the executable and runtime environment highly reproducible, while filesystem storage keeps data visible and easy to reason about.

## Relationship With snac2

snac2 by grunfink is the reference, inspiration, and credit source for this project. Dasyure initially follows it as a port for the externally visible interfaces and for many internal storage and queue decisions.

The goal is not to redesign the product while porting it. The goal is to understand what snac2 does, reproduce the behavior in Ada, and then only add new direction once there is a solid foundation.

One intentional divergence is the browser admin login flow. snac2 exposes the
admin page through an HTTP Basic authentication challenge; Dasyure redirects
unauthenticated `/user/admin` browser requests to its OAuth-style Web UI login
page and then uses the `instance_ui` session cookie for the admin shell and Web
UI actions. The ActivityPub and Mastodon-compatible API compatibility tests
should not assume snac2-style Basic-auth behavior for Dasyure's Web UI.

## License

Dasyure is intended to be licensed under the European Union Public Licence, using the current version or later: `EUPL-1.2-or-later`.

## Acknowledgements

- Stabbypossum and Uriel Fanelli, the original project from which Dasyure is forked.
- snac2 and grunfink, for the design path and the practical approach this project follows.
- Braille Institute, for the Atkinson Hyperlegible font family used by the Web UI.
- OpenAI Codex, for refreshing my memory about Ada. The last time I seriously programmed in Ada, it was still called Ada 95 and ran on SGI machines.
- [OpenMoji](https://openmoji.org/), [Twemoji](https://github.com/twitter/twemoji), and [Noto Emoji](https://github.com/googlefonts/noto-emoji), for the bundled custom-emoji packs (see `static/dasyure/emoji-packs/README.md` for per-pack licenses and attribution).

## Contact

Dasyure issues and feedback: https://github.com/akamizi/dasyure

The original Stabbypossum project is by Uriel Fanelli:

- Email: `uriel.fanelli@keinpfusch.net`
- Matrix: `@uriel:chat.keinpfusch.net`
