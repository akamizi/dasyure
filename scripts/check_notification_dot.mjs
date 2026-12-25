/* The mark on "Notifications" in the bar: on when there is one the reader has
   not seen, off once the page of notifications has been opened, checked in a
   real browser on the real ui.js.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_notification_dot.mjs [screenshot directory] */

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
const actor = `${origin}/alice`;

let failures = 0;
function check(name, condition, detail = "") {
  console.log((condition ? "ok   " : "FAIL ") + name + (condition ? "" : ` ${detail}`));
  if (!condition) failures++;
}

const source = readFileSync(join(root, "src/ui/dasyure_ui.adb"), "utf8");
const bar = (/return ("<header id=""xeno-nav""[\s\S]*?);\s*end Top_Nav;/.exec(source)?.[1] || "")
  .replace(/\(if [\s\S]*?else ""\)/g, '""')
  .replace(/Navigation_Avatar \(User\)/g, '"/static/dasyure/default-icon.png"')
  .replace(/\bActor\b/g, `"${actor}"`)
  .match(/"(?:[^"]|"")*"/g)?.map(text => text.slice(1, -1).replace(/""/g, '"')).join("") || "";
check("the bar is read from the source", bar.endsWith("</header>"), bar.slice(-80));

const account = {
  id: "1", username: "alice", acct: "alice", display_name: "Alice", url: actor,
  avatar: "/static/dasyure/default-icon.png", emojis: []
};
const notice = id => ({
  id, type: "follow", account, created_at: "2026-12-22T10:00:00Z"
});
const page_ = view => `<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script></head><body class="xeno-app-page">
${bar}<main id="xeno-app" class="xeno-main xeno-block" data-view="${view}" data-resource=""
data-actor="${actor}" data-uid="alice" data-host="dasyure.test" data-can-limit="false">
<div id="xeno-view" class="xeno-shell"></div></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;
const pages = {
  "/alice/admin/federated": page_("federated"),
  "/alice/admin/notifications": page_("notifications")
};
const types = {
  ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".woff2": "font/woff2"
};
const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);

// server: the notifications, newest first, and the last one seen.
async function open(path, server, { width = 1200, mode = "light" } = {}) {
  const context = await browser.newContext({ viewport: { width, height: 700 } });
  await context.addInitScript(light => localStorage.setItem("dasyure-theme", light), mode);
  await context.route("**/*", route => {
    const request = route.request();
    const { pathname, searchParams } = new URL(request.url());
    if (pages[pathname]) {
      return route.fulfill({ contentType: "text/html", body: pages[pathname] });
    }
    if (pathname === "/api/v1/markers") {
      if (server.broken) return route.fulfill({ status: 500, json: {} });
      if (request.method() === "POST") {
        server.seen = request.postDataJSON().notifications.last_read_id;
      }
      return route.fulfill({
        json: server.seen ? { notifications: { last_read_id: server.seen } } : {}
      });
    }
    const gone = /^\/api\/v1\/notifications\/(\w+)\/dismiss$/.exec(pathname);
    if (gone) {
      server.list = server.list.filter(id => id !== gone[1]);
      return route.fulfill({ json: {} });
    }
    if (pathname === "/api/v1/notifications") {
      server.asked = (server.asked || 0) + 1;
      return route.fulfill({
        json: server.list.slice(0, Number(searchParams.get("limit") || 20)).map(notice)
      });
    }
    if (pathname.startsWith("/api/")) {
      return route.fulfill({ json: pathname.endsWith("verify_credentials") ? account : [] });
    }
    const file = join(root, pathname);
    if (pathname.startsWith("/static/") && existsSync(file)) {
      return route.fulfill({
        contentType: types[extname(file)] || "application/octet-stream", body: readFileSync(file)
      });
    }
    return route.fulfill({ status: 404, body: "" });
  });
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  page.on("pageerror", error => check(`no script error (${error.message})`, false));
  await page.goto(origin + path);
  await page.waitForLoadState("networkidle");
  return page;
}
const entry = page => page.locator('#xeno-nav a[href$="/admin/notifications"]');
// The dot as it is drawn: its colour and size, "" for none.
const dot = page => entry(page).locator(".icon").evaluate(icon => {
  const style = getComputedStyle(icon, "::after");
  return style.content === "none" || style.content === "normal" || !parseFloat(style.width)
    ? "" : `${style.backgroundColor} ${style.width}`;
});
const elsewhere = "/alice/admin/federated";
const notices = "/alice/admin/notifications";

for (const [size, width] of [["phone", 390], ["desktop", 1200]]) {
  for (const mode of ["light", "dark"]) {
    const page = await open(elsewhere, { list: ["n2", "n1"], seen: "n1" }, { width, mode });
    const drawn = await dot(page);
    check(`${size}, ${mode}: a red dot for a new one`,
      /^rgb\((\d+), (\d+), (\d+)\)/.test(drawn) && Number(/\((\d+)/.exec(drawn)[1]) > 180, drawn);
    check(`${size}, ${mode}: said to who does not see it`,
      await entry(page).getAttribute("aria-label") === "Notifications, new");
    if (shots) await page.screenshot({ path: join(shots, `dot-${size}-${mode}.png`), clip: { x: 0, y: 0, width, height: 120 } });
    await page.context().close();
  }
}
for (const [name, server, on] of [
  ["never opened", { list: ["n1"] }, true],
  ["nothing new", { list: ["n1"], seen: "n1" }, false],
  ["no notifications", { list: [] }, false],
  ["all cleared", { list: [], seen: "n1" }, false],
  ["the server does not say", { list: ["n1"], broken: true }, false]
]) {
  const page = await open(elsewhere, server);
  check(`${name}: ${on ? "a dot" : "no dot"}`, Boolean(await dot(page)) === on, await dot(page));
  await page.context().close();
}
{
  const server = { list: ["n3", "n2", "n1"], seen: "n1" };
  const page = await open(notices, server);
  check("opening the page marks the newest as seen", server.seen === "n3", server.seen);
  check("and puts the dot out", await dot(page) === "");
  await page.getByRole("button", { name: "Dismiss" }).first().click();
  await page.waitForLoadState("networkidle");
  await page.waitForTimeout(200);
  check("taking away the newest leaves nothing new", server.seen === "n2", server.seen);
  await page.goto(origin + elsewhere);
  await page.waitForLoadState("networkidle");
  check("no dot on the next page", await dot(page) === "");
  server.list.unshift("n4");
  await page.evaluate(() => document.dispatchEvent(new Event("visibilitychange")));
  await page.waitForTimeout(300);
  check("back on the tab: a dot for what came meanwhile", Boolean(await dot(page)));
  await page.context().close();
}

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
