/* The gallery: the button that chooses a photo and the page that shows the
   chosen ones, checked in a real browser on the real ui.js and stylesheets.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_gallery.mjs [screenshot directory] */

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
const person = (id, name) => ({
  id, username: name.toLowerCase(), acct: `${name.toLowerCase()}@far.test`, display_name: name,
  url: `https://far.test/${name.toLowerCase()}`, avatar: "/static/dasyure/default-icon.png", emojis: []
});
const alice = person("1", "Alice");
const bob = person("2", "Bob");
const media = (type, id = type) => ({
  id, type, url: `${origin}/pic.svg`, preview_url: `${origin}/pic.svg`, description: `A ${id}`
});
const post = (id, attachments, more = {}) => ({
  id, account: alice, content: `<p>Post ${id}</p>`, created_at: "2026-12-22T10:00:00Z",
  url: `https://far.test/p/${id}`, uri: `https://far.test/p/${id}`, visibility: "public",
  emojis: [], mentions: [], tags: [], reactions: [], sensitive: false,
  media_attachments: attachments,
  ...(attachments.some(one => one.type === "image") ? { in_gallery: false } : {}), ...more
});
const photo = post("photo", [media("image")]);
const home = [
  photo,
  post("mixed", [media("image"), media("video")]),
  post("video", [media("video")]),
  post("audio", [media("audio")]),
  post("words", []),
  post("hidden", [media("image")], { sensitive: true }),
  post("kept", [media("image")], { in_gallery: true }),
  { ...post("boost", []), account: bob, content: "", reblog: photo }
];

