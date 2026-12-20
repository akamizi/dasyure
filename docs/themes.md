# Skins

Dasyure has two independent appearance choices, both made per browser and both
kept in `localStorage`:

| Choice | Key | Values |
| --- | --- | --- |
| Mode | `dasyure-theme` | `light`, `dark` (absent: the system's preference) |
| Skin | `dasyure-skin` | an id from the registry (absent: `dasyure`) |

A *mode* is light or dark typography; a *skin* is a whole look, which may cover
one mode or both. `theme.js` reads both before the page paints, so the page
never flashes the wrong colours, and writes `data-theme` and `data-skin` on
`<html>`.

The skin called `dasyure` is not a file: it is the look the application has
always had, defined by `static/dasyure/theme.css` and
`static/dasyure/ui.css`. Every other skin is one stylesheet that layers on top
of them.

## What a skin may do

A skin may only:

1. redefine the `--xeno-*` custom properties, and
2. override `xeno-*`, Semantic UI and bare element selectors (`a`, `input`,
   `pre`, ...), always nested under `:root[data-skin="<id>"]`.

Rule 2 is what keeps skins composable: no rule of a skin can reach a page that
did not ask for it, because the scope is an attribute on `<html>`. It also
applies inside `@media`, and to a rule written on a single line.

A skin may not require new markup and may not assume JavaScript beyond
`theme.js` itself.

The font is not a skin's to choose. `static/dasyure/ui.css` declares Atkinson
Hyperlegible Mono and OpenDyslexic, self-hosted, and applies the stack with
`!important` to the whole interface: that is an accessibility decision of the
instance, not decoration, and a skin that overrode it would take it away from
whoever relies on it. A skin works around the letters, not on them. Making the
font a per-browser choice of its own would be a third setting beside mode and
skin, and is not one today.

Two things are easy to get wrong and the lint cannot see either. A selector that
names a class alone is wide: `.xeno-avatar` reaches the profile card's avatar,
which is placed by a rule of its own, so a skin that resizes it must say where
(`.xeno-status-header > .xeno-avatar`). And a colour is not a decoration when it
carries meaning: a link has to stay distinguishable from the text around it, by
an underline or by contrast, not by hue alone.

## The registry

`static/dasyure/theme.js` holds the list the picker shows and the early script
resolves against:

```js
var SKINS = [
  { id: "dasyure", label: "Dasyure", modes: ["light", "dark"],
    themeColor: { light: "#000000", dark: "#121316" } },
  { id: "pika", label: "Pika", modes: ["dark"],
    themeColor: { dark: "#22272b" } }
];
```

- `id` — the file name under `static/dasyure/themes/` and the value of
  `data-skin`. `dasyure` must be first: it is the fallback, and it has no file.
- `label` — what the picker shows.
- `modes` — the modes the skin covers. A single-mode skin forces that mode and
  hides the mode button; the stored mode is not overwritten, so going back to a
  two-mode skin restores the reader's choice.
- `themeColor` — the `<meta name="theme-color">` per mode, applied before the
  paint so a phone's browser chrome matches the page. The web app manifest keeps
  its own static colour: that one is the colour of the application when it is
  closed, and changing it would mean generating the manifest on the server.

## Writing a skin

1. Add `static/dasyure/themes/<id>.css`.
2. Add the entry to `SKINS` in `theme.js`.
3. Add `"/static/dasyure/themes/<id>.css"` to `PRECACHE` in `sw.js`. That list
   is the build's inventory of public static files, which the image smoke test
   reads; the browser does not get the file from it, because the page asks for
   the stylesheet with the build's `?v=` marker and the precache holds the plain
   path. What serves the skin offline is the existing `fetch` handler, which
   keeps every versioned `/static/` response in the cache on first use and
   returns it afterwards. Bump `CACHE_NAME` when the list itself changes, not
   per skin: the marker already carries the build.

The stylesheet usually starts by redefining the tokens, which is enough to
recolour every component at once:

| Property | What it paints |
| --- | --- |
| `--xeno-bg` | the page |
| `--xeno-surface` | panels, cards, the fill of a quote |
| `--xeno-raised` | insets: code blocks, open menus |
| `--xeno-hover` | a hovered row or button |
| `--xeno-line` | the hairline between posts |
| `--xeno-line-strong` | borders that have to be seen, such as inputs |
| `--xeno-text` | body text |
| `--xeno-muted` | metadata: handle, time, counts |
| `--xeno-link` | links and the accent edge of a quote |
| `--xeno-accent` | what asks for attention: a starred post, an active reaction, a failed field. In both built-in modes this is a red, and a skin that has no red should leave it alone rather than turn an error green |
| `--xeno-chart-blue`, `-green`, `-yellow`, `-red`, `-orange`, `-purple`, `-grey`, `-axis`, `-grid`, `-label` | the small charts |
| `--xeno-toggle-bg`, `-hover`, `-text`, `-border`, `-shadow` | the floating mode and skin controls |
| `--xeno-avatar-size` | how wide a post's avatar is. The nested replies and the content, the media, the poll and the controls are all indented by it, so this one property moves a whole post in and out |

Geometry, weight and decoration — radii, round avatars, underlined links — are
the second half of a skin and need real selectors under the same scope. The
class names are the ones `ui.js` and `ui.css` already use; `Pika` in
`static/dasyure/themes/pika.css` is a worked example of both halves, including
its single breakpoint at 768px.

Readability is part of the contract: text should keep 4.5:1 against what it sits
on, edges that carry meaning 3:1, and a field's border is such an edge once the
field sits on the page's own colour. Contrast can be measured on paper before
anything is committed, and Pika's file says what each of its choices measures.

## The checks

`scripts/check_skins.sh` runs from `tests/run_all.sh`, so the test image builds
it too, and refuses to let a skin drift:

- a skin in the registry has a file, and a file has an entry;
- every skin but the first is in the service worker's `PRECACHE`;
- every selector in a skin's file begins with `:root[data-skin="<id>"]`, inside
  `@media` as well;
- every `xeno-*` or `ui-*` class a skin names exists somewhere in the sources,
  which is how a ported theme loses itself one dead selector at a time.

`scripts/check_theme_dom.mjs` proves the behaviour of `theme.js` against stubs of
`document`, `window` and `localStorage`: a skin that no longer exists, storage
the browser refuses at load and at the moment of a choice, the system's dark
preference, a stylesheet whose marker has to survive every repaint, and the
picker opening, choosing, closing on Escape and marking the skin in use. The
stub drops `document.currentScript` after the first run, as a browser does, so a
marker read too late is caught rather than hidden. It needs `node`, so it skips
itself where there is none — which is the case in the CI builder, where the lint
still runs.

## What a skin does not reach

An operator's welcome template that carries its own
`<link rel="manifest">` never receives `theme.css` or `theme.js`: the built-in
landing page gets them because it declares no manifest, and
`Append_Greeting_Template` is what injects `PWA_Head`. Such a template already
loses dark mode today, and with skins it would lose those as well. Fixing it
means changing the Ada, and is out of scope here.

## Attribution

Skins adapted from other projects keep their attribution in `NOTICE` and at the
top of the stylesheet. A project that declares no licence can still be a source
of colours and intent, but not of code: Pika is in that position, and its rules
were written from scratch against our markup.
