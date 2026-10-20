(() => {
  "use strict";

  // All custom-emoji rendering/picking logic for the Web UI, isolated from
  // the rest of ui.js on purpose so it can be read, tested, and changed on
  // its own. Mastodon-API objects (Account, Status) never embed emoji
  // images in display_name/note/content themselves -- they carry a
  // companion "emojis" array (shortcode/url pairs) and expect the client
  // to substitute ":shortcode:" occurrences itself. Depends on a few
  // primitives from ui.js (node/api/cleanHTML) rather than duplicating
  // them, so it's created as a factory ui.js calls once with those
  // passed in, instead of a classic-script global reaching into ui.js's
  // closure.
  window.StabbypossumEmoji = function createEmojiHelpers({ node, api, cleanHTML }) {
    function emojiFragment(text, emojis) {
      const fragment = document.createDocumentFragment();
      const value = text || "";
      const byShortcode = new Map(
        (emojis || []).map(emoji => [emoji.shortcode, emoji])
      );
      if (!byShortcode.size || !value.includes(":")) {
        fragment.append(document.createTextNode(value));
        return fragment;
      }

      const pattern = /:([a-zA-Z0-9_]+):/g;
      let lastIndex = 0;
      let match;
      while ((match = pattern.exec(value))) {
        const emoji = byShortcode.get(match[1]);
        if (!emoji) continue;
        if (match.index > lastIndex) {
          fragment.append(
            document.createTextNode(value.slice(lastIndex, match.index))
          );
        }
        const img = document.createElement("img");
        img.src = emoji.static_url || emoji.url;
        img.alt = match[0];
        img.title = match[0];
        img.className = "xeno-emoji";
        fragment.append(img);
        lastIndex = pattern.lastIndex;
      }
      fragment.append(document.createTextNode(value.slice(lastIndex)));
      return fragment;
    }

    function emojiNode(tag, className, text, emojis) {
      const element = document.createElement(tag);
      if (className) element.className = className;
      element.append(emojiFragment(text, emojis));
      return element;
    }

    // Same substitution as emojiFragment, but walks an already-parsed HTML
    // fragment's text nodes in place (for cleanHTML'd status content/
    // account notes, which are real markup -- <p>/<a>/etc -- not a single
    // plain string) instead of replacing the whole fragment as text.
    function applyEmojisToFragment(fragment, emojis) {
      if (!emojis || !emojis.length) return fragment;
      const walker = document.createTreeWalker(fragment, NodeFilter.SHOW_TEXT);
      const textNodes = [];
      let current;
      while ((current = walker.nextNode())) textNodes.push(current);
      for (const textNode of textNodes) {
        if (!textNode.nodeValue || !textNode.nodeValue.includes(":")) continue;
        textNode.replaceWith(emojiFragment(textNode.nodeValue, emojis));
      }
      return fragment;
    }

    function contentWithEmojis(html, emojis) {
      return applyEmojisToFragment(cleanHTML(html), emojis);
    }

    function loadCustomEmojis(query) {
      return api(
        `/api/v1/custom_emojis?q=${encodeURIComponent(query)}`,
        { retryAuth: false }
      );
    }

    // Filtered-as-you-type dropdown: without it, reacting required already
    // knowing a shortcode by heart (there was no way to browse what's
    // available). Deliberately the lighter of two options discussed with
    // the user -- no upfront emoji grid/palette to fetch and render, just
    // a short prefix-matched list that appears once the user starts typing.
    // The browser's regexp is only an early request gate. The authoritative
    // syntax, collection-prefix split, and prefix match are implemented once
    // in the backend's SPARK-proved emoji helper.
    function emojiPicker(input) {
      const minimumQueryLength = 3;
      const debounceMilliseconds = 175;
      const queryPattern = /^:([a-zA-Z0-9_]{3,}):?$/;
      const list = node("div", "xeno-emoji-picker-list");
      list.setAttribute("role", "listbox");
      list.hidden = true;
      let emojis = [];
      let loadState = "idle";
      let requestGeneration = 0;
      let debounceTimer;
      let focused = false;

      function currentQuery() {
        const match = queryPattern.exec(input.value.trim());
        return match && match[1].length >= minimumQueryLength
          ? match[1]
          : "";
      }

      function showMessage(message) {
        const status = node("div", "xeno-emoji-picker-status", message);
        status.setAttribute("role", "status");
        list.append(status);
        list.hidden = false;
      }

      function renderOptions() {
        const query = currentQuery();
        list.replaceChildren();
        if (!focused || !query) {
          list.hidden = true;
          return;
        }

        if (loadState === "loading") {
          showMessage("Loading emoji…");
          return;
        }
        if (loadState === "failed") {
          showMessage("Emoji catalog unavailable");
          return;
        }

        // Results are already filtered by the proved server-side matcher.
        // The UI only rejects malformed response items and sorts their labels.
        const matches = emojis
          .filter(emoji => emoji && typeof emoji.shortcode === "string")
          .sort((left, right) => left.shortcode.localeCompare(right.shortcode));
        if (!matches.length) {
          showMessage("No matching emoji");
          return;
        }

        matches.forEach(emoji => {
          const option = node("button", "xeno-emoji-picker-option");
          option.type = "button";
          option.setAttribute("role", "option");
          const img = document.createElement("img");
          img.src = emoji.static_url || emoji.url;
          img.alt = "";
          option.append(img, node("span", "", `:${emoji.shortcode}:`));
          // mousedown, not click: it fires before the input's blur
          // handler, so the list is still in the DOM (and un-hidden) when
          // we read it.
          option.addEventListener("mousedown", event => {
            event.preventDefault();
            input.value = `:${emoji.shortcode}:`;
            list.hidden = true;
            input.focus();
          });
          list.append(option);
        });
        list.hidden = false;
      }

      function scheduleSearch() {
        const query = currentQuery();
        requestGeneration += 1;
        const generation = requestGeneration;
        window.clearTimeout(debounceTimer);
        emojis = [];

        if (!query) {
          loadState = "idle";
          renderOptions();
          return;
        }

        loadState = "loading";
        renderOptions();
        debounceTimer = window.setTimeout(() => {
          console.debug("stabbypossum emoji picker query started", {
            query,
            queryLength: query.length,
            generation
          });
          loadCustomEmojis(query)
            .then(data => {
              if (generation !== requestGeneration || query !== currentQuery()) {
                console.debug("stabbypossum emoji picker stale result ignored", {
                  query,
                  generation,
                  currentGeneration: requestGeneration
                });
                return;
              }
              emojis = Array.isArray(data) ? data : [];
              loadState = "ready";
              console.debug("stabbypossum emoji picker query completed", {
                query,
                count: emojis.length,
                generation
              });
              // A user can finish typing before fetch + JSON parsing does.
              // Re-render at the promise boundary, without requiring another
              // keystroke, while refusing to reopen a blurred picker.
              renderOptions();
            })
            .catch(error => {
              if (generation !== requestGeneration || query !== currentQuery()) {
                console.debug("stabbypossum emoji picker stale failure ignored", {
                  query,
                  generation,
                  currentGeneration: requestGeneration
                });
                return;
              }
              emojis = [];
              loadState = "failed";
              console.error("stabbypossum emoji picker query failed", {
                query,
                generation,
                error
              });
              renderOptions();
            });
        }, debounceMilliseconds);
      }

      input.addEventListener("input", scheduleSearch);
      input.addEventListener("focus", () => {
        focused = true;
        scheduleSearch();
      });
      input.addEventListener("blur", () => {
        focused = false;
        requestGeneration += 1;
        window.clearTimeout(debounceTimer);
        window.setTimeout(() => { list.hidden = true; }, 100);
      });

      return list;
    }

    return {
      emojiFragment,
      emojiNode,
      applyEmojisToFragment,
      contentWithEmojis,
      loadCustomEmojis,
      emojiPicker
    };
  };
})();
