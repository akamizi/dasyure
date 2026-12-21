# Layout blocks and page skeletons

Design, 2026-12-21. Companion to `docs/themes.md`, which describes what a skin
may do; this document describes what a page is made of, so a skin has something
to arrange.

## Intent

A skin should be able to put the pieces of a page where it wants them — and
differently on a phone than on a desktop — with CSS alone. Today it can shade
them, round them and resize them, but it cannot move them: the app page always
arrives as navigation, the reader's card and one main block with the compose
form trapped inside it, and each of those blocks carries its own width and
centring with `!important`, so a skin that wants a grid has to undo them first.
The three-column Pika skin exists in exactly that shape: a layout block that
fights the stylesheet it builds on.

The second half is the pages the server draws. Their markup lives inside
`dasyure_ui.adb` — 5786 lines, 134 subprograms, 71 of which return a `String`
built by concatenation, at 663 `& "<…"` sites. Those fragments are built on the
secondary stack, which a task keeps for the rest of its life: this is the cost
the `Dasyure_Page` builder was written to avoid, and the fragments never moved.

So the work is in two parts that share one vocabulary: give the pages named
blocks (A), and take the page skeletons out of the Ada into files that are
compiled in (C3).

## What exists today

| Page | Bytes | Shape | How it is built |
| --- | --- | --- | --- |
| App shell (`/‹uid›/admin…`) | 3777 | nav, self card, view | `Dasyure_Page` plus `Top_Nav`, a `String` function |
| Settings family (9 pages) | 10309 | nav, admin layout with sidebar | `Dasyure_Page` plus `Admin_Styles`, `Settings_Sidebar` |
| Public profile (`/@‹acct›`) | 4218 | nav, profile card | `Public_Page`, concatenation, 2 KB inline `<style>` |
| Public conversation | 4600 | nav, post, feed | `Public_Status_Page`, own head |
| Landing (`/`) | 2930 | operator template, else built-in | `Append_Greeting_Template` from disk |
| Login (`/oauth/dasyure-ui-login`) | 2744 | one form | `OAuth_Login_Page`, concatenation |
| Visitor pages (3) | 2500 | one card | `Visitor_Page_Head`, own inline `<style>` |

The app's eighteen views are not server-rendered: `ui.js` (2693 lines) draws
them from the API into `#xeno-app`. That split is good and stays. It also means
the app's layout freedom comes entirely from the shell: if the shell is a fixed
trio, no amount of CSS can move the compose form into a side column.

The measures differ per page and stay as they are: `.xeno-shell` is 760px in the
app, the landing and the public pages use 980px, the admin layout 62rem, the
settings form 52rem. This change does not touch those numbers; it only moves
where they are written, so that a skin can place a block without fighting them.

Nothing in the UI layer is translated: zero calls to a translate function in
`dasyure_ui.adb`. Escaping is explicit and centralised in `HTML_String` and
`Bio_HTML`. The smoke suite (`smoketest/http_cases.json`, 13 cases) asserts a
few page facts, and `scripts/image-smoke.sh` fetches every precached asset.

## Goals

- A skin can place a page's blocks freely with CSS only, including different
  arrangements per breakpoint.
- The page skeletons are files a person can read and edit without touching Ada
  logic.
- No new per-request cost. Page bytes stay the same; what is on the secondary
  stack today may move to the heap.
- The default look is unchanged, page widths included, and pages still work
  without JavaScript.

## Non-goals

- A template language. No loops, no conditionals, no expressions in the skeletons.
- HTML of its own for a skin. Skins stay CSS, as `docs/themes.md` says. Blocks
  are for the skin; skeletons are for the build.
- Rearranging what is inside a view. The eighteen views keep their structure.
- Layout decided by JavaScript. Profile, login and landing are server-drawn so
  they can be read without scripts.

## Anti-goals

- A file read or a parse per request. The greeting template already reads its
  file on every landing request (`Safe_Read_Template` → `Read_File`, no cache);
  that path is a warning, not a model.
- Bigger pages, or more JavaScript, to buy flexibility.
- A change that leaves the smoke cases, the no-JS pages or the legacy URLs
  different from what they are now.

## Constraints

- Ada 2022 on GNAT FSF through Alire, statically linked; no new runtime
  dependency, no new library in the image.
- Skeletons are compiled in: the server reads no skeleton from disk at runtime.
- The generated Ada is committed, and a test regenerates it and fails if the
  committed copy has drifted.
- Block names are a contract: a skin may only name blocks that exist, and the
  lint enforces it.
- Pika's layout block must end up without `!important` on *placement* (grid
  areas, columns, position, width, margin). Its colour overrides keep theirs:
  they beat `ui.css`'s own `!important`, which is a separate fight.

## Approaches considered

**A. Blocks in a row.** The page becomes a row of named blocks at the top level
— navigation, composer, view body, the reader's own card — with the measure
moved onto an inner wrapper. `ui.js` fills the block that exists instead of
appending to one container. A skin arranges the blocks with
`grid-template-areas` and its own media queries. *Trade:* zero runtime cost,
small diff, prerequisite of everything else. *Limit:* the movable units are
those blocks; the inside of a view stays ours.

