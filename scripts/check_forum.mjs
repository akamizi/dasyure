/* The forum view: one row for each discussion, what is new in it, and the
   way back to the timeline, checked in a real browser on the real ui.js.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_forum.mjs [screenshot directory] */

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
function check(name, actual, expected) {
  const passed = actual === expected;
  console.log((passed ? "ok   " : "FAIL ") + name
    + (passed ? "" : `\n       got  ${JSON.stringify(actual)}\n       want ${JSON.stringify(expected)}`));
  if (!passed) failures++;
}
// Something that takes a moment: the check fails if it never comes.
async function soon(name, action) {
  let message = "";
  try { await action(); } catch (error) { message = error.message.split("\n")[0]; }
  check(name, message, "");
}

const person = (username, host) => ({
  id: `${username}@${host}`, username, acct: `${username}@${host}`, display_name: username,
  url: `https://${host}/${username}`, uri: `https://${host}/${username}`,
  avatar: "/static/dasyure/default-icon.png", emojis: []
});
const alice = person("alice", "dasyure.test");
const bob = person("bob", "good.example");
const carol = person("carol", "good.example");
const post = (id, account, extra = {}) => ({
  id, account, mentions: [], content: `<p>Post ${id}</p>`, created_at: "2026-12-22T10:00:00Z",
  url: `${account.url}/p/${id}`, uri: `${account.url}/p/${id}`, visibility: "public",
  emojis: [], tags: [], reactions: [], sensitive: false, media_attachments: [], ...extra
});
const row = (id, extra = {}) => ({
  id, title: `Discussion ${id}`, account: bob, emojis: [], created_at: "2026-12-22T10:00:00Z",
  boosted_by: null, replies_count: 0, replies_more: false, new_count: 0,
  last_account: null, last_at: null, ...extra
});
const answered = (id, replies, news = 0, extra = {}) => row(id, {
  replies_count: replies, new_count: news, last_account: carol,
  last_at: "2026-12-23T09:00:00Z", ...extra
});

