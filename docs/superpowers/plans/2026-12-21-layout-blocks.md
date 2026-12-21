# Layout Blocks Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Give the app pages named blocks that sit directly in `<body>` so a skin can place them with CSS alone, and take the two app page skeletons out of the Ada into files compiled in as static slot sequences.

**Architecture:** The server emits the app page as a flat sequence of blocks (`#xeno-nav`, `#xeno-composer`, `#xeno-app`, `#xeno-self`) with the reading measure moved onto an inner wrapper; `ui.js` fills the block that exists instead of appending to one container. The page skeletons live in `src/ui/pages/*.html` with `{% slot %}` markers and are turned by `tools/page_skeletons.pl` into Ada that appends static literals and calls a `Fill` procedure per slot: no parser, no template language, no per-request work.

**Tech Stack:** Ada 2022 on GNAT FSF via Alire, `Dasyure_Page` (append-only page builder), vanilla JS (`static/dasyure/ui.js`), CSS custom properties, Perl for the generator (as `tools/shared_objects.pl` already uses), POSIX sh for the checks, Docker for the test and image builds.

**Spec:** `docs/superpowers/specs/2026-12-21-layout-blocks-design.md`

## Global Constraints

- Ada 2022, GNAT FSF through Alire, statically linked. No new runtime dependency, no new library in the image.
- No filesystem read and no parse per request. Skeletons are compiled in.
- Generated Ada is committed, and `tests/run_all.sh` regenerates it and fails if the committed copy has drifted.
- The default look is unchanged, widths included: `.xeno-shell` 760px in the app, 980px on landing and public pages, admin layout 62rem, settings form 52rem.
- Existing classes stay first in the attribute: `class="xeno-top"` must remain a literal substring of the app page, because `smoketest/http_cases.json` looks for it.
- Block ids are a contract: a skin may name only blocks that exist, enforced by `scripts/check_skins.sh`.
- Pika loses `!important` on placement only; its colour overrides keep theirs.
- Nothing in this round touches the public pages, the landing, the login or the visitor pages; they keep today's concatenation.

## Review Focus

- **The account view (`data-view="account"`).** A reader opening their own profile must not get an `#xeno-self` block; a skin keys its right-hand column on that block's presence, so emitting it there gives an empty sticky column. Pinned by the smoke case in Task 4.
- **A page with no JavaScript.** The composer and the card block arrive empty; a block that paints a border or a shadow when empty is a visible defect on a no-JS read. Pinned by the bench check and the CSS rule in Task 4.
- **The nine settings-family callers.** They differ in `<meta http-equiv="refresh">`, inline styles and extra head bits; one shape must carry all of them or a page loses its refresh and stops working. Pinned by the smoke case in Task 6.
- **Escaping of a value moved into a filler.** Values that today pass through `HTML_String` or `Bio_HTML` must keep doing so once they travel through a slot; a display name containing `<` must still arrive escaped. Pinned by the before/after page comparison in Task 3, which would show a value arriving raw.
- **A mistyped slot marker.** `{% navv %}` must fail the generator, not reach a page as literal text. Pinned by the generator test in Task 1.

## File Structure

| Path | Responsibility |
| --- | --- |
| `tools/page_skeletons.pl` | Reads `src/ui/pages/*.html`, writes `src/ui/dasyure_page_skeletons.ads` and `.adb`. Fixed slot list; unknown marker is a hard error. |
| `src/ui/pages/app-shell.html` | Skeleton of the app page (the eight app views). |
| `src/ui/pages/app-settings.html` | Skeleton of the settings family (nine pages). |
| `src/ui/dasyure_page_skeletons.ads/.adb` | Generated, committed. Slot enumeration and one `Emit` procedure per skeleton. |
| `src/ui/dasyure_ui.adb` | `Admin_Page` emits through the skeleton and fills the slots; blocks and measure change here. |
| `static/dasyure/ui.js` | Fills `#xeno-composer` and `#xeno-self`; the view still renders into `#xeno-app`. |
| `static/dasyure/ui.css` | `.xeno-block`, the measure moved inward, default single-column placement. |
| `static/dasyure/themes/pika.css` | Layout block rewritten on the block ids. |
| `scripts/check_skins.sh` | Block vocabulary check. |
| `tests/run_all.sh` | Generator drift check. |
| `smoketest/http_cases.json` | Block cases per page, account view, settings family. |
| `docs/themes.md` | Block table and one example. |