**B. A plus a declared layout file.** As A, with each skin able to ship
`themes/<id>.layout.css` against a documented vocabulary, checked by the lint.
*Trade:* a sanctioned place for layout; more tooling. Deferred: A already gives
the freedom, B pays once a second skin wants a layout of its own.

**C1. Templates compiled into Ada, logic and all.** Every fragment moves to a
template with conditionals and loops. *Trade:* full separation, but it means a
template language and re-homing 663 concatenation sites — the risky half for a
benefit the pages do not need.

**C2. A parser at startup.** Templates parsed once into a tree, rendered per
request. *Trade:* editable on a deployed instance; a 600–900 line renderer, an
arena, and a bug there is a bug on every page.

**C3. Skeleton files, content in Ada (chosen, with A).** Only the page skeletons
— where the blocks sit in the document — live in files. A generator turns each
into one static Ada table of `literal chunk | slot`; emitting a page walks the
table and calls a filler for each slot. No parser, no template language, no
per-request cost, and the fragments can move off the secondary stack as they are
touched.

C1 and C2 were dropped for this round: they buy per-page control nobody asked
for, at the price of a language.

## The design

### 1. The block vocabulary

A block is a movable unit: a top-level element of `<body>`, with a stable `id`
and the class `xeno-block` in the same attribute. The existing classes stay
first, so `class="xeno-top"` remains a substring of the attribute where the smoke
cases look for it.

| Block | Present on | Filled by |
| --- | --- | --- |
| `#xeno-nav` | every page inside the app, settings family included | the server (`Top_Nav`) |
| `#xeno-composer` | views that compose; today the home view | `ui.js` |
| `#xeno-app` | every page inside the app | `ui.js` (the view) |
| `#xeno-self` | app views that show the reader's card | `ui.js` |
| `#xeno-people-blocklists` | the people view only | the server |

A block is present exactly when the page has it. The server decides, because it
already knows: on the account view it does not emit `#xeno-self` at all, so a
skin keys on presence (`body:has(#xeno-self)`) and never on emptiness. There is
no `:empty` rule to depend on, and nothing to synchronise between the two sides.

The public profile, the public conversation, the landing and the login are not
"pages inside the app" and keep their own shapes; they gain the skeleton of
their kind but no block vocabulary. `#xeno-people-blocklists` keeps the id it has
today; it gains `xeno-block` and nothing is renamed.

The measure moves inward: a block carries no width and no centring, and the
server emits, inside it, the `.xeno-shell` (or page-specific wrapper) that holds
the reading width. A skin that arranges blocks overrides placement only, because
nothing is fighting it.

### 2. The app shell (A)

```html
<body class="xeno-app-page">
  <header id="xeno-nav" class="xeno-top xeno-block">…navigation…</header>
  <section id="xeno-composer" class="xeno-block"></section>
  <aside id="xeno-self" class="xeno-block" aria-live="polite"></aside>
  <main id="xeno-app" class="xeno-top-safe xeno-block" data-view="…">…loader…</main>
  <section id="xeno-people-blocklists" class="xeno-shell xeno-people-blocklists xeno-block">…</section>
</body>
```

The `data-*` attributes stay where they are, on `#xeno-app`, because `ui.js`
reads them from the main element today.

`#xeno-composer` and `#xeno-self` arrive empty and `ui.js` fills them with a
`.xeno-shell` wrapper of its own; on a page with no script they are simply
empty, which costs no rule: an empty block with no wrapper has no height and no
border. `#xeno-app` keeps the loader the server puts there, so nothing flashes
and the no-JS page still says something is happening.

`ui.js` changes shape, not amount: `timelinePage` and its siblings look up
`#xeno-app` for the view body and `#xeno-composer` for the compose form, instead
of appending both to one container. Everything else in the rendering is
untouched.

Settings pages keep their two-column `xeno-admin-layout` inside `#xeno-app` and
do not emit `#xeno-self`, exactly as today; a skin that arranges blocks arranges
settings with the single `#xeno-app` block.

### 3. The page skeletons (C3)

A skeleton file per page shape, in `src/ui/pages/`. This round builds the two the
app needs; the other five shapes are the same mechanism applied later (§7):

```
app-shell.html        the eight app views          this round
app-settings.html     the nine settings-family pages   this round
public-profile.html   /@acct                       later
public-status.html    the conversation page         later
landing.html          the built-in landing only     later
login.html            /oauth/dasyure-ui-login       later
visitor.html          authorize, share, leave       later
```

A skeleton is HTML with slots marked:

```html
<!doctype html>
<html lang="en">
<head>
  {% head %}
</head>
<body class="xeno-app-page">
  {% nav %}
  …
</body>
</html>
```

Two markers only: `{% name %}` and nothing else. A skeleton that needs a
conditional is a skeleton that needs the Ada around it.

`tools/page_skeletons.pl` (Perl, as `tools/shared_objects.pl` already is) reads
the files and writes `src/ui/dasyure_page_skeletons.ads` and `.adb`:

