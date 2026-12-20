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
    removeChild(child) {
      const at = el.children.indexOf(child);
      if (at >= 0) el.children.splice(at, 1);
      child.parentNode = null;
      return child;
    },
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

  function findById(node, id) {
    for (const child of node.children) {
      if (child.id === id) return child;
      const found = findById(child, id);
      if (found) return found;
    }
    return null;
  }

  const document = {
    documentElement: html,
    head,
    body,
    readyState: "complete",
    currentScript: { src: "https://here.example/static/dasyure/theme.js?v=abc123" },
    createElement(tag) { return element(tag); },
    getElementById(id) { return findById(head, id) || findById(body, id); },
    querySelector(selector) {
      return selector.indexOf("theme-color") >= 0 ? meta : null;
    },
    addEventListener() {}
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

  // While a script runs, document.currentScript is that script; afterwards it
  // is null.  The marker is read from it, so anything that asks later is on its
  // own -- which is exactly the case the checks below have to cover.
  document.currentScript = null;

  return { html, head, body, meta, store, document, window, systemDark };
}

const onlyDasyure = `[
  { id: "dasyure", label: "Dasyure", modes: ["light", "dark"],
    themeColor: { light: "#000000", dark: "#121316" } }
]`;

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
    page.html.getAttribute("data-theme") === "light",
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

// 7. The picker appears when there is more than one skin, and not before.
function controlsOf(page) {
  return page.body.children.find((c) => c.className === "xeno-theme-controls");
}
function partOf(controls, className) {
  return controls ? controls.children.find((c) => c.className === className) : undefined;
}
function optionFor(list, id) {
  return list.children.map((item) => item.children[0])
    .find((option) => option && option.getAttribute("data-skin-id") === id);
}

function pickerChecks() {
  const page = load({ skins: oneMode });
  const controls = controlsOf(page);
  const skinButton = partOf(controls, "xeno-skin-button");
  const list = partOf(controls, "xeno-skin-list");
  check("picker: a controls container in the body", !!controls);
  check("picker: the active skin names its button",
    !!skinButton && skinButton.textContent === "Dasyure",
    skinButton && skinButton.textContent);
  check("picker: the list starts closed", !!list && list.hidden === true);
  check("picker: one option per skin", !!list && list.children.length === 2,
    list && String(list.children.length));

  if (skinButton) skinButton.dispatch("click");
  check("picker: clicking the button opens the list", !!list && list.hidden === false);
  check("picker: the button says it is open",
    !!skinButton && skinButton.getAttribute("aria-expanded") === "true",
    skinButton && skinButton.getAttribute("aria-expanded"));

  const shade = list && optionFor(list, "shade");
  if (shade) shade.dispatch("click");
  check("picker: choosing a skin stores it", page.store.get("dasyure-skin") === "shade",
    page.store.get("dasyure-skin"));
  check("picker: choosing a skin applies it", page.html.getAttribute("data-skin") === "shade");
  check("picker: choosing a skin loads its stylesheet",
    page.document.getElementById("xeno-skin-style") !== null);
  check("picker: choosing a skin closes the list", !!list && list.hidden === true);

  const link = page.document.getElementById("xeno-skin-style");
  check("picker: the stylesheet keeps the version marker",
    !!link && /\?v=abc123$/.test(link.getAttribute("href") || ""),
    link && link.getAttribute("href"));
  check("picker: the list marks the skin in use",
    !!optionFor(list, "shade") && optionFor(list, "shade").getAttribute("aria-current") === "true"
      && optionFor(list, "dasyure").getAttribute("aria-current") === null,
    optionFor(list, "shade") && optionFor(list, "shade").getAttribute("aria-current"));
  check("picker: the list is a disclosure, not a menu",
    !!list && list.getAttribute("role") === null
      && optionFor(list, "shade").getAttribute("role") === null
      && !!skinButton && skinButton.getAttribute("aria-controls") === list.id,
    list && list.getAttribute("role"));
  check("picker: the button follows the choice", !!skinButton && skinButton.textContent === "Shade",
    skinButton && skinButton.textContent);

  if (skinButton) skinButton.dispatch("click");
  if (controls) controls.dispatch("keydown", { key: "Escape" });
  check("picker: Escape closes the list", !!list && list.hidden === true);

  if (skinButton) skinButton.dispatch("click");
  const back = list && optionFor(list, "dasyure");
  if (back) back.dispatch("click");
  check("picker: back to dasyure, the skin stylesheet goes away",
    page.document.getElementById("xeno-skin-style") === null);
}

function blockedStorageChecks() {
  const page = load({ blocked: true, skins: oneMode });
  const controls = controlsOf(page);
  const list = partOf(controls, "xeno-skin-list");
  const shade = list && optionFor(list, "shade");
  if (shade) shade.dispatch("click");
  check("blocked storage: a choice still applies for this load",
    page.html.getAttribute("data-skin") === "shade",
    page.html.getAttribute("data-skin"));
}

function systemDarkChecks() {
  const page = load({ systemDark: true });
  check("system dark, nothing stored: the page is dark",
    page.html.getAttribute("data-theme") === "dark",
    page.html.getAttribute("data-theme"));
}

function singleSkinChecks() {
  const page = load({ skins: onlyDasyure });
  const controls = controlsOf(page);
  check("picker: with one skin there is no skin button",
    !!controls && partOf(controls, "xeno-skin-button") === undefined);
  check("picker: with one skin the mode button is still there",
    !!controls && partOf(controls, "xeno-theme-toggle") !== undefined);
}

for (const [name, fn] of [["picker", pickerChecks],
                          ["blocked storage", blockedStorageChecks],
                          ["system dark", systemDarkChecks],
                          ["single skin", singleSkinChecks]]) {
  try {
    fn();
  } catch (error) {
    check(name + ": the checks themselves ran", false, error && error.message);
  }
}

if (failures !== 0) {
  console.log("check_theme_dom: " + failures + " failure(s)");
  process.exit(1);
}
console.log("ok   check_theme_dom");
