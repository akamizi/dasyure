/* A picture in a post opens large when it is clicked, on the public pages and
   in the app, checked in a real browser on the real ui.js and stylesheets.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_viewer.mjs [screenshot directory] */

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

const picture = `<svg xmlns="http://www.w3.org/2000/svg" width="300" height="200">
<rect width="300" height="200" fill="#386"/><circle cx="150" cy="100" r="70" fill="#fc6"/></svg>`;
const account = {
  id: "1", username: "alice", acct: "alice", display_name: "Alice",
  avatar: "/static/dasyure/default-icon.png", emojis: []
};
const image = {
  id: "9", type: "image", url: `${origin}/pic.svg`,
  preview_url: `${origin}/pic.svg`, description: "A yellow disc"
};
const status = {
  id: "5", account, content: "<p>Look</p>", created_at: "2026-12-22T10:00:00Z",
  url: `${origin}/alice/p/5`, uri: `${origin}/alice/p/5`, visibility: "public",
  emojis: [], mentions: [], tags: [], reactions: [], sensitive: false,
  media_attachments: [image, { ...image, id: "10", type: "video" }]
};
const head = skin => `<!DOCTYPE html><html data-skin="${skin}"><head>
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script>
<script defer src="/static/dasyure/viewer.js"></script></head><body>`;
const pages = {
  "/public": `${head("dasyure")}<div class="xeno-public-media-grid">
<a href="/pic.svg" class="xeno-public-media"><img src="/pic.svg" alt="A yellow disc"></a>
</div></body></html>`,
  "/app": `${head("dasyure")}<main id="xeno-app" class="xeno-shell xeno-main"
data-view="home" data-resource="" data-actor="${origin}/alice" data-uid="alice"
data-host="dasyure.test" data-can-limit="false"></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`
};
const types = { ".js": "text/javascript", ".css": "text/css", ".png": "image/png" };

const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);
const context = await browser.newContext({ viewport: { width: 1000, height: 700 } });
await context.route("**/*", route => {
  const path = new URL(route.request().url()).pathname;
  if (pages[path]) {
    return route.fulfill({
      contentType: "text/html", body: pages[path],
      headers: { "content-security-policy":
        "default-src 'none'; script-src 'self'; style-src 'self' 'unsafe-inline'; "
        + "font-src 'self' data:; img-src 'self' https: data:; media-src 'self' https:; connect-src 'self'" }
    });
  }
  if (path === "/pic.svg") {
    return route.fulfill({ contentType: "image/svg+xml", body: picture });
  }
  if (path === "/api/v1/timelines/home") return route.fulfill({ json: [status] });
  if (path.startsWith("/api/")) {
    return route.fulfill({ json: path.endsWith("verify_credentials") ? account : [] });
  }
  const file = join(root, path);
  if (path.startsWith("/static/") && existsSync(file)) {
    return route.fulfill({ contentType: types[extname(file)], body: readFileSync(file) });
  }
  return route.fulfill({ status: 404, body: "" });
});

for (const [path, selector] of [
  ["/public", ".xeno-public-media img"],
  ["/app", ".xeno-media img"]
]) {
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  await page.goto(origin + path);
  const thumb = page.locator(selector);
  await thumb.waitFor();
  const open = page.locator("dialog.xeno-viewer[open]");
  const large = open.locator("img");
  const here = () => page.url() === origin + path;

  if (shots) await page.screenshot({ path: join(shots, `${path.slice(1)}-post.png`) });
  await thumb.click();
  await page.waitForTimeout(200);
  check(`${path}: a click opens the picture on the page`, here() && await open.count() === 1);
  if (!here() || await open.count() !== 1) continue;
  if (shots) await page.screenshot({ path: join(shots, `${path.slice(1)}-open.png`) });

  const box = await large.boundingBox();
  check(`${path}: it fills the window`, box.width >= 950 && box.height >= 650
    && box.x >= 0 && box.y >= 0 && box.x + box.width <= 1000 && box.y + box.height <= 700);
  check(`${path}: it keeps its description`,
    await large.getAttribute("alt") === "A yellow disc");

  await page.keyboard.press("Escape");
  check(`${path}: Escape closes it`, await open.count() === 0 && here());

  await thumb.click();
  await large.click();
  check(`${path}: a click closes it`, await open.count() === 0 && here());

  await thumb.locator("xpath=..").focus();
  await page.keyboard.press("Enter");
  check(`${path}: Enter opens it`, await open.count() === 1 && here());
  await page.locator(".xeno-viewer-close").click();
  check(`${path}: its button closes it`, await open.count() === 0);
  check(`${path}: the focus goes back to the picture`, await thumb.evaluate(
    element => document.activeElement === element.parentElement));

  // Down a long page: the picture is looked at, then reading goes on.
  await page.evaluate(() => {
    for (const side of ["before", "after"]) {
      const space = document.createElement("div");
      space.style.height = "3000px";
      document.body[side === "before" ? "prepend" : "append"](space);
    }
    document.querySelector(".xeno-media img, .xeno-public-media img")
      .scrollIntoView({ block: "center" });
  });
  const place = () => page.evaluate(() => Math.round(window.scrollY));
  const before = await place();
  for (const [way, close] of [
    ["a click", () => large.click()],
    ["Escape", () => page.keyboard.press("Escape")],
    ["its button", () => page.locator(".xeno-viewer-close").click()]
  ]) {
    await thumb.click();
    await page.waitForTimeout(100);
    const during = await place();
    await close();
    await page.waitForTimeout(200);
    const after = await place();
    check(`${path}: closed by ${way}, the page is where it was`
      + ` (${before}, open ${during}, closed ${after})`,
    before > 1000 && during === before && after === before);
  }

  const [tab] = await Promise.all([
    context.waitForEvent("page"), thumb.click({ modifiers: ["Control"] })
  ]);
  check(`${path}: Ctrl+click still opens the file in a tab`, await open.count() === 0);
  await tab.close();

  if (path === "/app") {
    check(`${path}: a video is left alone`,
      await page.locator(".xeno-media a video").count() === 0
      && await page.locator(".xeno-media video").count() === 1);
  }
}

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
