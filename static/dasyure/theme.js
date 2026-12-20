/* Dasyure theme switcher: follows the system by default and remembers an
   explicit choice in localStorage.  Loaded synchronously in <head> so the
   resolved theme is on <html> before the page paints. */
(function () {
  "use strict";

  var STORAGE_KEY = "dasyure-theme";
  var SKIN_KEY = "dasyure-skin";
  // The skins this build knows.  "dasyure" is the look that has always been
  // here and has no stylesheet of its own; every other id names a file in
  // static/dasyure/themes/.  scripts/check_skins.sh keeps this list, those
  // files and the service worker's precache list in step.
  var SKINS = [
    { id: "dasyure", label: "Dasyure", modes: ["light", "dark"],
      themeColor: { light: "#000000", dark: "#121316" } }
  ];
  var root = document.documentElement;
  var media = window.matchMedia
    ? window.matchMedia("(prefers-color-scheme: dark)")
    : null;
  var stored = readStored();
  var button = null;

  function readStored() {
    try {
      var value = window.localStorage.getItem(STORAGE_KEY);
      return value === "light" || value === "dark" ? value : null;
    } catch (_) {
      return null;
    }
  }

  function systemTheme() {
    return media && media.matches ? "dark" : "light";
  }

  function activeTheme() {
    return stored || systemTheme();
  }

  function updateButton(theme) {
    if (!button) return;
    var next = theme === "dark" ? "light" : "dark";
    var label = next === "dark" ? "Switch to dark theme" : "Switch to light theme";
    button.setAttribute("aria-label", label);
    button.setAttribute("title", label);
  }

  function applyTheme() {
    var theme = activeTheme();
    root.setAttribute("data-theme", theme);
    var meta = document.querySelector('meta[name="theme-color"]');
    if (meta) {
      meta.setAttribute("content", theme === "dark" ? "#121316" : "#000000");
    }
    updateButton(theme);
  }

  function createButton() {
    if (button || !document.body) return;
    button = document.createElement("button");
    button.type = "button";
    button.className = "xeno-theme-toggle";
    button.innerHTML =
      '<svg class="xeno-theme-icon xeno-theme-moon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">' +
      '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/>' +
      '</svg>' +
      '<svg class="xeno-theme-icon xeno-theme-sun" viewBox="0 0 24 24" aria-hidden="true" focusable="false">' +
      '<circle cx="12" cy="12" r="4"/>' +
      '<path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>' +
      '</svg>';
    button.addEventListener("click", function () {
      stored = activeTheme() === "dark" ? "light" : "dark";
      try {
        window.localStorage.setItem(STORAGE_KEY, stored);
      } catch (_) {
        /* Storage blocked: keep the choice for this page load only. */
      }
      applyTheme();
    });
    document.body.appendChild(button);
    updateButton(activeTheme());
  }

  applyTheme();

  if (media) {
    var onSystemChange = function () {
      if (!stored) applyTheme();
    };
    if (media.addEventListener) {
      media.addEventListener("change", onSystemChange);
    } else if (media.addListener) {
      media.addListener(onSystemChange);
    }
  }

  window.addEventListener("storage", function (event) {
    if (event.key !== null && event.key !== STORAGE_KEY) return;
    stored = readStored();
    applyTheme();
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", createButton);
  } else {
    createButton();
  }
})();
