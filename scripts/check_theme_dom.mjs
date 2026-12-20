/* Behaviour of static/dasyure/theme.js, checked against stubs of the browser
   it runs in.  The lint (check_skins.sh) guards the shape of the registry; this
   guards what the page actually gets: which skin and mode land on <html>,
   which stylesheet is asked for, what theme-color says, and what happens when
   the stored choice is nonsense or the storage itself is blocked.

   Runs only where node exists: the CI builder has none, and there the lint is
   the whole gate.  Usage: node scripts/check_theme_dom.mjs */

import { readFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import vm from "node:vm";

const here = dirname(fileURLToPath(import.meta.url));
const source = readFileSync(resolve(here, "../static/dasyure/theme.js"), "utf8");

let failures = 0;
function check(name, condition, detail = "") {
  if (condition) {
    console.log("ok   " + name);
  } else {
    console.log("FAIL " + name + (detail ? " — " + detail : ""));
    failures++;
  }
}

function element(tag) {
  const el = {
    tagName: String(tag).toUpperCase(),
    attributes: {},
    children: [],
    hidden: false,
    textContent: "",
    type: "",
    id: "",
    className: "",
    listeners: {},
    setAttribute(k, v) { el.attributes[k] = String(v); },
    getAttribute(k) { return k in el.attributes ? el.attributes[k] : null; },
    removeAttribute(k) { delete el.attributes[k]; },
    appendChild(child) { el.children.push(child); child.parentNode = el; return child; },
    addEventListener(type, fn) { (el.listeners[type] = el.listeners[type] || []).push(fn); },
    dispatch(type, event = {}) {
      (el.listeners[type] || []).forEach((fn) => fn(event));
    },
    querySelector() { return null; },
    querySelectorAll() { return []; },
    contains() { return false; },
    focus() {},
    click() { el.dispatch("click", { target: el }); }
  };
  return el;
}

// One page load: a registry with a single-mode skin added, a storage that may
// be blocked, a system preference, and a script tag carrying the version marker.
function load({ stored = {}, blocked = false, systemDark = false, skins = "" } = {}) {
  const html = element("html");
  const head = element("head");
  const body = element("body");
  const meta = element("meta");
  meta.setAttribute("name", "theme-color");
  meta.setAttribute("content", "#000000");

  const byId = new Map();
  const document = {
    documentElement: html,
    head,
    body,
    readyState: "complete",
    currentScript: { src: "https://here.example/static/dasyure/theme.js?v=abc123" },
    createElement(tag) {
      const el = element(tag);
      if (el.id) byId.set(el.id, el);
      return el;
    },
    getElementById(id) {
      return byId.get(id) || head.children.find((c) => c.id === id)
        || body.children.find((c) => c.id === id) || null;
    },
    querySelector(selector) {
      return selector.indexOf("theme-color") >= 0 ? meta : null;
    },
    addEventListener() {}
  };
  // createElement sets id later in theme.js, so index lazily as well.
  const originalCreate = document.createElement;
  document.createElement = (tag) => {
    const el = originalCreate(tag);
    const define = Object.getOwnPropertyDescriptor(el, "id");
    Object.defineProperty(el, "id", {
      get: () => define.get ? define.get() : el._id || "",
      set: (value) => { el._id = value; byId.set(value, el); },
      configurable: true
    });
    return el;
  };

  const store = new Map(Object.entries(stored));
  const localStorage = blocked
    ? { getItem() { throw new Error("blocked"); }, setItem() { throw new Error("blocked"); } }
    : { getItem: (k) => (store.has(k) ? store.get(k) : null), setItem: (k, v) => store.set(k, String(v)) };

  const window = {
    localStorage,
    matchMedia: () => ({ matches: systemDark, addEventListener() {}, addListener() {} }),
    addEventListener() {},
    location: { href: "https://here.example/" }
  };

  const context = vm.createContext({
    window, document, localStorage, console,
    setTimeout, clearTimeout
  });
  context.globalThis = context;

  const text = skins ? source.replace(/var SKINS = \[[\s\S]*?\];/, "var SKINS = " + skins + ";") : source;
  vm.runInContext(text, context);

  return { html, head, body, meta, store, document, window };
}

const oneMode = `[
  { id: "dasyure", label: "Dasyure", modes: ["light", "dark"],
    themeColor: { light: "#000000", dark: "#121316" } },
  { id: "shade", label: "Shade", modes: ["dark"], themeColor: { dark: "#22272b" } }
]`;

// 1. Nothing stored: the skin that has always been here, and no extra stylesheet.
{
  const page = load();
  check("no choice: data-skin is dasyure", page.html.getAttribute("data-skin") === "dasyure",
    "got " + page.html.getAttribute("data-skin"));
  check("no choice: data-theme follows the system",
    page.html.getAttribute("data-theme") === (page.windowDark ? "dark" : "light"),
    "got " + page.html.getAttribute("data-theme"));
  check("no choice: no skin stylesheet asked for", page.document.getElementById("xeno-skin-style") === null);
}

// 2. A stored skin that no longer exists: fall back, do not break.
{
  const page = load({ stored: { "dasyure-skin": "gone" } });
  check("unknown skin: falls back to dasyure",
    page.html.getAttribute("data-skin") === "dasyure",
    "got " + page.html.getAttribute("data-skin"));
}

// 3. A single-mode skin with the opposite mode stored: the skin's mode wins.
{
  const page = load({ stored: { "dasyure-skin": "shade", "dasyure-theme": "light" }, skins: oneMode });
  check("one-mode skin: its mode wins over the stored one",
    page.html.getAttribute("data-theme") === "dark",
    "got " + page.html.getAttribute("data-theme"));
  check("one-mode skin: the stored mode is kept, not overwritten",
    page.store.get("dasyure-theme") === "light");
}

// 4. The skin's stylesheet, with the version marker of the script that loaded it.
{
  const page = load({ stored: { "dasyure-skin": "shade" }, skins: oneMode });
  const link = page.document.getElementById("xeno-skin-style");
  check("skin stylesheet is in the head", link !== null && page.head.children.includes(link));
  check("skin stylesheet points at the skin",
    link && link.getAttribute("href") === "/static/dasyure/themes/shade.css?v=abc123",
    link && link.getAttribute("href"));
}

// 5. theme-color comes from the skin, not from a constant.
{
  const page = load({ stored: { "dasyure-skin": "shade" }, skins: oneMode });
  check("theme-color follows the skin", page.meta.getAttribute("content") === "#22272b",
    page.meta.getAttribute("content"));
}

// 6. Storage blocked: the page still renders, with the default skin.
{
  const page = load({ blocked: true });
  check("blocked storage: still dasyure",
    page.html.getAttribute("data-skin") === "dasyure",
    "got " + page.html.getAttribute("data-skin"));
}

if (failures !== 0) {
  console.log("check_theme_dom: " + failures + " failure(s)");
  process.exit(1);
}
console.log("ok   check_theme_dom");