The gpr already lists `src/ui` in `Source_Dirs` (`dasyure.gpr:7-18`), so new Ada files there are compiled without touching the project file.

---

### Task 1: The skeleton generator

**Files:**
- Create: `tools/page_skeletons.pl`
- Create: `tests/page_skeletons/probe/one.html`, `tests/page_skeletons/probe/two.html`
- Create: `tests/page_skeletons/expected/dasyure_page_skeletons.ads`, `.adb`
- Create: `tests/page_skeletons_check.sh`

**Interfaces:**
- Produces: `tools/page_skeletons.pl <pages-dir> <out-dir>`, exit 0 on success, exit 1 with `unknown slot '%…%' in <file>` on stderr for a marker outside the fixed list.
- Produces: the Ada package the rest of the plan uses:

```ada
package Dasyure_Page_Skeletons is
   type Slot is (Head, Title, Uid, Host, Ui_Css, Emoji_Js, Ui_Js, Pwa_Head,
                 Style, Nav, Composer, Body, Self, Sidebar);

   generic
      with procedure Fill (Which : Slot; Page : in out Dasyure_Page.Page) is <>;
   package Emit is
      procedure App_Shell (Page : in out Dasyure_Page.Page);
      procedure App_Settings (Page : in out Dasyure_Page.Page);
   end Emit;
end Dasyure_Page_Skeletons;
```

- Rules the generator must follow, which the expected fixtures pin:
  - File name to procedure name: `app-shell.html` → `App_Shell`; hyphens become underscores, each word capitalised.
  - Files are processed in byte order of their names, so the output is deterministic.
  - Literal text becomes `Dasyure_Page.Add (Page, "…");` with `"` doubled; a line break in the skeleton is emitted as `ASCII.LF`.
  - `{% name %}` becomes `Fill (Name, Page);` with `Name` the enumeration literal of that spelling.
  - The `Slot` enumeration and the `Emit` procedure list come from the fixed lists above, not from the directory contents.

- [ ] **Step 1: Write the fixture skeletons**

`tests/page_skeletons/probe/one.html`:

```html
<!doctype html>
<title>{% title %}</title>
{% nav %}
```

`tests/page_skeletons/probe/two.html`:

```html
<body>{% body %}{% self %}</body>
```

- [ ] **Step 2: Write the expected output by hand**

`tests/page_skeletons/expected/dasyure_page_skeletons.ads` — the package above, verbatim.

`tests/page_skeletons/expected/dasyure_page_skeletons.adb` — `with Dasyure_Page;`, then for `One` and `Two` (from the two fixture names) bodies whose lines are, in order, one `Dasyure_Page.Add` per skeleton line followed by `& ASCII.LF`, and one `Fill` per marker. `two.html`'s single line has no trailing newline in the file, so its last `Add` carries none.

- [ ] **Step 3: Write the check that compares them**

`tests/page_skeletons_check.sh`: `set -eu`; copy `tests/page_skeletons/probe` to a temporary directory, run `perl tools/page_skeletons.pl <tmp>/probe <tmp>/out`, `diff` both generated files against `tests/page_skeletons/expected/`, then run the generator against a temporary third file containing `{% navv %}` and require exit 1 and the word `unknown slot` on stderr.

- [ ] **Step 4: Run it to verify it fails**

Run: `sh tests/page_skeletons_check.sh`
Expected: FAIL — `tools/page_skeletons.pl` does not exist.

