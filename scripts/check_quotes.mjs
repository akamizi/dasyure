/* A quote is shown as far as its author agreed, and can be withdrawn, checked
   in a real browser on the real ui.js.

   Needs Playwright and a Chromium, so it runs by hand, not in the CI builder:
   PLAYWRIGHT=/path/to/node_modules/playwright [CHROMIUM=/path/to/chrome] \
     node scripts/check_quotes.mjs [screenshot directory] */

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
const alice = person("alice", "dasyure.test");
const bob = person("bob", "good.example");
const post = (id, account, extra = {}) => ({
  id, account, mentions: [], content: `<p>Post ${id}</p>`, created_at: "2026-12-22T10:00:00Z",
  url: `${account.url}/p/${id}`, uri: `${account.url}/p/${id}`, visibility: "public",
  emojis: [], tags: [], reactions: [], sensitive: false, media_attachments: [], ...extra
});
const quoting = (author, state, quoted) => post("9", author, {
  content: '<p>My words<span class="quote-inline"><br>RE: <a href="https://x.example/1">link</a></span></p>',
  quote: { state, quoted_status: quoted }
});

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


// Opens the app with these answers and says yes or no to a question.
async function open(view, { statuses = [], notifications = [], yes = true, code = 200 } = {}) {
  const context = await browser.newContext({ viewport: { width: 800, height: 700 } });
  const revoked = [];
  await context.route("**/*", route => {
    const request = route.request();
    const path = new URL(request.url()).pathname;
    if (path === "/app") {
      return route.fulfill({ contentType: "text/html",
        body: page_.replace('data-view="home"', `data-view="${view}"`) });
    }
    if (path === "/api/v1/timelines/home") return route.fulfill({ json: statuses });
    if (path === "/api/v1/notifications") return route.fulfill({ json: notifications });
    if (path.endsWith("/revoke")) {
      revoked.push(`${request.method()} ${path}`);
      return route.fulfill({ status: code,
        json: code === 200 ? quoting(bob, "revoked", null) : { error: "no" } });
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
  page.on("dialog", dialog => yes ? dialog.accept() : dialog.dismiss());
  await page.goto(`${origin}/app`);
  await page.getByText("My words").first().waitFor();
  return {
    page, revoked,
    box: page.locator(".xeno-quote"), note: page.locator(".xeno-quote-note"),
    link: page.locator("a[href=\"https://x.example/1\"]"), button: page.locator(".xeno-quote-withdraw"),
    close: () => context.close()
  };
}

let it = await open("home", { statuses: [quoting(alice, "accepted", post("1", bob))] });
check("an agreed quote shows the quoted post", await it.box.count(), 1);
check("...in place of its link", await it.link.count(), 0);
check("...without a note", await it.note.count(), 0);
check("another's post is not mine to withdraw", await it.button.count(), 0);
await it.close();

for (const [state, words] of [["pending", "once its author agrees"],
  ["rejected", "did not agree"], ["revoked", "withdrew it"]]) {
  it = await open("home", { statuses: [quoting(alice, state, null)] });
  check(`a ${state} quote says why`, (await it.note.textContent()).includes(words), true);
  check("...shows no post", await it.box.count(), 0);
  check("...and keeps its link", await it.link.count(), 1);
  if (shots) await it.page.screenshot({ path: join(shots, `quote-${state}.png`) });
  await it.close();
}

const ofMine = () => quoting(bob, "accepted", post("1", alice));
it = await open("home", { statuses: [ofMine()], yes: false });
if (shots) await it.page.screenshot({ path: join(shots, "quote-mine.png") });
await it.button.click();
await it.page.waitForTimeout(100);
check("a no withdraws nothing", it.revoked.length, 0);
check("...and the quote stays", await it.box.count(), 1);
await it.close();

it = await open("home", { statuses: [ofMine()] });
await it.button.click();
await it.note.waitFor();
check("a yes withdraws my post from that quote", it.revoked.join(),
  "POST /api/v1/statuses/1/quotes/9/revoke");
check("...and it is gone from the page", await it.box.count(), 0);
await it.close();

it = await open("home", { statuses: [ofMine()], code: 500 });
await it.button.click();
await it.page.waitForTimeout(200);
check("a failed withdrawal leaves the quote", await it.box.count(), 1);
check("...and the button to try again", await it.button.isEnabled(), true);
await it.close();

it = await open("notifications", { notifications: [{
  id: "n1", type: "quote", created_at: "2026-12-22T10:00:00Z", account: bob, status: ofMine()
}] });
check("a quote is told in the notifications",
  (await it.page.locator("main").textContent()).includes("quoted your post"), true);
check("...with the button to withdraw", await it.button.count(), 1);
if (shots) await it.page.screenshot({ path: join(shots, "quote-notification.png") });
await it.close();

await browser.close();
console.log(`${failures} failed`);
process.exit(failures ? 1 : 0);