// The gallery page.  A photo is drawn at the size its name says.
const drawn = (width, height) => `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}">
<rect width="100%" height="100%" fill="#247"/><circle cx="${width * .3}" cy="${height * .3}" r="${Math.min(width, height) * .2}" fill="#fc6"/>
<path d="M0 ${height} L${width * .4} ${height * .5} L${width * .6} ${height * .7} L${width * .8} ${height * .4} L${width} ${height}Z" fill="#6a8"/></svg>`;
const sized = (width, height, description, meta = true) => ({
  id: `${width}x${height}`, type: "image", url: `${origin}/size/${width}x${height}.svg`,
  preview_url: `${origin}/size/${width}x${height}.svg`, description,
  ...(meta ? { meta: { original: { width, height } } } : {})
});
const chosen = (id, day, attachments, more = {}) => ({
  published: Date.parse(`${day}T12:00:00Z`) / 1000,
  status: post(id, attachments, { created_at: `${day}T12:00:00Z`, in_gallery: true, ...more })
});
const gone = { ...media("image", "gone"), url: `${origin}/gone.jpg`, preview_url: `${origin}/gone.jpg` };
const firstPage = [
  chosen("wide", "2026-12-28", [sized(1600, 900, "A valley at dawn")], {
    content: "<p>First light <img src=x onerror=\"window.broken=1\"><script>window.broken=1</" + "script></p>" }),
  chosen("three", "2026-12-26", [sized(800, 1200, "A tower"), sized(1200, 800, "A square"),
    media("video"), sized(1000, 1000, "")]),
  chosen("covered", "2026-12-20", [sized(900, 600, "Something delicate")], { sensitive: true }),
  chosen("unsized", "2026-11-25", [sized(700, 500, "No size given", false)]),
  chosen("pano", "2026-11-24", [sized(2000, 500, "The whole bay")]),
  chosen("gone", "2026-11-22", [gone])
];
const secondPage = [
  chosen("late", "2026-11-10", [sized(1500, 1000, "A harbour")], { account: bob }),
  chosen("later", "2026-11-08", [sized(600, 900, "A lane")]),
  chosen("last", "2026-10-02", [sized(1200, 900, "A field")])
];
const page_ = view => `<!DOCTYPE html><html data-skin="dasyure"><head>
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script>
<script defer src="/static/dasyure/viewer.js"></script></head><body>
<main id="xeno-app" class="xeno-shell xeno-main"
data-view="${view}" data-resource="" data-actor="${origin}/me" data-uid="me"
data-host="dasyure.test" data-can-limit="false"></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;
const pages = { "/app": page_("home"), "/gallery": page_("gallery") };
const types = { ".js": "text/javascript", ".css": "text/css", ".png": "image/png" };

let sent = [];
let refuse = false;
let asked = [];
let failNext = false;
let paged = false;
let first = { total: 11, items: firstPage };
const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);
const context = await browser.newContext({ viewport: { width: 1000, height: 700 } });
const serve = route => {
  const request = route.request();
  const path = new URL(request.url()).pathname;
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
  const action = path.match(/^\/api\/v1\/dasyure\/gallery\/(add|remove)$/)?.[1];
  if (action && request.method() === "POST") {
    sent.push(`${action} ${request.postDataJSON().id}`);
    return refuse
      ? route.fulfill({ status: 503, json: { error: "not written: try again" } })
      : route.fulfill({ json: { in_gallery: action === "add" } });
  }
  // The boost comes on the second page: on one page Home shows a post once.
  if (path === "/api/v1/timelines/home") {
    return request.url().includes("page=2")
      ? route.fulfill({ json: home.slice(-1) })
      : route.fulfill({
        json: home.slice(0, -1),
        headers: { link: `<${origin}/api/v1/timelines/home?page=2>; rel="next"` }
      });
  }
  if (path === "/api/v1/dasyure/gallery") {
    const { search } = new URL(request.url());
    asked.push(search);
    if (!search) {
      return route.fulfill({ json: first, headers: paged
        ? { link: `<${origin}/api/v1/dasyure/gallery?cursor=second>; rel="next"` } : {} });
    }
    return failNext ? route.fulfill({ status: 503, json: {} })
      : route.fulfill({ json: { items: secondPage } });
  }
  const size = path.match(/^\/size\/(\d+)x(\d+)\.svg$/);
  if (size) {
    return route.fulfill({ contentType: "image/svg+xml", body: drawn(Number(size[1]), Number(size[2])) });
  }
  if (path.startsWith("/api/")) {
    return route.fulfill({ json: path.endsWith("verify_credentials") ? alice : [] });
  }
  const file = join(root, path);
  if (path.startsWith("/static/") && existsSync(file)) {
    return route.fulfill({ contentType: types[extname(file)], body: readFileSync(file) });
  }
  return route.fulfill({ status: 404, body: "" });
};
await context.route("**/*", serve);

async function button() {
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  await page.goto(`${origin}/app`);
  await page.locator("article").nth(home.length - 2).waitFor();
  await page.locator(".xeno-more button, button.xeno-more").first().click();
  await page.locator("article").nth(home.length - 1).waitFor();
  await page.evaluate(() => window.scrollTo(0, 0));
  const article = id => page.locator("article").nth(home.findIndex(one => one.id === id));
  const toggle = id => article(id).locator(".xeno-gallery-toggle");
  const label = async id => (await toggle(id).textContent()).trim();
  const settled = async id => page.waitForFunction(
    element => !element.disabled, await toggle(id).elementHandle());

  const there = {};
  for (const one of home) there[one.id] = await toggle(one.id).count();
  check(`only posts with a picture have the button (${JSON.stringify(there)})`,
    JSON.stringify(there) === JSON.stringify({
      photo: 1, mixed: 1, video: 0, audio: 0, words: 0, hidden: 1, kept: 1, boost: 1 }));
  if (there.photo !== 1) return;
  check("it says what it does", await label("photo") === "Add to gallery"
    && await label("kept") === "Remove from gallery");
  if (shots) {
    await article("kept").scrollIntoViewIfNeeded();
    await page.screenshot({ path: join(shots, "button.png") });
  }

  await toggle("photo").click();
  await settled("photo");
  check(`a click adds the photo (${sent})`, sent.join() === "add photo"
    && await label("photo") === "Remove from gallery");
  check("the same photo, boosted, changes with it", await label("boost") === "Remove from gallery");
  check("another photo does not", await label("mixed") === "Add to gallery");
  sent = [];
  await toggle("boost").click();
  await settled("boost");
  check(`in a boost it is the photo that goes (${sent})`, sent.join() === "remove photo"
    && await label("boost") === "Add to gallery" && await label("photo") === "Add to gallery");

  refuse = true;
  await toggle("mixed").click();
  await settled("mixed");
  refuse = false;
  check("refused, it stays as it was and says so", await label("mixed") === "Add to gallery"
    && await page.getByText("not written: try again").count() === 1);

  check("on a sensitive post it is outside what is covered",
    await toggle("hidden").isVisible()
    && await article("hidden").locator("details.xeno-sensitive-media .xeno-gallery-toggle").count() === 0);

  await article("photo").locator(".xeno-media img").click();
  check("the picture still opens large", await page.locator("dialog.xeno-viewer[open]").count() === 1);
  await page.close();
}

async function gallery() {
  const page = await context.newPage();
  page.setDefaultTimeout(5000);
  const open = async () => {
    asked = [];
    sent = [];
    await page.goto(`${origin}/gallery`);
    await page.locator(".xeno-gallery-photo").first().waitFor();
    // Down the page and back, for the pictures that wait to be seen.
    await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
    await page.locator(".xeno-gallery-lost").waitFor();
    await page.waitForFunction(() => [...document.querySelectorAll(".xeno-gallery-photo img")]
      .every(image => image.complete && image.naturalWidth));
    await page.evaluate(() => window.scrollTo(0, 0));
  };
  const main = page.locator("main");
  const photos = page.locator(".xeno-gallery-photo");
  const alts = () => page.locator(".xeno-gallery-photo img").evaluateAll(all => all.map(one => one.alt));
  const months = () => page.locator(".xeno-gallery-month h2").allTextContents();
  const viewer = page.locator("dialog.xeno-gallery-viewer[open]");
  const shown = () => viewer.locator("img.xeno-gallery-large").getAttribute("alt");
  const count = text => main.getByText(text, { exact: true }).count();
  const scrolls = () => page.evaluate(() =>
    document.documentElement.scrollWidth > document.documentElement.clientWidth);
  // The message is there and nothing is over it.
  const seen = text => page.waitForFunction(words => {
    const box = document.querySelector(".xeno-toast");
    if (!box || !box.textContent.includes(words)) return false;
    const { left, top, width, height } = box.getBoundingClientRect();
    return box.contains(document.elementFromPoint(left + width / 2, top + height / 2));
  }, text, { timeout: 2000 }).then(() => true, () => false);

  await page.goto(`${origin}/gallery`);
  if (!await photos.first().waitFor().then(() => true, () => false)) {
    check("the page shows the photos", false);
    return;
  }
  await open();
  check("the title and the number", await main.locator("h1").textContent() === "Gallery"
    && await count("11 photos") === 1);
  check(`the months (${await months()})`, (await months()).join() === "December 2026,November 2026");
  const names = ["A valley at dawn", "A tower", "A square", "Photo by Alice", "No size given", "The whole bay"];
  check(`every picture, none of the videos, each with its words (${await alts()})`,
    (await alts()).join() === names.join());

  const shapes = await page.locator(".xeno-gallery-photo img").evaluateAll(all => all.map(one => {
    const box = one.getBoundingClientRect();
    return [box.width, box.height, one.naturalWidth / one.naturalHeight];
  }));
  check("every picture whole, in its own shape", shapes.length === names.length
    && shapes.every(([width, height, ratio]) => Math.abs(width / ratio - height) <= 1));

  // A photo opened.
  if (shots) await page.screenshot({ path: join(shots, "gallery.png"), fullPage: true });
  await photos.first().click();
  check("a click opens the photo", await viewer.count() === 1 && await shown() === "A valley at dawn");
  const words = await viewer.innerText();
  check("with its author, date and text", words.includes("Alice") && words.includes("2026")
    && words.includes("First light"));
  check("and the way to the post", (await viewer.getByRole("link", { name: "Open post" })
    .getAttribute("href")).endsWith("/admin/status/wide"));
  check("nothing in the text runs", await page.evaluate(() => window.broken === undefined)
    && await viewer.locator("script, img:not(.xeno-gallery-large):not(.xeno-avatar)").count() === 0);
  if (shots) await page.screenshot({ path: join(shots, "gallery-open.png") });

  const previous = viewer.getByRole("button", { name: "Previous photo" });
  const next = viewer.getByRole("button", { name: "Next photo" });
  check("before the first there is none", await previous.isDisabled());
  await page.keyboard.press("ArrowLeft");
  check("nor with the key", await shown() === "A valley at dawn");
  await next.click();
  check("the button goes on", await shown() === "A tower");
  await page.keyboard.press("ArrowRight");
  check("so does the key", await shown() === "A square");
  await page.keyboard.press("ArrowLeft");
  check("and back", await shown() === "A tower");
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("ArrowRight");
  check("a sensitive photo reached with the arrows is covered",
    await viewer.locator("img.xeno-gallery-large").count() === 0
    && await viewer.getByText("Sensitive media").isVisible());
  for (let index = 0; index < 5; index++) await page.keyboard.press("ArrowRight");
  check("after the last there is none", await next.isDisabled()
    && (await viewer.innerText()).includes("This photo can no longer be loaded."));
  await page.keyboard.press("ArrowLeft");
  check("from there the key still goes back", await shown() === "The whole bay");
  await page.keyboard.press("Escape");
  // The browser says it closed a moment after it did.
  check("Escape closes, on the photo seen last", await page.waitForFunction(() =>
    !document.querySelector("dialog.xeno-gallery-viewer")
    && document.activeElement.querySelector("img")?.alt === "The whole bay").then(() => true, () => false));

  // Covered until asked.
  const covered = photos.nth(4);
  check("a sensitive photo is covered", await covered.innerText() === "Sensitive media"
    && await covered.locator("img").count() === 0);
  await covered.click();
  check("a click uncovers it, no more", await viewer.count() === 0
    && await covered.locator("img").getAttribute("alt") === "Something delicate");
  await covered.click();
  check("another opens it", await shown() === "Something delicate");
  await page.keyboard.press("Escape");

  // A photo that no longer loads.
  const lost = page.locator(".xeno-gallery-lost");
  const said = await lost.innerText();
  check("a photo that no longer loads says so", said.includes("This photo can no longer be loaded.")
    && said.includes("A gone") && said.includes("Alice"));
  await lost.getByRole("button", { name: "Remove from gallery" }).click();
  await lost.waitFor({ state: "detached" });
  check(`and can be taken out (${sent})`, sent.join() === "remove gone" && await count("10 photos") === 1);

  // Taken out from the large photo: all those of the post.
  await photos.nth(2).click();
  await viewer.getByRole("button", { name: "Remove from gallery" }).click();
  await main.getByText("7 photos", { exact: true }).waitFor();
  check("a post taken out goes with all its photos, and the next one is shown",
    !(await alts()).includes("A tower") && !(await alts()).includes("Photo by Alice")
    && await shown() === "Something delicate");
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("ArrowRight");
  await viewer.getByRole("button", { name: "Remove from gallery" }).click();
  await viewer.waitFor({ state: "detached" });
  check("after the last one the photo closes", await count("6 photos") === 1);
  await photos.nth(2).click();
  await viewer.getByRole("button", { name: "Remove from gallery" }).click();
  await viewer.waitFor({ state: "detached" });
  check(`a month left empty loses its title (${await months()})`, (await months()).join() === "December 2026");

  // Refused, it is said over the large photo.
  refuse = true;
  await photos.first().click();
  await viewer.getByRole("button", { name: "Remove from gallery" }).click();
  check("a refusal is seen with the photo open", await seen("not written: try again"));
  refuse = false;
  await page.keyboard.press("Escape");

  // The next page.
  paged = true;
  await open();
  failNext = true;
  const more = page.getByRole("button", { name: "More" });
  await more.click();
  await page.waitForFunction(() => !document.querySelector(".xeno-more").disabled);
  check("a page that fails can be asked again", await more.count() === 1);
  failNext = false;
  await more.click();
  await more.waitFor({ state: "detached" });
  check(`it goes on from where the first page ended (${asked.slice(1)})`,
    asked.join() === ",?cursor=second,?cursor=second");
  check("nothing is lost or repeated", (await alts()).slice(-3).join() === "A harbour,A lane,A field");
  await open();
  await more.click();
  await more.waitFor({ state: "detached" });
  check(`a month across two pages has one title (${await months()})`,
    (await months()).join() === "December 2026,November 2026,October 2026");

  // The arrows go on to the next page too.
  await open();
  failNext = true;
  await photos.nth(6).click();
  await page.keyboard.press("ArrowRight");
  const isLost = async () => (await viewer.innerText()).includes("This photo can no longer be loaded.");
  check("the last photo of a page is not the last", await isLost() && await next.isEnabled());
  await page.keyboard.press("ArrowRight");
  await page.waitForFunction(() => !document.querySelector(".xeno-gallery-next").disabled);
  check("when the next page fails it says so and stays", await isLost() && await seen("503")
    && asked.length === 2);
  failNext = false;
  // Twice before the page can answer: it is one step.
  await page.evaluate(() => {
    for (let press = 0; press < 2; press += 1) {
      document.querySelector(".xeno-gallery-viewer").dispatchEvent(
        new KeyboardEvent("keydown", { key: "ArrowRight", bubbles: true, cancelable: true }));
    }
  });
  const goes = async words => viewer.getByAltText(words).waitFor().then(() => true, () => false);
  check(`the next photo comes from the next page, asked once (${asked})`,
    await goes("A harbour") && asked.length === 3);
  await page.keyboard.press("ArrowRight");
  await page.keyboard.press("ArrowRight");
  check("after the last of all there is none", await shown() === "A field" && await next.isDisabled()
    && await more.count() === 0);
  await page.keyboard.press("Escape");
  await open();
  await photos.nth(6).click();
  await page.keyboard.press("ArrowRight");
  await viewer.getByRole("button", { name: "Remove from gallery" }).click();
  check("the last of a page taken out, the next page follows", await goes("A harbour"));
  await page.keyboard.press("Escape");
  paged = false;

  // On a phone.
  await page.setViewportSize({ width: 375, height: 700 });
  await open();
  check("on a phone nothing sticks out", !await scrolls());
  if (shots) await page.screenshot({ path: join(shots, "gallery-phone.png"), fullPage: true });
  await photos.first().click();
  check("nor with a photo open", !await scrolls() && await viewer.evaluate(
    element => element.scrollWidth <= element.clientWidth)
    && await viewer.getByRole("button", { name: "Remove from gallery" }).isVisible());
  check("and the photo takes the width there is", await viewer.locator("img.xeno-gallery-large")
    .evaluate(image => image.getBoundingClientRect().width) >= 350);
  if (shots) await page.screenshot({ path: join(shots, "gallery-open-phone.png") });
  await page.setViewportSize({ width: 1000, height: 700 });

  first = { total: 1, items: [firstPage[0]] };
  await page.goto(`${origin}/gallery`);
  await photos.first().waitFor();
  check("one photo is one photo", await count("1 photo") === 1
    && await page.getByRole("button", { name: "More" }).count() === 0);
  first = { total: 0, items: [] };
  await page.goto(`${origin}/gallery`);
  await main.getByText("No photos yet.").waitFor();
  check("an empty gallery says how to fill it", await count(
    'No photos yet. Use "Add to gallery" under the photos of a post.') === 1);
  await page.close();
}

// Every skin, light and dark, wide and narrow: nothing sticks out.
async function skins() {
  first = { total: 11, items: firstPage };
  const ids = [...readFileSync(join(root, "static/dasyure/theme.js"), "utf8")
    .split("SKINS = [")[1].split("];")[0].matchAll(/id: *"([a-z0-9-]+)"/g)].map(match => match[1]);
  const looks = ids.flatMap(skin => ["light", "dark"].map(mode => [skin, mode]));
  const wrong = [];
  await Promise.all([1000, 375].map(async width => {
    for (const [skin, mode] of looks) {
      const own = await browser.newContext({ viewport: { width, height: 700 }, colorScheme: mode });
      await own.addInitScript(([look, light]) => {
        localStorage.setItem("dasyure-skin", look);
        localStorage.setItem("dasyure-theme", light);
      }, [skin, mode]);
      await own.route("**/*", serve);
      const page = await own.newPage();
      const name = `${skin}-${mode}-${width}`;
      const scrolls = () => page.evaluate(() =>
        document.documentElement.scrollWidth > document.documentElement.clientWidth);
      const shoot = (what, fullPage) => shots
        && page.screenshot({ path: join(shots, `skin-${what}-${name}.png`), fullPage });
      await page.goto(`${origin}/gallery`);
      await page.locator(".xeno-gallery-photo").first().waitFor();
      await page.evaluate(() => window.scrollTo(0, document.body.scrollHeight));
      await page.locator(".xeno-gallery-lost").waitFor();
      if (await scrolls()) wrong.push(`${name} page`);
      await shoot("page", true);
      await page.locator(".xeno-gallery-photo").first().click();
      await page.locator("img.xeno-gallery-large").waitFor();
      if (await scrolls()) wrong.push(`${name} photo`);
      await page.locator("img.xeno-gallery-large").evaluate(image => image.decode());
      await shoot("photo", false);
      await page.goto(`${origin}/app`);
      await page.locator(".xeno-gallery-toggle").first().waitFor();
      if (await scrolls()) wrong.push(`${name} button`);
      await page.locator(".xeno-gallery-toggle").nth(1).scrollIntoViewIfNeeded();
      await shoot("button", false);
      await own.close();
    }
  }));
  check(`nothing sticks out in ${ids.length} skins (${wrong})`, ids.length > 1 && !wrong.length);
}

await button();
await gallery();
await skins();
await browser.close();
console.log(failures ? `${failures} failure(s)` : "all good");
process.exit(failures ? 1 : 0);