- [ ] **Step 5: Write `tools/page_skeletons.pl`**

Perl, no modules beyond core, same style as `tools/shared_objects.pl` (read it first for the logging and exit conventions). Argument count checked; missing directory is an error; the fixed slot list and procedure list are `our @SLOTS` and `our @PAGES` at the top.

- [ ] **Step 6: Run it to verify it passes**

Run: `sh tests/page_skeletons_check.sh`
Expected: `ok   page_skeletons` and exit 0.

- [ ] **Step 7: Commit**

```bash
git add tools/page_skeletons.pl tests/page_skeletons tests/page_skeletons_check.sh
git commit -m "Generate Ada page skeletons from files"
```

---

### Task 2: The two real skeletons and the drift check

**Files:**
- Create: `src/ui/pages/app-shell.html`, `src/ui/pages/app-settings.html`
- Create (generated, committed): `src/ui/dasyure_page_skeletons.ads`, `.adb`
- Modify: `tests/run_all.sh` (add the drift check before the Ada tests)

**Interfaces:**
- Consumes: the generator from Task 1.
- Produces: `Dasyure_Page_Skeletons.Emit.App_Shell` and `.App_Settings`, ready for Task 3 and Task 6. Nothing calls them yet.

- [ ] **Step 1: Write `src/ui/pages/app-shell.html`**

Transcribe the bytes `Admin_Page` emits today for the non-settings branch, from `Dasyure_Page.Add (Page, "<!doctype html><html lang=""en""><head>");` through `</main>` (in `src/ui/dasyure_ui.adb`, the `declare` block that starts with that `Add`, around line 1509), replacing each dynamic value with its slot:

| Today | Slot |
| --- | --- |
| `Title` in `<title>` | `{% title %}` |
| `UID` in `<title>` | `{% uid %}` |
| `Host` in `<title>` | `{% host %}` |
| `Dasyure_UI_CSS` in the second stylesheet link | `{% ui_css %}` |
| `Dasyure_Emoji_JS` | `{% emoji_js %}` |
| `Asset ("ui.js")` | `{% ui_js %}` |
| `PWA_Head` | `{% pwa_head %}` |
| `Top_Nav (…)` | `{% nav %}` |
| the whole `#xeno-app` element: `id`, classes, `data-*` attributes and the loader | `{% body %}` |
| the composer block, on the views that compose | `{% composer %}` |
| the reader's card block, where the page has one | `{% self %}` |

`{% body %}` carries the element and everything the Ada builds into it, because
its `data-*` attributes are values (`Page_View`, `Page_Resource`, `Actor`, `UID`,
`Host`, `Can_Limit`): keeping them in the filler keeps them where they are read
from (`ui.js` reads `dataset` off that element). The two block slots are slots
rather than literal markup because the server decides page by page whether they
are there at all (Task 4).

Put one element per line: the generator preserves line breaks, and the page gains
readable markup.

- [ ] **Step 2: Write `src/ui/pages/app-settings.html`**

Same head, and the body of the `In_Settings` branch: `<div class="xeno-admin-layout">`, `Settings_Sidebar` as `{% sidebar %}`, the `#xeno-app` element as `{% body %}`, and the closing `</div>`. `Admin_Styles` becomes `{% style %}` and sits where it sits today, after `{% pwa_head %}`.

- [ ] **Step 3: Generate and commit the Ada**

Run: `perl tools/page_skeletons.pl src/ui/pages src/ui`
Expected: the two generated files appear; committing both is required.

- [ ] **Step 4: Add the drift check to `tests/run_all.sh`**

After the line that runs `perl tools/shared_objects.pl` and before the Ada test loop: generate into `$(mktemp -d)`, `diff` against `src/ui/dasyure_page_skeletons.ads` and `.adb`, and fail with `FAIL page_skeletons drift` naming the file when they differ. Read the surrounding lines first and follow the file's existing `fail`/`ok` conventions.

