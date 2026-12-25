/* The menu of a post copies the link of the original post, checked in a real
   browser on the real ui.js and stylesheets.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_copy_link.mjs [screenshot directory] */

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
  console.log((condition ? "ok   " : "FAIL ") + name);
  if (!condition) failures++;
}

const account = {
  id: "1", username: "alice", acct: "alice", display_name: "Alice",
  avatar: "/static/dasyure/default-icon.png", emojis: []
};
const far = {
  ...account, id: "2", username: "bob", acct: "bob@far.test",
  display_name: "Bob", url: "https://far.test/@bob", uri: "https://far.test/users/bob"
};
const post = (id, author, link, more = {}) => ({
  id, account: author, content: `<p>Post ${id}</p>`, url: link, uri: link,
  created_at: "2026-12-22T10:00:00Z", visibility: "public", emojis: [],
  mentions: [], tags: [], reactions: [], sensitive: false,
  media_attachments: [], ...more
});
const boosted = post("6", far, "https://far.test/users/bob/statuses/6");
const home = [
  post("5", account, `${origin}/alice/p/5`),
  post("16", account, `${origin}/alice/p/16`, { reblog: boosted }),
  post("7", far, "https://far.test/users/bob/statuses/7", { visibility: "private" }),
  post("8", far, "javascript:alert(1)")
];
const page = `<!DOCTYPE html><html data-skin="dasyure"><head>
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css"></head><body>
<main id="xeno-app" class="xeno-shell xeno-main"
data-view="home" data-resource="" data-actor="${origin}/alice" data-uid="alice"
data-host="dasyure.test" data-can-limit="false"></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;
const types = { ".js": "text/javascript", ".css": "text/css", ".png": "image/png" };

const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);
const context = await browser.newContext({ viewport: { width: 1000, height: 1100 } });
await context.grantPermissions(["clipboard-read", "clipboard-write"], { origin });
await context.route("**/*", route => {
  const path = new URL(route.request().url()).pathname;
  if (path === "/app") return route.fulfill({ contentType: "text/html", body: page });
  if (path === "/api/v1/timelines/home") return route.fulfill({ json: home });
  if (path.startsWith("/api/")) {
    return route.fulfill({ json: path.endsWith("verify_credentials") ? account : [] });
  }
  const file = join(root, path);
  if (path.startsWith("/static/") && existsSync(file)) {
    return route.fulfill({ contentType: types[extname(file)], body: readFileSync(file) });
  }
  return route.fulfill({ status: 404, body: "" });
});

const tab = await context.newPage();
tab.setDefaultTimeout(5000);
await tab.goto(`${origin}/app`);
const article = id => tab.locator("article", { hasText: `Post ${id}` });
const entry = id => article(id).locator(".xeno-status-menu button", { hasText: "Copy link" });
const open = id => article(id).locator(".xeno-status-more summary").click();
await article("5").waitFor();

for (const [name, id, link] of [
  ["a post of one's own", "5", `${origin}/alice/p/5`],
  ["a boost gives the boosted post", "6", "https://far.test/users/bob/statuses/6"]
]) {
  await open(id);
  check(`${name}: the menu has the entry`, await entry(id).count() === 1);
  if (await entry(id).count() !== 1) { await open(id); continue; }
  if (shots) await tab.screenshot({ path: join(shots, `copy-link-${id}.png`) });
  await entry(id).click();
  await tab.locator(".xeno-toast", { hasText: "Link copied" }).waitFor();
  check(`${name}: its link is copied`,
    await tab.evaluate(() => navigator.clipboard.readText()) === link);
  check(`${name}: the menu closes`,
    !await article(id).locator(".xeno-status-more").evaluate(menu => menu.open));
}
check("a post for followers only has no entry", await entry("7").count() === 0);
check("a link that is not of the web is not offered", await entry("8").count() === 0);

// A page without the clipboard (plain http, or a browser that refuses).
await tab.evaluate(() => Object.defineProperty(navigator, "clipboard", { value: undefined }));
if (await entry("5").count() === 1) {
  await open("5");
  await entry("5").click();
  const said = tab.locator(".xeno-toast.negative");
  await said.waitFor();
  check("without a clipboard the link is shown",
    (await said.textContent()).includes(`${origin}/alice/p/5`));
} else check("without a clipboard the link is shown", false);

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
