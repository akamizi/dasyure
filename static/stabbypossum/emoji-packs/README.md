# Bundled custom emoji packs

These are pre-baked image assets for stabbypossum's custom-emoji feature
(`emojis.json`, per-account `display_name`/`note` tagging, post content,
and the emoji-reaction picker). They are static files served from
`/static/stabbypossum/emoji-packs/<pack>/`, part of the Docker image build,
not part of the runtime `basedir`.

Every pack is discovered and imported into the application's canonical emoji
catalog when the server starts. The PNG files stay on disk; only the compact
shortcode/path mappings are cached in memory. No manual merge into the
per-instance `emojis.json` is required. Entries use a site-relative path
(`/static/stabbypossum/emoji-packs/<pack>/<file>.png`), and
the canonical catalog resolves any value starting with `/` against the
instance's own `Config.Baseurl` at read time. The picker, outgoing content,
and emoji reactions all consume that same normalized map. A full
`https://...` URL (for an emoji hosted elsewhere) still works unchanged, and
a plain-text value (legacy emoticon-style replacement, not an image) is
untouched either way -- only a leading `/` triggers the resolution.

## Packs

| Pack | Shortcode prefix | Files | Source | License |
|---|---|---|---|---|
| `openmoji` | `om_` | 2453 | [OpenMoji](https://openmoji.org/) 17.0, 72x72 color PNG | CC BY-SA 4.0 ([LICENSE.txt](openmoji/LICENSE.txt)) |
| `twemoji` | `tw_` | 1870 | [Twemoji](https://github.com/twitter/twemoji) v14.0.2, 72x72 PNG | CC-BY 4.0 ([LICENSE.txt](twemoji/LICENSE.txt)) |
| `noto` | `noto_` | 1687 | [Noto Emoji](https://github.com/googlefonts/noto-emoji) (googlefonts), 72px PNG | Apache 2.0 / OFL ([LICENSE.txt](noto/LICENSE.txt)) |
| `xeno` | `xeno_` | 41 | Curated by the instance owner from a private icon collection; `xeno_rss` drawn for feed accounts | Owner's own images |

All three open packs are shortcode-named from the emoji's Unicode CLDR
annotation (e.g. `om_grinning_face.png`), lowercased and
underscore-separated. Skin-tone variants were excluded (base emoji only)
to keep the set to one entry per concept. Each pack keeps its own prefix
so multiple packs can be merged into the same `emojis.json` without
shortcode collisions between art styles.

## Catalog naming contract

Every bundled catalog generator and every hand-maintained bundled snippet
must emit shortcodes in the stable form `collection_emojiname`. The first
underscore is the namespace separator; everything after it is the semantic
name searched by the reaction picker. The snippet key includes surrounding
colons (for example `:xeno_bee:`), while the PNG filename is the same name
without colons (`xeno_bee.png`). A snippet contains one collection namespace.

The currently published namespace abbreviations (`om_`, `tw_`, `noto_`, and
`xeno_`) are stable federation identifiers and must not be renamed merely to
match their directory names. New catalog-generation code must add its chosen
namespace to both the key and filename before writing the snippet. Startup
import rejects bundled entries that omit either the collection or semantic
part. Picker searches begin only after three query characters and compare the
query with the start of the semantic part, so `:bee` finds `:xeno_bee:` while
`:xeno_` does not expand the entire xeno collection.

Deliberately **not** bundled: informally-aggregated "custom emoji" zips
circulating in the fediverse community (provenance/licensing per-image is
generally untracked), and any pack depicting copyrighted characters or
franchises (Alien, Predator, etc.) regardless of the hosting
site's own terms -- those terms cover the site's presentation, not the
underlying character design's copyright/trademark status.
