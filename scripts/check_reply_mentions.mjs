/* A reply starts with the people of the conversation it joins, checked in a
   real browser on the real ui.js.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_reply_mentions.mjs [screenshot directory] */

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

const person = (username, host) => ({
  id: `${username}@${host}`, username, acct: `${username}@${host}`, display_name: username,
  url: `https://${host}/${username}`, uri: `https://${host}/${username}`,
  avatar: "/static/dasyure/default-icon.png", emojis: []
});
const mention = (name, url) => ({ id: url, username: name, acct: name, url });
const alice = person("alice", "dasyure.test");
const mentionsAlice = mention("alice@dasyure.test", alice.url);
const bob = person("bob", "good.example");
const post = (id, account, mentions, extra = {}) => ({
  id, account, mentions, content: `<p>Post ${id}</p>`, created_at: "2026-12-22T10:00:00Z",
  url: `${account.url}/p/${id}`, uri: `${account.url}/p/${id}`, visibility: "public",
  emojis: [], tags: [], reactions: [], sensitive: false, media_attachments: [], ...extra
});

// root by carol, naming erin; alice answers; dave answers, naming carol in
// other letters and frank without his host; bob answers.  gina answered bob.
const above = [
  post("1", person("carol", "one.example"), [mention("erin@two.example", "https://two.example/erin")]),
  post("2", alice, [mention("carol@one.example", "https://one.example/carol")]),
  post("3", person("dave", "one.example"), [
    mentionsAlice, mention("Carol@One.example", "https://one.example/carol"),
    mention("frank", "https://three.example/users/frank")])
];
const below = [post("5", person("gina", "four.example"), [])];
const named = [mentionsAlice, mention("dave@one.example", "https://one.example/dave")];
const near = "@bob@good.example @dave@one.example ";
const all = `${near}@carol@one.example @erin@two.example @frank@three.example `;

const types = { ".js": "text/javascript", ".css": "text/css", ".png": "image/png" };
const browser = await chromium.launch(
  process.env.CHROMIUM ? { executablePath: process.env.CHROMIUM } : {}
);
const page_ = `<!DOCTYPE html><html data-skin="dasyure"><head>
<link rel="stylesheet" href="/static/semantic-ui/semantic.journal.min.css">
<link rel="stylesheet" href="/static/dasyure/ui.css">
<link rel="stylesheet" href="/static/dasyure/theme.css">
<script src="/static/dasyure/theme.js"></script></head><body>
<main id="xeno-app" class="xeno-shell xeno-main" data-view="home" data-resource=""
data-actor="${alice.url}" data-uid="alice" data-host="dasyure.test" data-can-limit="false"></main>
<script src="/static/dasyure/emoji.js"></script>
<script src="/static/dasyure/ui.js"></script></body></html>`;

// Opens the app on one post and its reply form.  The thread is answered
// only when release() is called.
async function reply(status, { thread = { ancestors: above, descendants: below }, code = 200 } = {}) {
  const context = await browser.newContext({ viewport: { width: 800, height: 700 } });
  const posted = [];
  let release;
  const released = new Promise(done => { release = done; });
  await context.route("**/*", async route => {
    const request = route.request();
    const path = new URL(request.url()).pathname;
    if (path === "/app") return route.fulfill({ contentType: "text/html", body: page_ });
    if (path === "/api/v1/timelines/home") return route.fulfill({ json: [status] });
    if (path === `/api/v1/statuses/${status.id}/context`) {
      await released;
      return route.fulfill({ status: code, json: thread });
    }
    if (path === "/api/v1/statuses" && request.method() === "POST") {
      posted.push(request.postDataJSON());
      return route.fulfill({ json: post("90", alice, []) });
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
  page.setDefaultTimeout(5000);
  page.on("pageerror", error => check(`no script error (${error.message})`, false, true));
  await page.goto(`${origin}/app`);
  await page.getByRole("button", { name: "Reply" }).first().click();
  const form = page.locator(".xeno-reply-form");
  const text = form.locator("textarea");
  await page.waitForTimeout(50);
  return {
    page, form, text, posted,
    value: () => text.inputValue(),
    caret: () => text.evaluate(box => box.value.slice(0, box.selectionStart)),
    thread: async () => { release(); await page.waitForTimeout(150); },
    close: () => context.close()
  };
}

let it = await reply(post("4", bob, named));
check("the author and those the post names are there at once", await it.value(), near);
check("the caret is after them", await it.caret(), near);
await it.thread();
check("then everyone up to the first post: once each, not me, not other branches",
  await it.value(), all);
check("the caret is still after them", await it.caret(), all);
if (shots) await it.page.screenshot({ path: join(shots, "reply.png") });
await it.form.locator("button[type=submit]").click();
await it.page.waitForTimeout(100);
check("names alone are not a reply", it.posted.length, 0);
await it.text.press("End");
await it.page.keyboard.type("hello");
await it.form.locator("button[type=submit]").click();
await it.page.waitForTimeout(100);
check("the names are sent with the reply", it.posted[0]?.status, `${all}hello`);
check("...as a reply to the post", it.posted[0]?.in_reply_to_id, "4");
await it.close();

it = await reply(post("4", bob, named));
await it.page.keyboard.type("quick words");
await it.text.press("ArrowLeft");
await it.thread();
check("words typed before the thread arrives are kept", await it.value(), `${all}quick words`);
check("...and the caret stays among them", await it.caret(), `${all}quick word`);
await it.close();

it = await reply(post("4", bob, named));
await it.text.fill("@bob@good.example only you");
await it.thread();
check("names taken out by hand do not come back", await it.value(), "@bob@good.example only you");
await it.close();

it = await reply(post("4", bob, named), { code: 500, thread: { error: "no" } });
await it.thread();
check("without the thread the nearest names stay", await it.value(), near);
await it.close();

for (const visibility of ["private", "direct"]) {
  it = await reply(post("4", bob, named, { visibility }));
  await it.thread();
  check(`a ${visibility} post is not opened to the rest of the thread`, await it.value(), near);
  await it.close();
}

it = await reply(post("4", alice, []), { thread: { ancestors: [], descendants: [] } });
await it.thread();
check("a reply to myself names nobody", await it.value(), "");
await it.close();

it = await reply(post("4", bob, named));
await it.page.keyboard.type("my view");
await it.form.getByRole("button", { name: "Quote" }).click();
await it.thread();
check("a quote is a new post: the names go, the words stay",
  await it.value(), "> Post 4\n\nmy view");
await it.close();

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