```ada
--  Generated from src/ui/pages/*.html.  Do not edit.
package Dasyure_Page_Skeletons is
   type Slot is (Head, Style, Nav, Composer, Body, Self, Sidebar);

   generic
      with procedure Fill (Which : Slot; Page : in out Dasyure_Page.Page) is <>;
   package Emit is
      procedure App_Shell (Page : in out Dasyure_Page.Page);
      procedure App_Settings (Page : in out Dasyure_Page.Page);
   end Emit;
end Dasyure_Page_Skeletons;
```

A later shape adds its file, its slots and its procedure; nothing already
generated changes.

Each generated procedure walks a static table — literal chunk, or slot — and
calls `Fill` for the slots. A chunk is a `constant String`, so it costs what the
same literal costs in the Ada today; the table is a `constant array`, so the walk
is one loop and no allocation of its own. The calling side keeps its logic: which
title, whether there is a sidebar, whether a block is emitted, and what each slot
gets. `if`, loops, escaping and every value stay in Ada.

The landing needs a word of its own, because it already has a template feature.
`Append_Greeting_Template` reads an operator's `greeting.html` and substitutes
`%host%`, `%instance_title%`, `%userlist%` and the rest; that behaviour is
documented and is **not** touched. `landing.html` replaces `Default_Template`
only — the built-in page used when the operator supplies no file. So the two
dialects never meet in one path: `%name%` is an operator file substituted at
request time, `{% name %}` is a slot compiled at build time. The cost of the
existing per-request read stays where it is; fixing it is a separate change, out
of scope here and noted as a candidate.

The generated pair is committed. `tests/run_all.sh` runs the generator into a
temporary directory and diffs it against the committed copy, failing when a
skeleton was edited and the Ada not regenerated — the shape the repository
already uses for `tools/shared_objects.pl`.

The 2 KB of inline `<style>` that `Public_Page` and `Visitor_Page_Head` carry
travels through a `Style` slot when their stages come; folding it into `ui.css`
is a separate change with a visual risk of its own.

### 4. Cost

- Bytes per page: unchanged. The literal text moves from Ada source to skeleton
  and back into Ada source, the same characters in the same order.
- Per request: unchanged. One loop over a constant table instead of a chain of
  `&` and `Add`; no allocation, no file read, no parse.
- Memory: the tables are `constant`, so they live with the other literals; the
  code is smaller because the skeletons are data rather than a chain of `&`.
- Potential saving, not required: the fragments still returning `String` (71
  functions) can move to `Add (Page, …)` as they are touched, taking the settings
  page's 10 KB off the serving task's secondary stack. Do it where the change is
  local; a wholesale rewrite is C1 and was not chosen.

### 5. What a skin writes

The default look stays one column at every width. A skin that wants Pika's
arrangement writes this and nothing else:

```css
@media (min-width: 1200px) {
  :root[data-skin="pika"] body.xeno-app-page {
    display: grid;
    gap: 1.75rem;
    grid-template-columns: 13rem minmax(0, 44rem) 16rem;
    grid-template-areas:
      "composer composer self"
      "nav      body     self";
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
— bottom bar, feed, composer behind a button — with the same five names.

Pika's current layout block is rewritten in this form. Its placement
`!important`s go, and the composer lands where the preview has it, which the
skin could not have before.

### 6. Checks

- `scripts/check_skins.sh` gains a vocabulary check: a skin may only name blocks
  that exist, read from the generated Ada, so a renamed block cannot leave a skin
  silently dead.
- `tests/run_all.sh` gains the generator drift check.
- `smoketest/http_cases.json` gains cases asserting that each page carries its
  blocks (ids present, `#xeno-self` absent on the account view, the profile page
  readable without scripts). Existing cases keep passing untouched: the
  `class="xeno-top"` substring still matches because the old classes stay first.
- The visual bench used for the skins work stays a scratch tool, not a test.

### 7. Scope and staging

Ada: the app page and the settings page assemblies, and the glue for the
generated package.
Generated: `dasyure_page_skeletons.ads/.adb`. Tools: the generator. Static:
`ui.css` (default placement, the measure, `.xeno-block`) and `themes/pika.css`
(layout block rewritten). Tests: the three checks above. Docs: `docs/themes.md`
gains the block table and one example; this document.

**This round is stage 1**, agreed with the operator: blocks for the app pages and
the settings family, the two skeletons, the generator, the three checks, and Pika
rewritten on top. That is what the skins need and the delicate half of the work.

Recorded for later, not built now, and needing no rework when they come:

2. The public pages (`public-profile`, `public-status`) and the login.
3. The built-in landing and the three visitor pages.

Until then those pages keep the concatenation they have today, which is what
they are today: no behaviour changes, nothing half-migrated in the tree.

## What is left to the builder

- The exact Ada shape of the generated generic (`Fill` taking the page, or a
  small open array of fragments) — as long as emitting a page stays one loop over
  a constant table with no allocation of its own.
- How each assembly is split so the diff stays readable; `app-settings` is the
  largest and goes with its stage.
- The wording and placement of the block table in `docs/themes.md`.
- Whether `#xeno-self` keeps `xeno-self-profile` as a second class for a release;
  one line either way, and no plan depends on it.