- [ ] **Step 5: Run it to verify it catches drift**

Run: `sh tests/run_all.sh 2>&1 | head -3` (expect the Ada tests to still run; the new check prints `ok`)
Then edit one byte of `src/ui/pages/app-shell.html`, run again, and confirm `FAIL page_skeletons drift`. Revert the edit.

- [ ] **Step 6: Build to be sure the generated package compiles**

Run: `docker build --target unittests -f Dockerfile.amd64 -t dasyure:blocks-t1 .`
Expected: exit 0 and the suite's lines include `ok   page_skeletons`.

- [ ] **Step 7: Commit**

```bash
git add src/ui/pages src/ui/dasyure_page_skeletons.ads src/ui/dasyure_page_skeletons.adb tests/run_all.sh
git commit -m "Add the app skeletons and keep the generated Ada honest"
```

---

### Task 3: The app page emitted through its skeleton

**Files:**
- Modify: `src/ui/dasyure_ui.adb` (`Admin_Page`, the `declare` block around lines 1509-1570)

**Interfaces:**
- Consumes: `Dasyure_Page_Skeletons.Emit.App_Shell`, `.App_Settings`.
- Produces: nothing new; the page bytes are unchanged except for line breaks.

- [ ] **Step 1: Capture the page as it is today**

Run the built image on a port, log in as a user, and save the page for the comparison that follows:

```bash
docker run -d --name blocks-before -p 127.0.0.1:18081:8001 dasyure:skins
curl -s -c /tmp/jar3.txt http://127.0.0.1:18081/oauth/dasyure-ui-login -o /dev/null
curl -s -b /tmp/jar3.txt -X POST --data 'login=demo&passwd=…' http://127.0.0.1:18081/oauth/dasyure-ui-login -o /dev/null
curl -s -b /tmp/jar3.txt http://127.0.0.1:18081/demo/admin > /tmp/before.html
```

Expected: `/tmp/before.html` is about 3.7 KB.

- [ ] **Step 2: Instantiate the generic and fill the slots**

In `Admin_Page`, replace the `Add` calls that write the head, the nav, the layout and the main element with one `Emit.App_Shell (Page)` or `Emit.App_Settings (Page)` call, inside a `declare` block that declares the `Fill` procedure. `Fill` keeps every expression that is there today, unchanged and in the same order: `Title`, `UID`, `Host`, `Dasyure_UI_CSS`, `Dasyure_Emoji_JS`, `Asset ("ui.js")`, `PWA_Head`, `Top_Nav (User, Config, …)`, `Admin_Styles`, `Settings_Sidebar (…)` and the `#xeno-app` element with its loader and `data-*` attributes. Values that pass through `HTML_String` today keep passing through it.

- [ ] **Step 3: Compare against the capture**

Build, run the same three requests against the new image, and compare with whitespace between tags ignored:

```bash
perl -0777 -pe 's/>\s+</></g; s/\s+\n/\n/g' /tmp/before.html > /tmp/before.min
perl -0777 -pe 's/>\s+</></g; s/\s+\n/\n/g' /tmp/after.html  > /tmp/after.min
diff /tmp/before.min /tmp/after.min && echo same
```

Expected: `same`.

- [ ] **Step 4: Run the suite**

Run: `docker build --target unittests -f Dockerfile.amd64 -t dasyure:blocks-t3 .`
Expected: exit 0, `ok   page_skeletons` among the lines.

- [ ] **Step 5: Commit**

```bash
git add src/ui/dasyure_ui.adb
git commit -m "Emit the app page from its skeleton"
```

---

### Task 4: Blocks in the app page, and the measure moved inward

**Files:**
- Modify: `src/ui/pages/app-shell.html` (block attributes and ids), then regenerate
- Modify: `src/ui/dasyure_ui.adb` (which blocks are emitted, per view)
- Modify: `static/dasyure/ui.css` (`.xeno-block`, `.xeno-shell` without `!important`, empty blocks)
- Modify: `smoketest/http_cases.json` (block cases)

