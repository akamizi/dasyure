/* The pencil at the left of the bar goes to the box a post is written in,
   checked in a real browser on the real ui.js, stylesheets and bar: the
   markup of the bar is read out of Top_Nav in dasyure_ui.adb.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_new_post.mjs [screenshot directory] */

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
const posts = Array.from({ length: 20 }, (_, i) => ({
  id: String(100 - i), account, content: `<p>Post ${i}</p>`, created_at: "2026-12-22T10:00:00Z",
  url: `${actor}/p/${i}`, uri: `${actor}/p/${i}`, visibility: "public", emojis: [],
  mentions: [], tags: [], reactions: [], sensitive: false, media_attachments: []
}));
const page_ = view => `<!DOCTYPE html><html><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script></head><body class="xeno-app-page">
${bar}${view === "home" ? '<section id="xeno-composer" class="xeno-block"></section>' : ""}
<main id="xeno-app" class="xeno-main xeno-block" data-view="${view}" data-resource=""
data-actor="${actor}" data-uid="alice" data-host="dasyure.test" data-can-limit="false">
<div id="xeno-view" class="xeno-shell"></div></main>
<aside id="xeno-self" class="xeno-block"></aside>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;
const pages = { "/alice/admin": page_("home"), "/alice/admin/federated": page_("federated") };
const types = {
  ".js": "text/javascript", ".css": "text/css", ".png": "image/png", ".woff2": "font/woff2"
};

const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);

async function open(path, { width, height, skin = "dasyure", mode = "light" }) {
  const context = await browser.newContext({ viewport: { width, height } });
  await context.addInitScript(([look, light]) => {
    localStorage.setItem("dasyure-skin", look);
    localStorage.setItem("dasyure-theme", light);
  }, [skin, mode]);
  await context.route("**/*", route => {
    const { pathname } = new URL(route.request().url());
    if (pages[pathname]) {
      return route.fulfill({ contentType: "text/html", body: pages[pathname] });
    }
    if (pathname.startsWith("/api/v1/timelines/")) return route.fulfill({ json: posts });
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
  await page.locator(".xeno-status").nth(19).waitFor();
  return page;
}

// The box is on the screen, clear of the bar, with the caret in it.
const writing = page => page.evaluate(() => {
  const text = document.querySelector(".xeno-compose textarea");
  if (!text) return "no box";
  if (document.activeElement !== text) return "no caret";
  const box = text.getBoundingClientRect();
  const over = document.elementFromPoint(box.left + box.width / 2, box.top + 4);
  return box.top >= 0 && box.bottom <= innerHeight && over === text ? "" : `box at ${box.top}`;
});
const pencil = page => page.getByRole("link", { name: "New post" });

for (const [size, view] of [
  ["phone", { width: 390, height: 800 }], ["desktop", { width: 1200, height: 800 }]
]) {
  let page = await open("/alice/admin", view);
  if (await pencil(page).count() !== 1) {
    check(`${size}: the bar has the pencil`, false);
    await page.context().close();
    continue;
  }
  const first = await page.evaluate(() =>
    document.querySelector("#xeno-nav a, #xeno-nav summary").getAttribute("aria-label"));
  check(`${size}: it is the first thing in the bar`, first === "New post", first);

  await page.locator(".xeno-compose textarea").fill("a draft");
  await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
  await page.waitForTimeout(100);
  check(`${size}: the page was far down`, await page.evaluate(() => scrollY > 500));
  await pencil(page).click();
  await page.waitForTimeout(200);
  let state = await writing(page);
  check(`${size}: from down the page it goes back to the box`, state === "", state);
  check(`${size}: ...with the words already written`,
    await page.locator(".xeno-compose textarea").inputValue() === "a draft");
  await page.context().close();

  page = await open("/alice/admin/federated", view);
  await pencil(page).click();
  await page.waitForURL(url => url.pathname === "/alice/admin");
  await page.locator(".xeno-status").nth(19).waitFor();
  await page.waitForTimeout(100);
  state = await writing(page);
  check(`${size}: from another page it opens the box`, state === "", state);
  check(`${size}: ...and leaves a clean address`, page.url() === `${actor}/admin`, page.url());
  await page.context().close();

  page = await open("/alice/admin", view);
  check(`${size}: opening the home alone does not take the caret`,
    await writing(page) === "no caret");
  await page.context().close();
}

// Every entry of the bar can be reached, in every look, down to small phones.
const skins = [...readFileSync(join(root, "static/dasyure/theme.js"), "utf8")
  .matchAll(/\{ id: "([a-z]+)"/g)].map(match => match[1]);
await Promise.all(skins.map(async skin => {
  for (const width of [360, 390, 481, 560, 561, 640, 800, 960, 961, 1024, 1200]) {
    const page = await open("/alice/admin", { width, height: 800, skin });
    const hidden = await page.evaluate(() =>
      [...document.querySelectorAll("#xeno-nav .item")].filter(item => {
        const box = item.getBoundingClientRect();
        const at = x => document.elementFromPoint(x, box.top + box.height / 2);
        return !item.contains(at(box.left + 3)) || !item.contains(at(box.right - 3));
      }).map(item => item.getAttribute("aria-label") || item.textContent.trim()));
    check(`${skin} at ${width}: the whole bar is in reach`, hidden.length === 0, hidden.join(", "));
    if (shots) await page.screenshot({ path: join(shots, `bar-${skin}-${width}.png`) });
    // Playwright scrolls to what it clicks, so where the pencil is has to be
    // asked of the page, not shown by a click that works.
    await page.evaluate(() => window.scrollTo(0, document.documentElement.scrollHeight));
    await page.waitForTimeout(100);
    const place = await page.evaluate(() => {
      const link = document.querySelector(".xeno-nav-compose");
      const box = link.getBoundingClientRect();
      const at = document.elementFromPoint(box.left + box.width / 2, box.top + box.height / 2);
      return { down: scrollY, top: Math.round(box.top), seen: link.contains(at) };
    });
    check(`${skin} at ${width}: at the end of the page the pencil is still there`,
      place.down > 1000 && place.seen, JSON.stringify(place));
    if (shots) await page.screenshot({ path: join(shots, `end-${skin}-${width}.png`) });
    await page.context().close();
  }
}));

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
