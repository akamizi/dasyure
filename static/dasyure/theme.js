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
      themeColor: { light: "#000000", dark: "#121316" } },
    { id: "pika", label: "Pika", modes: ["dark"],
      themeColor: { dark: "#22272b" } },
    { id: "next", label: "Next", modes: ["light", "dark"],
      themeColor: { light: "#ffffff", dark: "#1e1f22" } },
    { id: "paper", label: "Paper", modes: ["light", "dark"],
      themeColor: { light: "#363533", dark: "#b1b1b1" } },
    { id: "modern", label: "Modern", modes: ["light", "dark"],
      themeColor: { light: "#ffffff", dark: "#19191c" } },
    { id: "white", label: "White", modes: ["light"],
      themeColor: { light: "#ffffff" } }
  ];
  var root = document.documentElement;
  var media = window.matchMedia
    ? window.matchMedia("(prefers-color-scheme: dark)")
    : null;
  var stored = readStored();
  // document.currentScript is set only while this file runs.  The build marker
  // is read once, here, because every later repaint happens from an event
  // handler, where it would come back empty and rewrite the stylesheet to an
  // unversioned URL: a second cache entry and a second download.
  var marker = assetMarker();
  // A skin chosen while storage refuses to keep it still holds for this load.
  var chosen = null;
  var controls = null;
  var skinButton = null;
  var skinList = null;
  var modeButton = null;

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
    return (chosen && skinById(chosen)) || readSkin() || SKINS[0];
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
    var href = "/static/dasyure/themes/" + skin.id + ".css" + marker;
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

  function updateModeButton(mode, skin) {
    if (!modeButton) return;
    // A skin with one mode has nothing to switch: the button goes away rather
    // than offering a choice that would have no effect.
    modeButton.hidden = skin.modes.length < 2;
    if (modeButton.hidden) return;
    var next = mode === "dark" ? "light" : "dark";
    var label = next === "dark" ? "Switch to dark theme" : "Switch to light theme";
    modeButton.setAttribute("aria-label", label);
    modeButton.setAttribute("title", label);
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
    if (skinButton) skinButton.textContent = skin.label;
    markCurrent(skin);
    updateModeButton(mode, skin);
  }

  /* The list is a disclosure, not a menu: the entries are buttons in source
     order, and this is what tells a screen reader which one is on. */
  function markCurrent(skin) {
    if (!skinList) return;
    for (var i = 0; i < skinList.children.length; i++) {
      var item = skinList.children[i];
      for (var j = 0; j < item.children.length; j++) {
        var option = item.children[j];
        if (!option.getAttribute) continue;
        if (option.getAttribute("data-skin-id") === skin.id) {
          option.setAttribute("aria-current", "true");
        } else {
          option.removeAttribute("aria-current");
        }
      }
    }
  }

  function setListOpen(open) {
    if (!skinList || !skinButton) return;
    skinList.hidden = !open;
    skinButton.setAttribute("aria-expanded", open ? "true" : "false");
  }

  function chooseSkin(id) {
    chosen = id;
    try {
      window.localStorage.setItem(SKIN_KEY, id);
    } catch (_) {
      /* Storage blocked: the choice holds for this page load, which is what
         `chosen` above is for. */
    }
    applyTheme();
    setListOpen(false);
    if (skinButton) skinButton.focus();
  }

  function createSkinButton() {
    skinButton = document.createElement("button");
    skinButton.type = "button";
    skinButton.className = "xeno-skin-button";
    skinButton.setAttribute("aria-expanded", "false");
    skinButton.textContent = activeSkin().label;
    skinButton.addEventListener("click", function () {
      setListOpen(skinList ? skinList.hidden : false);
    });

    skinList = document.createElement("ul");
    skinList.className = "xeno-skin-list";
    skinList.id = "xeno-skin-list";
    skinList.setAttribute("aria-label", "Skin");
    skinList.hidden = true;
    skinButton.setAttribute("aria-controls", skinList.id);

    for (var i = 0; i < SKINS.length; i++) {
      var item = document.createElement("li");
      var option = document.createElement("button");
      option.type = "button";
      option.className = "xeno-skin-option";
      option.setAttribute("data-skin-id", SKINS[i].id);
      option.textContent = SKINS[i].label;
      option.addEventListener("click", (function (id) {
        return function () { chooseSkin(id); };
      })(SKINS[i].id));
      item.appendChild(option);
      skinList.appendChild(item);
    }
  }

  function createControls() {
    if (controls || !document.body) return;

    controls = document.createElement("div");
    controls.className = "xeno-theme-controls";

    if (SKINS.length > 1) {
      createSkinButton();
      controls.appendChild(skinButton);
      controls.appendChild(skinList);
      controls.addEventListener("keydown", function (event) {
        if (event.key === "Escape" && skinList && !skinList.hidden) {
          setListOpen(false);
          skinButton.focus();
        }
      });
      document.addEventListener("click", function (event) {
        if (!skinList || skinList.hidden) return;
        var target = event.target;
        if (controls.contains && target && controls.contains(target)) return;
        setListOpen(false);
      });
    }

    modeButton = document.createElement("button");
    modeButton.type = "button";
    modeButton.className = "xeno-theme-toggle";
    modeButton.innerHTML =
      '<svg class="xeno-theme-icon xeno-theme-moon" viewBox="0 0 24 24" aria-hidden="true" focusable="false">' +
      '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/>' +
      '</svg>' +
      '<svg class="xeno-theme-icon xeno-theme-sun" viewBox="0 0 24 24" aria-hidden="true" focusable="false">' +
      '<circle cx="12" cy="12" r="4"/>' +
      '<path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>' +
      '</svg>';
    modeButton.addEventListener("click", function () {
      var skin = activeSkin();
      stored = effectiveMode(skin) === "dark" ? "light" : "dark";
      try {
        window.localStorage.setItem(STORAGE_KEY, stored);
      } catch (_) {
        /* Storage blocked: keep the choice for this page load only. */
      }
      applyTheme();
    });
    controls.appendChild(modeButton);

    document.body.appendChild(controls);
    applyTheme();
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
    // Another tab has spoken: its choice is the stored one again, and the
    // in-memory copy of a blocked click must not keep winning over it.
    chosen = null;
    applyTheme();
  });

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", createControls);
  } else {
    createControls();
  }
})();