const types = { ".js": "text/javascript", ".css": "text/css", ".png": "image/png" };
const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);
const shell = (view, resource, skin, dark) => `<!DOCTYPE html><html data-skin="${skin}"${
  dark ? ' data-theme="dark"' : ""}><head>
<meta name="viewport" content="width=device-width, initial-scale=1">
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script></head><body>
<main id="xeno-app" class="xeno-shell xeno-main" data-view="${view}" data-resource="${resource}"
data-actor="${alice.url}" data-uid="alice" data-host="dasyure.test" data-can-limit="false"></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;

// Opens a view.  pages: the forum's, one list of rows each.  thread: a post
// and what comes with it.  asked: every request to the API.
async function open(view, {
  resource = "", pages = [[]], thread = null, news = [], readCode = 200,
  storage = "works", chosen = "", width = 800, skin = "dasyure", dark = false
} = {}) {
  const context = await browser.newContext({
    viewport: { width, height: 700 }, colorScheme: dark ? "dark" : "light"
  });
  // theme.js puts on the look the browser has saved.
  await context.addInitScript(([look, mode]) => {
    localStorage.setItem("dasyure-skin", look);
    localStorage.setItem("dasyure-theme", mode);
  }, [skin, dark ? "dark" : "light"]);
  const asked = [];
  const read = [];
  const filters = []; // of every page of the forum asked for
  const state = { pages };
  if (storage === "broken") {
    await context.addInitScript(() => {
      for (const name of ["getItem", "setItem", "removeItem"]) {
        const real = Storage.prototype[name];
        Storage.prototype[name] = function (key, ...rest) {
          if (["dasyure-view", "dasyure-forum-all"].includes(key)) throw new Error("storage refused");
          return real.call(this, key, ...rest);
        };
      }
    });
  }
  await context.route("**/*", route => {
    const request = route.request();
    const url = new URL(request.url());
    const path = url.pathname;
    if (path === "/app") {
      return route.fulfill({ contentType: "text/html", body: shell(view, resource, skin, dark) });
    }
    if (path.startsWith("/api/")) asked.push(`${request.method()} ${path}`);
    if (path === "/api/v1/dasyure/forum/read") {
      read.push(request.postDataJSON());
      return route.fulfill({ status: readCode,
        json: readCode === 200 ? { new: news } : { error: "no" } });
    }
    if (path.startsWith("/api/v1/dasyure/forum/")) {
      const at = Number(url.searchParams.get("cursor") || 0);
      filters.push(url.searchParams.get("answered") || "");
      const more = at + 1 < state.pages.length;
      return route.fulfill({
        json: state.pages[at] || [],
        headers: more ? { Link: `<${origin}${path}?cursor=${at + 1}${
          filters.at(-1) && "&answered=1"}>; rel="next"` } : {}
      });
    }
    if (path.startsWith("/api/v1/timelines/")) {
      return route.fulfill({ json: [post("1", bob)] });
    }
    if (path === "/api/v1/statuses" && request.method() === "POST") {
      const sent = request.postDataJSON();
      state.sent = sent;
      state.pages = [[row("new", { title: sent.status, account: alice }), ...state.pages[0]],
        ...state.pages.slice(1)];
      return route.fulfill({ json: post("new", alice, { content: `<p>${sent.status}</p>` }) });
    }
    if (thread && path === `/api/v1/statuses/${thread.status.id}`) {
      return route.fulfill({ json: thread.status });
    }
    if (thread && path === `/api/v1/statuses/${thread.status.id}/context`) {
      return route.fulfill({ json: { ancestors: [], descendants: thread.replies } });
    }
    if (path.startsWith("/api/")) {
      return route.fulfill({ json: path.endsWith("verify_credentials") ? alice : [] });
    }
    const file = join(root, path);
    if (path.startsWith("/static/") && existsSync(file)) {
      return route.fulfill({ contentType: types[extname(file)], body: readFileSync(file) });
    }
    return route.fulfill({ status: 404, body: "" });
  });
  const page = await context.newPage();
  page.setDefaultTimeout(2500);
  page.on("pageerror", error => check(`no script error (${error.message})`, false, true));
  await page.goto(`${origin}/app`);
  if (chosen) {
    await page.evaluate(value => localStorage.setItem("dasyure-view", value), chosen);
    asked.length = 0;
    await page.reload();
  }
  return {
    page, asked, read, filters, state, rows: page.locator(".xeno-forum-row"),
    button: name => page.locator(".xeno-view-switch").getByRole("button", { name, exact: true }),
    posts: page.locator(".xeno-feed .xeno-status"),
    close: () => context.close()
  };
}
const forumAsked = it => it.asked.filter(one => one.includes("/forum/")).length;

// 1, 2: the timeline unless chosen, and the choice is kept.
let it = await open("home", { pages: [[answered("a", 2)]] });
await it.page.getByText("Post 1").waitFor();
check("nothing chosen: Home is the timeline", it.asked.includes("GET /api/v1/timelines/home"), true);
check("...and the forum is not asked for", forumAsked(it), 0);
await soon("the switch says which one is shown", async () => {
  check("Timeline is pressed", await it.button("Timeline").getAttribute("aria-pressed"), "true");
  check("Forum is not", await it.button("Forum").getAttribute("aria-pressed"), "false");
});
await soon("a click on Forum shows the discussions", async () => {
  await it.button("Forum").click();
  await it.rows.first().waitFor();
});
check("...and no timeline", await it.page.getByText("Post 1").count(), 0);
check("...with its heading", await it.page.getByText("Recent activity grouped by conversation.").count(), 1);
await it.page.reload();
await soon("the forum stays after a reload", () => it.rows.first().waitFor());
await soon("a click on Timeline goes back", async () => {
  await it.button("Timeline").click();
  await it.page.getByText("Post 1").waitFor();
});
check("...and the rows go", await it.rows.count(), 0);
await it.page.reload();
await it.page.getByText("Post 1").waitFor();
check("the timeline stays after a reload", await it.rows.count(), 0);
await it.close();

for (const view of ["notifications", "federated", "list"]) {
  it = await open(view, { chosen: "forum", resource: "1" });
  await it.page.waitForTimeout(200);
  check(`no switch in ${view}`, await it.page.locator(".xeno-view-switch").count(), 0);
  check("...and no forum", forumAsked(it), 0);
  await it.close();
}

// 3: a browser that refuses to store anything.
it = await open("home", { storage: "broken", pages: [[answered("a", 2)]] });
await it.page.getByText("Post 1").waitFor();
await soon("without storage the switch works all the same", async () => {
  await it.button("Forum").click();
  await it.rows.first().waitFor();
});
await it.close();

// 4: what a row says.
it = await open("home", { chosen: "forum", pages: [[
  answered("a", 12, 4), answered("b", 50, 50, { replies_more: true }), answered("c", 1), row("d"),
  answered("f", 50, 3, { replies_more: true }),
  row("e", { title: '<img src=x onerror="window.broken = 1">', boosted_by: carol })
]] });
await soon("the rows are there", () => it.rows.nth(5).waitFor());
const text = index => it.rows.nth(index).innerText({ timeout: 500 }).catch(() => "");
check("a title", (await text(0)).includes("Discussion a"), true);
check("...the replies", (await text(0)).includes("12 replies"), true);
check("...the new ones", (await text(0)).includes("4 new"), true);
check("...who answered last", (await text(0)).includes("carol"), true);
check("...and it leads to the post",
  await it.rows.nth(0).locator("a[href$='/admin/status/a']").count() > 0, true);
check("more than counted", (await text(1)).includes("50+ replies"), true);
check("...the new ones too", (await text(1)).includes("50+ new"), true);
check("one reply", (await text(2)).includes("1 reply"), true);
check("...is not plural", (await text(2)).includes("1 replies"), false);
check("...and nothing new", await it.rows.nth(2).locator(".xeno-forum-new").count(), 0);
check("no replies", (await text(3)).includes("no replies"), true);
check("few new ones among more than counted are exact", (await text(4)).includes("3 new"), true);
check("a title is text", (await text(5)).includes("<img src=x"), true);
check("...never run", await it.page.evaluate(() => window.broken || 0), 0);
check("a boost says whose", (await text(5)).includes("carol"), true);
if (shots) await it.page.screenshot({ path: join(shots, "forum-home.png") });
await it.close();

it = await open("home", { chosen: "forum" });
await soon("an empty forum says so", () => it.page.locator(".xeno-forum .xeno-empty").waitFor());
await it.close();

// Only the discussions with replies, unless the reader wants them all.
const only = () => it.page.getByRole("checkbox", { name: "Only with replies" });
for (const storage of ["works", "broken"]) {
  it = await open("home", { storage, pages: [[answered("a", 2)], [answered("b", 1)]] });
  await soon(`only with replies, storage ${storage}`, async () => {
    await it.button("Forum").click();
    await it.rows.first().waitFor();
    check("...at first", await only().isChecked({ timeout: 500 }).catch(() => null), true);
    check("...as the server is told", it.filters.join(), "1");
    await only().uncheck();
    await it.page.waitForFunction(() => document.querySelector(".xeno-forum-row"));
    check("...or all of them", it.filters.join(), "1,");
    check("...drawn once", await it.rows.count(), 1);
  });
  if (storage === "works") {
    await it.page.reload();
    await soon("the choice stays after a reload", async () => {
      await it.rows.first().waitFor();
      check("...all of them", await only().isChecked(), false);
      check("...as the server is told", it.filters.at(-1), "");
      await only().check();
      await it.rows.first().waitFor();
      check("...and back", it.filters.at(-1), "1");
    });
  }
  await it.close();
}

it = await open("home", { chosen: "forum" });
await soon("none with replies: the way to all of them", async () => {
  await it.page.getByText("No discussions with replies").waitFor();
  it.state.pages = [[row("a")]];
  await it.page.getByRole("button", { name: "Show all" }).click();
  await it.rows.first().waitFor();
  check("...the switch says so", await only().isChecked(), false);
});
await it.close();

// 5, 6: a new discussion.
it = await open("tag", { resource: "ada", chosen: "forum", pages: [[answered("a", 2)]] });
await soon("the discussions of a hashtag", () => it.rows.first().waitFor());
check("...asked for by its name", it.asked.includes("GET /api/v1/dasyure/forum/tag/ada"), true);
const box = () => it.page.locator(".xeno-compose textarea");
await soon("New discussion opens the form", async () => {
  await it.page.getByRole("button", { name: "New discussion" }).click();
  await box().waitFor();
  check("...with the hashtag", await box().inputValue(), "#ada ");
  check("...public", await it.page.locator(".xeno-compose-controls select").inputValue(), "public");
  await box().fill("#ada my question");
  await it.page.locator(".xeno-compose button[type=submit]").click();
  await it.page.locator(".xeno-forum-row", { hasText: "my question" }).waitFor();
  check("its row comes by itself, once",
    await it.page.locator(".xeno-forum-row", { hasText: "my question" }).count(), 1);
  check("...with the others", await it.rows.count(), 2);
});
await it.close();

it = await open("home", { chosen: "forum", pages: [[answered("a", 2)]] });
await soon("in Home it goes to the form that is there", async () => {
  await it.rows.first().waitFor();
  await it.page.getByRole("button", { name: "New discussion" }).click();
  check("...the only one", await box().count(), 1);
  check("...ready to write in", await box().evaluate(one => one === document.activeElement), true);
  await box().fill("hello all");
  await it.page.locator(".xeno-compose button[type=submit]").click();
  await it.page.locator(".xeno-forum-row", { hasText: "hello all" }).waitFor();
});
await it.close();

it = await open("home", { chosen: "forum", pages: [
  [answered("a", 2), row("b")], [row("c")], [row("d")]] });
await soon("a new discussion leaves the rows read so far", async () => {
  await it.rows.nth(1).waitFor();
  await it.page.locator(".xeno-more").click();
  await it.rows.nth(2).waitFor();
  await box().fill("one more");
  await it.page.locator(".xeno-compose button[type=submit]").click();
  await it.page.locator(".xeno-forum-row", { hasText: "one more" }).waitFor();
  check("...with the new one on top",
    (await it.page.locator(".xeno-forum-title").allInnerTexts()).join(),
    "one more,Discussion a,Discussion b,Discussion c");
  await it.page.locator(".xeno-more").click();
  await it.rows.nth(4).waitFor();
  check("...and More goes on from there", (await it.rows.nth(4).innerText()).includes("Discussion d"), true);
});
await it.close();

it = await open("tag", { resource: "ada", chosen: "forum", pages: [[answered("a", 2)]] });
await soon("a draft is kept from one view to the other", async () => {
  await it.rows.first().waitFor();
  await it.page.getByRole("button", { name: "New discussion" }).click();
  await box().fill("#ada half a thought");
  await it.button("Timeline").click();
  await it.page.getByText("Post 1").waitFor();
  await it.button("Forum").click();
  await it.rows.first().waitFor();
  check("...as it was", await box().inputValue({ timeout: 500 }).catch(() => ""), "#ada half a thought");
});
await it.close();

// 7: pages that repeat a discussion.
const more = () => it.page.locator(".xeno-more");
it = await open("home", { chosen: "forum", pages: [
  [answered("a", 2), row("b")], [row("a"), row("c")], [row("b"), row("a")], [row("d")], [row("a")]
] });
await soon("a repeated discussion is drawn once", async () => {
  await it.rows.nth(1).waitFor();
  await more().click();
  await it.rows.nth(2).waitFor();
  check("...as it was first", (await it.rows.nth(0).innerText()).includes("2 replies"), true);
  check("...three in all", await it.rows.count(), 3);
  await more().click();
  await it.rows.nth(3).waitFor();
  check("a page of repetitions asks for the next", await it.rows.count(), 4);
  await more().click();
  await more().waitFor({ state: "detached" });
  check("More goes when there is nothing left", await it.rows.count(), 4);
});
await it.close();

it = await open("home", { chosen: "forum",
  pages: [[row("a")], ...Array.from({ length: 30 }, () => [row("a")])] });
await soon("only repetitions", async () => {
  await it.rows.first().waitFor();
  const before = forumAsked(it);
  await more().click();
  await it.page.waitForTimeout(400);
  check("...no more than five pages at a time", forumAsked(it) - before, 5);
  check("...and More is still there", await more().isEnabled(), true);
});
await it.close();

// 8, 9: the conversation, opened from anywhere.
const thread = {
  status: post("a", bob),
  replies: [
    ...Array.from({ length: 12 }, (_, index) =>
      post(`r${index}`, carol, { in_reply_to_id: index ? `r${index - 1}` : "a" })),
    post("lost", carol, { in_reply_to_id: "of-a-blocked-person" })
  ]
};
it = await open("status", { resource: "a", thread, news: ["r9", "lost"] });
await it.page.getByText("Post r11").waitFor();
await soon("what is shown is told to the server", async () => {
  await it.page.locator(".xeno-reply-new").first().waitFor();
});
check("...once", it.read.length, 1);
check("...for this post", it.read[0]?.id, "a");
check("...every post on the page", [...(it.read[0]?.shown || [])].sort().join(),
  ["a", ...thread.replies.map(one => one.id)].sort().join());
check("a reply whose parent is not here is shown", await it.page.getByText("Post lost").count(), 1);
check("the new ones are marked", await it.page.locator(".xeno-reply-new").count(), 2);
await it.page.waitForTimeout(300);
check("...and the first is in sight", await it.page.evaluate(() => {
  const box = document.querySelector(".xeno-reply-new")?.getBoundingClientRect();
  return Boolean(box) && box.top >= 0 && box.top < innerHeight;
}), true);
if (shots) await it.page.screenshot({ path: join(shots, "forum-thread.png") });
await it.close();

it = await open("status", { resource: "a", thread });
await it.page.getByText("Post r11").waitFor();
await it.page.waitForTimeout(200);
check("nothing new: the page stays at the top", await it.page.evaluate(() => scrollY), 0);
await it.close();

// 10: the marks cannot be kept.
it = await open("status", { resource: "a", thread, readCode: 500 });
await it.page.getByText("Post r11").waitFor();
await it.page.waitForTimeout(200);
check("the server fails: it was asked", it.read.length, 1);
check("...the conversation is read all the same", await it.posts.count(), 14);
check("...without a word", await it.page.locator(".xeno-toast, .xeno-error").count(), 0);
await it.close();

// 11: a telephone.
it = await open("home", { chosen: "forum", width: 375, pages: [[
  answered("a", 50, 50, { replies_more: true, title: "Averyveryverylongwordwithoutanyspace".repeat(3) }),
  answered("b", 12, 4, { account: { ...bob, display_name: "A person with a long name ".repeat(4) },
    boosted_by: carol })
]] });
await soon("on a telephone", () => it.rows.nth(1).waitFor());
check("...nothing runs off the side", await it.page.evaluate(
  () => document.documentElement.scrollWidth <= innerWidth), true);
if (shots) await it.page.screenshot({ path: join(shots, "forum-phone.png") });
await it.close();

// Every look, to be seen by eye.
for (const skin of shots ? ["dasyure", "modern", "next", "paper", "pika", "white"] : []) {
  for (const dark of [false, true]) {
    const name = `${skin}-${dark ? "dark" : "light"}.png`;
    it = await open("home", { chosen: "forum", skin, dark, pages: [[
      answered("a", 12, 4), row("b", { boosted_by: carol }), answered("c", 1)
    ]] });
    await it.rows.nth(2).waitFor();
    await it.page.locator(".xeno-view-switch").scrollIntoViewIfNeeded();
    await it.page.screenshot({ path: join(shots, `forum-${name}`), fullPage: true });
    await it.close();
  }
}

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