**Interfaces:**
- Consumes: `Spec §1` for the block table.
- Produces: the ids `#xeno-nav`, `#xeno-composer`, `#xeno-app`, `#xeno-self`, `#xeno-people-blocklists`; Task 5 and Task 8 rely on them.

- [ ] **Step 1: Write the smoke case first**

Add to `smoketest/http_cases.json`, in the shape of two existing cases (`login`, `path`, `status`, `body_contains`, `body_excludes`):

- `test_app_page_blocks`: authenticated `/‹uid›/admin` is 200 and `body_contains` `id="xeno-nav"`, `id="xeno-app"`, `id="xeno-self"`, `id="xeno-composer"`, and `class="xeno-top"` — the home view is the only one that composes, so it has all five.
- `test_app_page_no_composer`: `/‹uid›/admin/notifications` is 200, `body_excludes` `id="xeno-composer"`.
- `test_account_view_has_no_card`: the account view's URL, found by grepping `src/http/` for the route that sets `Page_View` to `account`, is 200 and `body_excludes` `id="xeno-self"`. This is the one that keeps a skin's right-hand column from appearing empty on a reader's own profile.

- [ ] **Step 2: Run it to verify it fails**

Run: `docker build --target unittests -f Dockerfile.amd64 -t dasyure:blocks-t4 .` and look for the new case in the output.
Expected: FAIL — the ids are not in the page yet.

- [ ] **Step 3: Put the blocks in the skeleton and regenerate**

In the skeleton: `{% nav %}` becomes `<header id="xeno-nav" class="xeno-top xeno-block">` with the nav inside it (old class first), `{% composer %}` sits before `{% body %}`, `{% self %}` after it. In the filler, the `Body` slot emits the main element as it does today plus `xeno-block` in its class, and the `Composer` and `Self` slots emit `<section id="xeno-composer" class="xeno-block"></section>` and `<aside id="xeno-self" class="xeno-block" aria-live="polite"></aside>` — or nothing at all (next step). Run `perl tools/page_skeletons.pl src/ui/pages src/ui`.

- [ ] **Step 4: Emit each block only where it belongs**

In `Admin_Page`: `#xeno-composer` only when `View = "home"` (it is the only view that composes — `ui.js:2691` passes `true`), and `#xeno-self` only when `not In_Settings and then View /= "account"`. The people section keeps `id="xeno-people-blocklists"` and gains `xeno-block` in the Ada where it is emitted today.

- [ ] **Step 5: Move the measure inward in `ui.css`**

`.xeno-shell` drops `!important` from `margin` and keeps `width: min(100%, 760px)`. Add `.xeno-block` carrying no width, no margin, no border, no padding and no background, so a block is a placement unit only and an empty one (the composer and the card before `ui.js` fills them) paints nothing — no `:empty` rule, because the spec keeps the page free of a rule a skin would then have to fight. The per-page widths (980px on public pages, 62rem admin, 52rem settings form) stay exactly as they are, in their own rules.

- [ ] **Step 6: Run the cases and the bench**

Run the suite; then render the app bench (`/tmp/pika-view/app.html`, adjust it to the new ids) at 1440 and 390 and confirm one column, no empty box, and that `class="xeno-top"` is still in the markup.
Expected: `ok` for every case, and a one-column page identical in layout to before.

- [ ] **Step 7: Commit**

```bash
git add src/ui/pages src/ui/dasyure_page_skeletons.ads src/ui/dasyure_page_skeletons.adb src/ui/dasyure_ui.adb static/dasyure/ui.css smoketest/http_cases.json
git commit -m "Put the app page in blocks a skin can place"
```

---

### Task 5: `ui.js` fills the blocks

