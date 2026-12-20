/* Dasyure skins: a look chosen per browser, and a light/dark mode inside the
   looks that carry both.  Loaded synchronously in <head> so the skin, the mode
   and the skin's stylesheet are on the page before it paints.

   Two keys, because they are two decisions: dasyure-skin names the look
   (absent means the one this file lists first), dasyure-theme is the light or
   dark choice that the looks with both modes follow.  A look with a single
   mode keeps the stored choice untouched, so going back to a two-mode look
   restores what the reader had. */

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

  function skinById(id) {
    for (var i = 0; i < SKINS.length; i++) {
      if (SKINS[i].id === id) return SKINS[i];
    }
    return null;
  }

  function readSkin() {
    try {
      var value = window.localStorage.getItem(SKIN_KEY);
      return value ? skinById(value) : null;
    } catch (_) {
      return null;
    }
  }

  function activeSkin() {
    return readSkin() || SKINS[0];
  }

  function systemTheme() {
    return media && media.matches ? "dark" : "light";
  }

  /* The mode the page takes: the only one a single-mode skin has, otherwise
     the stored choice, otherwise the system's. */
  function effectiveMode(skin) {
    if (skin.modes.length === 1) return skin.modes[0];
    return stored || systemTheme();
  }

  /* The ?v= marker the server put on this script, so the skin's stylesheet is
     cached and invalidated with the rest of the assets. */
  function assetMarker() {
    var script = document.currentScript;
    if (!script) return "";
    var match = /[?&]v=([^&]+)/.exec(script.src || "");
    return match ? "?v=" + match[1] : "";
  }

  function ensureSkinStyle(skin) {
    var id = "xeno-skin-style";
    var existing = document.getElementById(id);
    if (skin.id === SKINS[0].id) {
      if (existing && existing.parentNode) existing.parentNode.removeChild(existing);
      return;
    }
    var href = "/static/dasyure/themes/" + skin.id + ".css" + assetMarker();
    if (existing) {
      if (existing.getAttribute("href") !== href) existing.setAttribute("href", href);
      return;
    }
    var link = document.createElement("link");
    link.id = id;
    link.setAttribute("rel", "stylesheet");
    link.setAttribute("href", href);
    (document.head || document.documentElement).appendChild(link);
  }

  function skinColor(skin, mode) {
    return skin.themeColor[mode]
      || skin.themeColor.dark
      || skin.themeColor.light
      || "#000000";
  }

  function updateButton(mode, skin) {
    if (!button) return;
    // A skin with one mode has nothing to switch: the button goes away rather
    // than offering a choice that would have no effect.
    button.hidden = skin.modes.length < 2;
    if (button.hidden) return;
    var next = mode === "dark" ? "light" : "dark";
    var label = next === "dark" ? "Switch to dark theme" : "Switch to light theme";
    button.setAttribute("aria-label", label);
    button.setAttribute("title", label);
  }

  function applyTheme() {
    var skin = activeSkin();
    var mode = effectiveMode(skin);
    root.setAttribute("data-skin", skin.id);
    root.setAttribute("data-theme", mode);
    ensureSkinStyle(skin);
    var meta = document.querySelector('meta[name="theme-color"]');
    if (meta) {
      meta.setAttribute("content", skinColor(skin, mode));
    }
    updateButton(mode, skin);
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
      var skin = activeSkin();
      stored = effectiveMode(skin) === "dark" ? "light" : "dark";
      try {
        window.localStorage.setItem(STORAGE_KEY, stored);
      } catch (_) {
        /* Storage blocked: keep the choice for this page load only. */
      }
      applyTheme();
    });
    document.body.appendChild(button);
    updateButton(effectiveMode(activeSkin()), activeSkin());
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
    if (event.key !== null && event.key !== STORAGE_KEY && event.key !== SKIN_KEY) return;
    stored = readStored();
    applyTheme();
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", createButton);
  } else {
    createButton();
  }
})();
