/* Every button under a post shows its sign, on every skin, mode and width,
   checked in a real browser on the real ui.js, theme.js and stylesheets.  A
   phone hides the words: a sign that is text and not an icon goes with them.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_post_actions.mjs [screenshot directory] */

import { existsSync, readFileSync } from "node:fs";
import { createRequire } from "node:module";
import { dirname, extname, join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

const { chromium } = createRequire(import.meta.url)(
  process.env.PLAYWRIGHT || "playwright"
);
const root = resolve(dirname(fileURLToPath(import.meta.url)), "..");
const shots = process.argv[2];
const origin = "https://dasyure.test";

let failures = 0;
function check(name, condition) {
  if (!condition) { console.log("FAIL " + name); failures++; }
}

const account = {
  id: "1", username: "alice", acct: "alice", display_name: "Alice",
  avatar: "/static/dasyure/default-icon.png", emojis: []
};
const status = {
  id: "5", account, content: "<p>Post 5</p>", url: `${origin}/alice/p/5`,
  uri: `${origin}/alice/p/5`, created_at: "2026-12-22T10:00:00Z",
  visibility: "public", emojis: [], mentions: [], tags: [], reactions: [],
  sensitive: false, media_attachments: [], disliked: false, dislikes_count: 0
};
const page = `<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script></head><body>
<main id="xeno-app" class="xeno-shell xeno-main"
data-view="home" data-resource="" data-actor="${origin}/alice" data-uid="alice"
data-host="dasyure.test" data-can-limit="false"></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;
const types = {
  ".js": "text/javascript", ".css": "text/css", ".png": "image/png",
  ".woff": "font/woff", ".woff2": "font/woff2"
};

/* The sign of a button is its first child: an icon, or a character.  Seen
   when it has a size and lies inside the button, which clips the rest. */
const unseen = () => [...document.querySelectorAll(
  ".xeno-actions > .button, .xeno-actions summary"
)].filter(button => {
  const range = document.createRange();
  range.selectNode(button.firstChild);
  const sign = range.getBoundingClientRect();
  const box = button.getBoundingClientRect();
  const style = getComputedStyle(
    button.firstChild.nodeType === 1 ? button.firstChild : button);
  return sign.width < 8 || sign.height < 8
    || sign.left < box.left - 1 || sign.right > box.right + 1
    || style.visibility !== "visible" || Number(style.opacity) === 0;
}).map(button => button.title);

const skins = [...readFileSync(join(root, "static/dasyure/theme.js"), "utf8")
  .matchAll(/\{ id: "(\w+)", label: "\w+", modes: \[([^\]]+)\]/g)]
  .flatMap(([, id, modes]) =>
    [...modes.matchAll(/\w+/g)].map(([mode]) => [id, mode]));
check("theme.js lists its skins", skins.length > 5);

const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);

async function look([skin, mode]) {
  const context = await browser.newContext({ viewport: { width: 1200, height: 700 } });
  await context.addInitScript(([s, m]) => {
    localStorage.setItem("dasyure-skin", s);
    localStorage.setItem("dasyure-theme", m);
  }, [skin, mode]);
  let hated = false;
  await context.route("**/*", route => {
    const path = new URL(route.request().url()).pathname;
    if (path === "/app") return route.fulfill({ contentType: "text/html", body: page });
    if (path === "/api/v1/timelines/home") return route.fulfill({ json: [status] });
    if (/\/(un)?dislike$/.test(path)) {
      hated = !path.endsWith("/undislike");
      return route.fulfill({
        json: { ...status, disliked: hated, dislikes_count: hated ? 1 : 0 } });
    }
    if (path.startsWith("/api/")) {
      return route.fulfill({ json: path.endsWith("verify_credentials") ? account : [] });
    }
    const file = join(root, path);
    if (path.startsWith("/static/") && existsSync(file)) {
      return route.fulfill({
        contentType: types[extname(file)] || "application/octet-stream",
        body: readFileSync(file) });
    }
    return route.fulfill({ status: 404, body: "" });
  });
  const tab = await context.newPage();
  tab.setDefaultTimeout(10000);
  await tab.goto(`${origin}/app`);
  await tab.locator(".xeno-actions").waitFor();
  await tab.evaluate(() => document.fonts.ready);
  const hate = tab.locator(".xeno-actions > .button").nth(3);
  for (const width of [320, 390, 480, 481, 600, 768, 1200]) {
    await tab.setViewportSize({ width, height: 700 });
    const where = `${skin} ${mode} at ${width}px`;
    check(`${where}: the skin is on`, await tab.evaluate(() =>
      document.documentElement.dataset.skin + " " + document.documentElement.dataset.theme)
        === `${skin} ${mode}`);
    const before = await tab.evaluate(unseen);
    check(`${where}: no sign on ${before.join(", ")}`, !before.length);
    // The click redraws the button.
    await hate.click();
    await tab.locator('.xeno-actions > .button.active[title="Undo hate"]:not(.loading)').waitFor();
    const after = await tab.evaluate(unseen);
    check(`${where}, hated: no sign on ${after.join(", ")}`, !after.length);
    if (shots) await tab.locator("article").first().screenshot({
      path: join(shots, `actions-${skin}-${mode}-${width}.png`) });
    await hate.click();
    await tab.locator('.xeno-actions > .button[title="Hate"]:not(.loading)').waitFor();
  }
  await context.close();
}

await Promise.all(skins.map(look));
await browser.close();
console.log(`${skins.length} skins and modes, ${failures} failed`);
process.exit(failures ? 1 : 0);
