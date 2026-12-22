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

## Blocks

The app page is not one container with the pieces stacked inside it. It arrives
as a row of named blocks, so a skin can move them with CSS alone, and
differently on a phone than on a desktop:

| Block | Present on | Filled by |
| --- | --- | --- |
| `#xeno-nav` | every page inside the app, settings family included | the server |
| `#xeno-composer` | the views a reader can write from; today the home view | `ui.js` |
| `#xeno-app` | every page inside the app | `ui.js` (the view) |
| `#xeno-self` | the app views that show the reader's own card | `ui.js` |
| `#xeno-people-blocklists` | the people view only | the server |

A block is a top-level element of `<body>` carrying the class `xeno-block`, and
it carries no measure of its own: no width, no margin. The reading width lives on
a `.xeno-shell` inside it, so a skin that arranges blocks only says where they go
and does not fight a number. Two blocks keep a look of their own, which is not a
placement: `#xeno-nav` keeps the bar's band and colour (`xeno-top`), and
`#xeno-people-blocklists` carries its measure in place, as it did before blocks
existed. An empty block paints nothing, which is why the composer and the card
need no rule.

The app shell's body carries `xeno-app-page`, and that is what a skin's
placement rules hang from. The settings family does not carry it yet: those
pages are still built one by one, so a rule scoped to `body.xeno-app-page`
cannot reach them by accident.

A block is there exactly when the page has it, and the server decides: a
profile view already shows the account it is about, so it is sent without
`#xeno-self` at all. Key on presence, then, not on emptiness — `body:has(#xeno-self)`
and not `#xeno-self:empty`.

The default look is one column at every width. A skin that wants Pika's
three columns writes this and nothing else:

```css
@media (min-width: 1200px) {
  :root[data-skin="pika"] body.xeno-app-page {
    display: grid;
    gap: 1.75rem;
    grid-template-columns: 13rem minmax(0, 44rem) 16rem;
    grid-template-areas:
      "nav composer self"
      "nav body     self";
    justify-content: center;
    align-items: start;
  }
  :root[data-skin="pika"] #xeno-nav      { grid-area: nav; position: sticky; top: 1.5rem; }
  :root[data-skin="pika"] #xeno-composer { grid-area: composer; }
  :root[data-skin="pika"] #xeno-app      { grid-area: body; }
  :root[data-skin="pika"] #xeno-self     { grid-area: self; position: sticky; top: 1.5rem; }
}
```

A phone-first skin writes its own arrangement under `@media (max-width: 700px)`
— a bottom bar, the feed, the composer behind a button — with the same five
names. `scripts/check_skins.sh` refuses a block name that no page emits, because
a skin that names one has moved something that is not there and the page will
simply ignore it.

## The registry

`static/dasyure/theme.js` holds the list the picker shows and the early script
resolves against:

```js
var SKINS = [
  { id: "dasyure", label: "Dasyure", modes: ["light", "dark"],
    themeColor: { light: "#000000", dark: "#121316" } },
  { id: "pika", label: "Pika", modes: ["dark"],
    themeColor: { dark: "#22272b" } },
  // next, paper, modern, white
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
  which is how a ported theme loses itself one dead selector at a time;
- every `#xeno-*` block a skin names is one a page actually emits, because a
  missing block is silently ignored rather than reported by the browser.

`scripts/check_theme_dom.mjs` proves the behaviour of `theme.js` against stubs of
`document`, `window` and `localStorage`: a skin that no longer exists, storage
the browser refuses at load and at the moment of a choice, the system's dark
preference, a stylesheet whose marker has to survive every repaint, and the
picker opening, choosing, closing on Escape and marking the skin in use. The
stub drops `document.currentScript` after the first run, as a browser does, so a
marker read too late is caught rather than hidden. It needs `node`, so it skips
itself where there is none — which is the case in the CI builder, where the lint
still runs.

## The skins shipped

| Skin | Modes | What it looks like |
| --- | --- | --- |
| Dasyure | light, dark | the built-in look |
| Pika | dark | three columns from 1200px |
| Next | light, dark | narrow column, orange, small radii |
| Paper | light, dark | warm grey, inverted bar |
| Modern | light, dark | cards, two columns from 861px |
| White | light | white cards, pill buttons |

The default look keeps its light colours as literals in `ui.css`, so a skin with
a light mode cannot rely on the tokens alone: it also has to put the components
back on them. The "Colours on components" section of `next.css` is that set of
rules, and is a good start for a new skin.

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