**Files:**
- Modify: `static/dasyure/ui.js` (the `app` const at the top, `timelinePage` around line 1626, the self-profile block around line 2616)

**Interfaces:**
- Consumes: `#xeno-composer`, `#xeno-self`, `#xeno-app`.
- Produces: no new exported names; two small local helpers, `blockSlot(id)` and `measured(node)`, used in both places.

- [ ] **Step 1: Add the helpers**

At the top of the IIFE, next to `const app = …`: `blockSlot(id)` returns `document.getElementById(id)` or `null`; `measured(child)` returns a `div.xeno-shell` holding `child`. `app` must keep coming from `getElementById("xeno-app")`, and its `dataset` reads stay where they are: the data attributes live on that element.

- [ ] **Step 2: Fill the composer block instead of the view**

In `timelinePage`, when `withComposer`, append the announcements box and `composeBox()` to `measured(...)` inside `blockSlot("xeno-composer")` when that block exists, and fall back to appending to `app` when it does not (an operator's page, or a view served by an older shell). `app.append(feed)` stays.

- [ ] **Step 3: Fill the card block instead of the div**

Where the self profile is filled (around line 2616), use `blockSlot("xeno-self")`; on the account view, empty it as today instead of filling it. Keep the `.catch(() => …)` that empties on failure.

- [ ] **Step 4: Verify in a browser**

Rebuild the image, run it, log in, and check: the composer sits inside `#xeno-composer` (Elements panel), the card inside `#xeno-self`, the feed inside `#xeno-app`; posting still prepends to `.xeno-feed`; switching to `notifications` leaves no composer box; the account view has no card block. Screenshot at 1440 and 390.

There is no automated test for `ui.js` in this repository; this step is the verification, and the smoke cases cover the server side of the same blocks.

- [ ] **Step 5: Commit**

```bash
git add static/dasyure/ui.js
git commit -m "Fill the composer and the card where the page puts them"
```

---

### Task 6: The settings family through its skeleton

**Files:**
- Modify: `src/ui/dasyure_ui.adb` (the `In_Settings` branch and the nine callers)
- Modify: `smoketest/http_cases.json`

**Interfaces:**
- Consumes: `Emit.App_Settings` and the `Style`, `Sidebar`, `Body` slots.

- [ ] **Step 1: Write the smoke case first**

Add `test_settings_page_blocks`: authenticated `/‹uid›/admin/settings` returns 200, `body_contains` `id="xeno-nav"`, `id="xeno-app"`, `class="xeno-admin-layout"`; `body_excludes` `id="xeno-self"`. Add a second case for a family member that carries `<meta http-equiv="refresh">` (find one in `src/ui/dasyure_ui.adb`, e.g. the queue or policy pages) asserting that meta is still present.

- [ ] **Step 2: Run it to verify it fails**

Run the suite in the unittests image.
Expected: FAIL on the first assertion that is not true yet.

- [ ] **Step 3: Switch the branch to the skeleton**

Replace the head/`xeno-admin-layout` emission of the `In_Settings` branch with `Emit.App_Settings (Page)`, filling `Head`, `Title`, `Uid`, `Host`, `Ui_Css`, `Emoji_Js`, `Ui_Js`, `Pwa_Head`, `Style`, `Nav`, `Sidebar` and `Body` with the same expressions as today. The nine callers keep passing their own `Sidebar_Panel` and body; only the assembly changes.

- [ ] **Step 4: Run the suite**

Run: `docker build --target unittests -f Dockerfile.amd64 -t dasyure:blocks-t6 .`
Expected: exit 0, with both new cases `ok`.

- [ ] **Step 5: Commit**

```bash
git add src/ui/dasyure_ui.adb smoketest/http_cases.json
git commit -m "Emit the settings pages from their skeleton"
```

---

### Task 7: The block vocabulary is checked, and written down

**Files:**
- Modify: `scripts/check_skins.sh`
- Modify: `docs/themes.md`

**Interfaces:**
- Consumes: the block ids from Task 4; the generated Ada as the source of the list.
- Produces: a lint that fails a skin naming a block that does not exist.

- [ ] **Step 1: Write the failing probe**

Create `static/dasyure/themes/zzprobe.css` naming a block that does not exist (`#xeno-nope { color: red; }`), scoped as the lint requires, and run `sh scripts/check_skins.sh`.
Expected: no failure about the block — the check does not exist yet.

- [ ] **Step 2: Add the check**

In `scripts/check_skins.sh`, after the class check: collect the block ids from the `id="…"` strings that carry `xeno-block` in `src/ui/pages/*.html`, then fail when a skin's file contains `#xeno-<name>` that is not in that list. Message: `FAIL themes/<id>.css names block '#xeno-nope', which no page emits`.

- [ ] **Step 3: Run it to verify it catches the probe, then remove the probe**

Run: `sh scripts/check_skins.sh` → the probe fails; delete `static/dasyure/themes/zzprobe.css`; run again → `ok   check_skins`.

- [ ] **Step 4: Document the vocabulary in `docs/themes.md`**

A section "Blocks" with the five-row table from the spec §1, plus the Pika example from spec §5 as the worked case, and one sentence saying that a block exists only on the pages that emit it, which is why a skin keys on presence rather than on emptiness.

- [ ] **Step 5: Commit**

```bash
git add scripts/check_skins.sh docs/themes.md
git commit -m "Check the block vocabulary and write it down"
```

---

### Task 8: Pika on the blocks, and the whole thing proved

**Files:**
- Modify: `static/dasyure/themes/pika.css` (the `@media (min-width: 1200px)` block)
- Modify: `README.md` only if the block section in `docs/themes.md` needs a pointer (one line)

**Interfaces:**
- Consumes: the block ids and the measure rules from Task 4.

- [ ] **Step 1: Rewrite Pika's layout block**

Delete the whole `@media (min-width: 1200px)` block added on 2026-12-20 and write the grid from spec §5 on `body.xeno-app-page`, `#xeno-nav`, `#xeno-composer`, `#xeno-app`, `#xeno-self`. No `!important` on placement. Its colour overrides in the same media query, if any, keep theirs.

- [ ] **Step 2: Look at it at three widths**

Bench and live instance, at 1440 (three columns, composer in the left column, card sticky), 1150 (one column, no empty box) and 390 (one column, block order unchanged). Confirm the composer is where the preview has it, which it could not be before.

- [ ] **Step 3: Run the whole proof**

```bash
docker build --target unittests -f Dockerfile.amd64 -t dasyure:blocks-final .
docker build -f Dockerfile.amd64 -t dasyure:blocks .
./scripts/image-smoke.sh dasyure:blocks
```

Expected: the suite exits 0 with `ok   page_skeletons` and `ok   check_skins`; the smoke prints `smoke: dasyure:blocks passed`.

- [ ] **Step 4: Commit**

```bash
git add static/dasyure/themes/pika.css
git commit -m "Place Pika's columns on the blocks"
```

---

## Deviations from the spec, and why

- **Straight-line generated code instead of a table walk.** The spec leaves the generated Ada shape to the builder and asks for "one loop over a constant table with no allocation of its own". A table of pieces would need `Unbounded_String` constants (an allocation at elaboration) or an index and chunk arrays (unreadable). The generator emits one `Dasyure_Page.Add` per literal — the literal is a static constant, so there is no secondary-stack copy — and one `Fill` call per slot. That meets the goal more strictly than the table and reads like the page it describes.
- **Line breaks in the page.** The spec says "the same characters in the same order"; the skeletons are written one element per line for legibility, and the generator preserves those breaks, so a page gains a few hundred bytes of whitespace between tags. `smoketest/http_cases.json` compares no exact bytes, and the comparison in Task 3 ignores whitespace between tags.
