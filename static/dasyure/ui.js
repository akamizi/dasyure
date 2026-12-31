(() => {
  "use strict";

  // The data attributes stay on the block, the views are drawn into the
  // measured wrapper inside it.
  const root = document.getElementById("xeno-app");
  if (!root) return;
  const app = document.getElementById("xeno-view") || root;

  // A block is there when the server emitted it, and carries no measure of
  // its own: what fills it brings the wrapper the reading width lives on.
  function blockSlot(id) {
    return document.getElementById(id) || null;
  }

  function measured(block) {
    const wrapper = node("div", "xeno-shell");
    block.replaceChildren(wrapper);
    return wrapper;
  }

  const siteURL = new URL(window.location.href);
  siteURL.username = "";
  siteURL.password = "";
  const view = root.dataset.view || "home";
  const resource = root.dataset.resource || "";
  const actorURL = new URL(root.dataset.actor, siteURL);
  const actorPath = actorURL.pathname;
  const canLimit = root.dataset.canLimit === "true";
  const defaultAvatar = "/static/dasyure/default-icon.png";
  let currentAccountPromise;
  // Mirrors Dasyure_Html_Sanitizer_Helpers on the server: two lists,
  // and the content is only as safe as the shorter of them.  The table
  // tags are six or none -- keeping TABLE and dropping TD leaves the
  // cells in a row with nothing to align them.
  const allowedContentTags = new Set([
    "A", "B", "BLOCKQUOTE", "BR", "CODE", "DEL", "EM", "I", "LI", "OL",
    "P", "PRE", "S", "SPAN", "STRONG", "U", "UL",
    "TABLE", "THEAD", "TBODY", "TR", "TH", "TD"
  ]);

  function node(tag, className, text) {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text !== undefined) element.textContent = text;
    return element;
  }

  function icon(name) {
    return node("i", `${name} icon`);
  }

  function safeURL(value, fallback = "") {
    try {
      const url = new URL(value, siteURL);
      if (url.protocol === "http:" || url.protocol === "https:") {
        return url.href;
      }
    } catch (_) {
      return fallback;
    }
    return fallback;
  }

  function cleanHTML(value) {
    const parsed = new DOMParser().parseFromString(value || "", "text/html");
    for (const element of [...parsed.body.querySelectorAll("*")]) {
      if (!allowedContentTags.has(element.tagName)) {
        element.replaceWith(document.createTextNode(element.textContent || ""));
        continue;
      }

      const originalHref =
        element.tagName === "A" ? element.getAttribute("href") || "" : "";
      for (const attribute of [...element.attributes]) {
         element.removeAttribute(attribute.name);
      }

      if (element.tagName === "A") {
        const href = safeURL(originalHref);
        if (href) {
          element.href = href;
          element.rel = "nofollow noopener noreferrer";
          element.target = "_blank";
        }
      }
    }

    const fragment = document.createDocumentFragment();
    while (parsed.body.firstChild) fragment.append(parsed.body.firstChild);
    return fragment;
  }

  // The hashtags of a post lead to their page here, not on the server the
  // post comes from.  The link of one is known by its text: the server
  // leaves nothing else on a link.
  function linkHashtags(content, tags) {
    const names = new Set((tags || []).map(tag => foldTag(tag.name)));
    for (const link of content.querySelectorAll("a[href]")) {
      const text = link.textContent.trim();
      const name = text.slice(1);
      if (!text.startsWith("#") || !names.has(foldTag(name))
          || !/^(?=.*[\p{L}\p{N}])[^\s/?#"'<>&]+$/u.test(name)) {
        continue;
      }
      link.href = tagHref(name);
      link.removeAttribute("target");
      link.removeAttribute("rel");
    }
    return content;
  }

  function tagHref(name) {
    return `${actorPath}/admin/tag/${encodeURIComponent(name)}`;
  }

  // As the server compares them.
  function foldTag(name) {
    return String(name || "").replace(/[A-Z]/g, letter => letter.toLowerCase());
  }

  function hasText(html) {
    const parsed = new DOMParser().parseFromString(html || "", "text/html");
    return (parsed.body.textContent || "").trim().length > 0;
  }

  async function api(path, options = {}) {
    const { responseMetadata = false, ...requestOptions } = options;
    const headers = new Headers(requestOptions.headers || {});
    headers.set("Accept", "application/json");
    headers.set("x-instance-ui", "1");

    if (
      requestOptions.body
      && !(requestOptions.body instanceof FormData)
      && !headers.has("Content-Type")
    ) {
      headers.set("Content-Type", "application/json");
    }

    const request = () => fetch(new URL(path, siteURL), {
      ...requestOptions,
      headers,
      credentials: "same-origin"
    });
    let response = await request();

    if (
      (requestOptions.method === undefined || requestOptions.method === "GET")
      && requestOptions.retryAuth !== false
      && (response.status === 401 || response.status === 422)
    ) {
      await new Promise(resolve => window.setTimeout(resolve, 150));
      response = await request();
    }

    //  429 is the server's congestion window, full while it is slow: the
    //  request was not run, and Retry-After says when to ask again.  A
    //  read asks again up to three times (a delivery mark refused once
    //  stayed hidden until the page was loaded again).
    for (
      let attempt = 0;
      attempt < 3
        && response.status === 429
        && (requestOptions.method === undefined || requestOptions.method === "GET");
      attempt += 1
    ) {
      const seconds = Number.parseInt(response.headers.get("Retry-After") || "1", 10);
      const wait = Math.min(Number.isFinite(seconds) && seconds > 0 ? seconds : 1, 5) * 1000;
      await new Promise(resolve => window.setTimeout(resolve, wait + Math.random() * 500));
      response = await request();
    }

    if (!response.ok) {
      //  The server says why in {"error": "..."}: show it, not the status
      //  alone (a feed refused as empty read "422 Unprocessable Entity").
      let reason = "";
      try {
        reason = (JSON.parse(await response.text()) || {}).error || "";
      } catch (_) {
        reason = "";
      }
      throw new Error(reason ? `${reason} (${response.status})`
                             : `${response.status} ${response.statusText}`);
    }

    if (response.status === 204) {
      return responseMetadata ? { data: {}, response } : {};
    }
    const text = await response.text();
    const data = text ? JSON.parse(text) : {};
    return responseMetadata ? { data, response } : data;
  }

  function responseLink(response, relation) {
    const value = response.headers.get("Link") || "";
    const escaped = relation.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const match = value.match(
      new RegExp(`<([^>]+)>\\s*;\\s*rel=(?:"${escaped}"|${escaped})(?:\\s*;|\\s*(?:,|$))`, "i")
    );
    if (!match) return "";

    try {
      const target = new URL(match[1], siteURL);
      if (
        target.origin !== siteURL.origin
        || target.username
        || target.password
      ) {
        return "";
      }
      return `${target.pathname}${target.search}`;
    } catch (_) {
      return "";
    }
  }

  // All custom-emoji rendering/picking logic lives in emoji.js (loaded
  // before this script), isolated from the rest of the UI so it can be
  // read and changed on its own. It's a factory rather than a plain
  // global so it can depend on node/api/cleanHTML without duplicating
  // them.
  const {
    emojiFragment,
    emojiNode,
    contentWithEmojis,
    emojiPicker
  } = window.DasyureEmoji({ node, api, cleanHTML });

  function currentAccount() {
    if (!currentAccountPromise) {
      currentAccountPromise = api("/api/v1/accounts/verify_credentials")
        .catch(error => {
          currentAccountPromise = null;
          throw error;
        });
    }
    return currentAccountPromise;
  }

  function isLocalURL(value) {
    try {
      return new URL(value, siteURL).origin === siteURL.origin;
    } catch (_) {
      return true;
    }
  }

  function isOwnAccount(account) {
    try {
      const accountURL = new URL(account.url, siteURL);
      return accountURL.origin === actorURL.origin
        && accountURL.pathname === actorPath;
    } catch (_) {
      return false;
    }
  }

  function toast(message, error = false) {
    document.querySelector(".xeno-toast")?.remove();
    const box = node(
      "div",
      `ui ${error ? "negative" : "positive"} message xeno-toast`,
      message
    );
    // An open dialog covers the page, and what is said there.
    (document.querySelector("dialog[open]") || document.body).append(box);
    window.setTimeout(() => box.remove(), 3500);
  }

  function emptyState(message) {
    const box = node("section", "ui basic segment xeno-empty");
    box.append(node("div", "ui header", message));
    return box;
  }

  function errorState(error) {
    const box = node("section", "ui negative message xeno-error");
    box.append(node("div", "header", "Unable to load this view"));
    box.append(node("p", "", error.message || String(error)));
    return box;
  }

  function profileHref(account) {
    return `${actorPath}/admin/account/${encodeURIComponent(account.id)}`;
  }

  function statusHref(status) {
    return `${actorPath}/admin/status/${encodeURIComponent(status.id)}`;
  }

  function accountAvatar(account, large = false) {
    const image = node(
      "img",
      `xeno-avatar${large ? " xeno-avatar-large" : ""}`
    );
    image.alt = "";
    image.loading = "lazy";
    image.src = safeURL(account.avatar || account.avatar_static, defaultAvatar);
    image.addEventListener("error", () => {
      image.src = defaultAvatar;
    }, { once: true });
    return image;
  }

  function formatDate(value) {
    const date = new Date(value);
    if (Number.isNaN(date.getTime())) return value || "";
    return new Intl.DateTimeFormat(undefined, {
      dateStyle: "medium",
      timeStyle: "short"
    }).format(date);
  }

  // In an element of its own, like the icons beside it: a phone hides the
  // words of the buttons, and a bare character would go with them.
  function hateSign() {
    const sign = node("span", "icon", "\u{1F4A9}");
    sign.setAttribute("aria-hidden", "true");
    return sign;
  }

  function actionButton(iconName, label, title) {
    const button = node("button", "ui basic compact button");
    button.type = "button";
    button.title = title;
    button.setAttribute("aria-label", label);
    button.append(icon(iconName), document.createTextNode(label));
    return button;
  }

  async function perform(button, callback) {
    button.disabled = true;
    button.classList.add("loading");
    try {
      await callback();
    } catch (error) {
      toast(error.message || String(error), true);
    } finally {
      button.disabled = false;
      button.classList.remove("loading");
    }
  }

  function contentFormatField(label = "Format") {
    const field = node("div", "field xeno-content-format");
    const caption = document.createElement("label");
    caption.textContent = label;
    const select = document.createElement("select");
    select.className = "ui dropdown";
    for (const [value, text] of [
      ["text/plain", "Text"],
      ["text/markdown", "Markdown"],
      ["text/html", "HTML"]
    ]) {
      const option = document.createElement("option");
      option.value = value;
      option.textContent = text;
      select.append(option);
    }
    select.value = "text/markdown";
    field.append(caption, select);
    return { element: field, select };
  }

  // The groups the user follows; a post sent to one is that group's.
  function groupField() {
    const field = node("div", "field xeno-group-choice");
    const caption = document.createElement("label");
    caption.textContent = "Group";
    const select = document.createElement("select");
    select.className = "ui dropdown";
    const none = document.createElement("option");
    none.value = "";
    none.textContent = "None";
    select.append(none);
    field.append(caption, select);
    api("/api/v1/dasyure/groups/followed").then(groups => {
      for (const group of Array.isArray(groups) ? groups : []) {
        const option = document.createElement("option");
        option.value = group.id;
        option.textContent = group.acct;
        select.append(option);
      }
    }).catch(() => toast("The followed groups could not be read", true));
    return { element: field, select };
  }

  function attachmentPicker(textarea) {
    const field = node("div", "field xeno-attachment-picker");
    const input = document.createElement("input");
    input.type = "file";
    input.multiple = true;
    input.accept = "image/*,video/*,audio/*";
    input.setAttribute("aria-label", "Media attachments");
    const hint = node(
      "div",
      "xeno-attachment-hint",
      "Choose media, or paste an image into the message. Up to 4 attachments."
    );
    const list = node("div", "xeno-attachment-list");
    const entries = [];

    function removeEntry(entry) {
      const index = entries.indexOf(entry);
      if (index >= 0) entries.splice(index, 1);
      render();
    }

    function render() {
      list.replaceChildren();
      entries.forEach(entry => {
        const row = node("div", "xeno-attachment-row");
        if (entry.preview) {
          const preview = document.createElement("img");
          preview.src = entry.preview;
          preview.alt = "";
          row.append(preview);
        } else {
          row.append(node("span", "xeno-attachment-kind", "MEDIA"));
        }
        const details = node("div", "xeno-attachment-details");
        details.append(node("strong", "", entry.file.name || "Pasted image"));
        const description = document.createElement("input");
        description.placeholder = "Alt text";
        description.value = entry.description;
        description.setAttribute("aria-label", `Alt text for ${entry.file.name}`);
        description.addEventListener("input", () => {
          entry.description = description.value;
        });
        details.append(description);
        const remove = node("button", "ui basic button", "Remove");
        remove.type = "button";
        remove.addEventListener("click", () => removeEntry(entry));
        row.append(details, remove);
        list.append(row);
      });
    }

    function addFiles(files) {
      const accepted = [...files].filter(file =>
        /^(image|video|audio)\//.test(file.type)
      );
      const available = Math.max(0, 4 - entries.length);
      accepted.slice(0, available).forEach(file => {
        const entry = { file, description: "", preview: "" };
        entries.push(entry);
        if (file.type.startsWith("image/")) {
          // A data: URI from FileReader, not URL.createObjectURL: the
          // latter can point at a pasted-from-clipboard File before its
          // bytes are actually readable yet, so an <img> built from it
          // immediately can show as broken even though the same File
          // uploads correctly moments later. FileReader's read is
          // explicitly asynchronous, so the preview only appears once the
          // data is genuinely there -- render() runs again on completion.
          const reader = new FileReader();
          reader.onload = () => {
            entry.preview = reader.result;
            render();
          };
          reader.readAsDataURL(file);
        }
      });
      if (accepted.length > available) {
        toast("A maximum of 4 attachments is allowed", true);
      }
      render();
    }

    input.addEventListener("change", () => {
      addFiles(input.files);
      input.value = "";
    });
    textarea.addEventListener("paste", event => {
      const images = [...(event.clipboardData?.items || [])]
        .filter(item => item.kind === "file" && item.type.startsWith("image/"))
        .map(item => item.getAsFile())
        .filter(Boolean);
      if (images.length) addFiles(images);
    });

    field.append(input, hint, list);
    return {
      element: field,
      count: () => entries.length,
      async upload() {
        const ids = [];
        for (const entry of entries) {
          const upload = new FormData();
          upload.append("file", entry.file);
          if (entry.description.trim()) {
            upload.append("description", entry.description.trim());
          }
          const attachment = await api("/api/v2/media", {
            method: "POST",
            body: upload
          });
          ids.push(attachment.id);
        }
        return ids;
      },
      reset() {
        entries.splice(0);
        input.value = "";
        render();
      }
    };
  }

  // The text of a post as Markdown quote lines: "> " before each line,
  // without the "RE:" line a quote of its own carries.
  function quotedLines(status) {
    const parsed = new DOMParser().parseFromString(
      withoutQuoteInline(status.content), "text/html");
    for (const br of [...parsed.body.querySelectorAll("br")]) br.replaceWith("\n");
    const paragraphs = [...parsed.body.querySelectorAll("p")];
    const text = paragraphs.length
      ? paragraphs.map(p => p.textContent.trim()).filter(Boolean).join("\n\n")
      : parsed.body.textContent.trim();
    return text.split("\n").map(line => line ? `> ${line}` : ">").join("\n");
  }

  // The people of some posts as "@user@host ", authors first: each one
  // once, oneself never.  A mention may come without its host, which is
  // then the one of its address.
  function peopleOf(statuses) {
    const names = new Map();
    for (const status of statuses) {
      for (const person of [status.account, ...(status.mentions || [])]) {
        if (!person || isOwnAccount(person)) continue;
        let name = String(person.acct || person.username || "").replace(/^@/, "");
        if (name && !name.includes("@")) {
          try {
            name += `@${new URL(person.url, siteURL).host}`;
          } catch (_) {
            continue;
          }
        }
        const key = name.toLowerCase();
        if (/^[^\s@]+@[^\s@]+$/.test(name) && !names.has(key)) names.set(key, `@${name} `);
      }
    }
    return [...names.values()].join("");
  }

  // A reply, or with Quote -- for a post anyone may repost -- a new post
  // that quotes status: its text comes in as "> " lines to write under,
  // and it goes to the author's followers only.
  function replyForm(status, onPosted) {
    const form = node("form", "ui form xeno-reply-form");
    const field = node("div", "field");
    const textarea = document.createElement("textarea");
    textarea.required = true;
    textarea.placeholder = `Reply to @${status.account.acct}`;
    field.append(textarea);

    const options = node("details", "xeno-reply-options");
    options.append(node("summary", "", "Reply options"));
    const optionBody = node("div", "xeno-reply-options-body");
    const format = contentFormatField();
    const attachments = attachmentPicker(textarea);
    optionBody.append(format.element, attachments.element);
    options.append(optionBody);

    const actions = node("div", "actions");
    const cancel = node("button", "ui basic button", "Cancel");
    cancel.type = "button";
    const quote = node("button", "ui basic button", "Quote");
    quote.type = "button";
    quote.title = "A new post quoting this one, to your followers only";
    const submit = node("button", "ui black button", "Reply");
    submit.type = "submit";
    actions.append(cancel);
    if (["public", "unlisted"].includes(status.visibility)) actions.append(quote);
    actions.append(submit);
    form.append(field, options, actions);

    // The reply names the people of the conversation, in the text, where
    // they can be taken out: those of the post at once, then those of the
    // posts above it, unless the names were changed in the meantime.  Being
    // named lets one read a post, so a reply to a post that is not public
    // names the people of that post only.
    let quoting = false;
    let people = peopleOf([status]);
    textarea.value = people;
    if (["public", "unlisted"].includes(status.visibility)) {
      api(`/api/v1/statuses/${encodeURIComponent(status.id)}/context`)
        .then(thread => {
          if (quoting || !textarea.value.startsWith(people)) return;
          const everyone = peopleOf([status, ...(thread.ancestors || [])]);
          const { selectionStart, selectionEnd } = textarea;
          const added = everyone.length - people.length;
          textarea.value = everyone + textarea.value.slice(people.length);
          textarea.setSelectionRange(selectionStart + added, selectionEnd + added);
          people = everyone;
        })
        .catch(() => {}); // The people of the post are there already.
    }

    quote.addEventListener("click", () => {
      quoting = true;
      if (textarea.value.startsWith(people)) {
        textarea.value = textarea.value.slice(people.length);
      }
      quote.remove();
      submit.textContent = "Quote";
      format.select.value = "text/markdown";
      textarea.placeholder = `Quote @${status.account.acct}, to your followers`;
      const written = textarea.value.trim();
      textarea.value = `${quotedLines(status)}\n\n${written}`;
      textarea.focus();
      textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    });

    cancel.addEventListener("click", () => form.remove());
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const content = textarea.value.trim();
      const empty = !content || (!quoting && content === people.trim());
      if (empty && !attachments.count()) {
        textarea.focus();
        return;
      }

    await perform(submit, async () => {
      const mediaIds = await attachments.upload();
      const created = await api("/api/v1/statuses", {
        method: "POST",
        body: JSON.stringify(quoting
          ? {
              status: content,
              quoted_status_id: status.id,
              visibility: "private",
              content_type: format.select.value,
              media_ids: mediaIds
            }
          : {
              status: content,
              in_reply_to_id: status.id,
              visibility: status.visibility || "public",
              content_type: format.select.value,
              media_ids: mediaIds
            })
      });
      attachments.reset();
        form.remove();
        toast(quoting ? "Quote posted" : "Reply posted");
        if (onPosted && !quoting) onPosted(created);
      });
    });

    window.setTimeout(() => {
      textarea.focus();
      textarea.setSelectionRange(textarea.value.length, textarea.value.length);
    }, 0);
    return form;
  }

  function mediaBlock(attachments, sensitive = false) {
    if (!Array.isArray(attachments) || attachments.length === 0) return null;
    const media = node("div", "xeno-media");

    for (const attachment of attachments) {
      const url = safeURL(attachment.url || attachment.preview_url);
      if (!url) continue;

      let item;
      if (attachment.type === "video" || attachment.type === "gifv") {
        item = document.createElement("video");
        item.controls = true;
        item.preload = "metadata";
      } else if (attachment.type === "audio") {
        item = document.createElement("audio");
        item.controls = true;
        item.preload = "metadata";
      } else {
        item = document.createElement("img");
        item.loading = "lazy";
        item.alt = attachment.description || "";
      }
      item.src = url;
      if (item instanceof HTMLImageElement) {
        // A link to the file, as on the public pages: viewer.js opens it.
        const link = document.createElement("a");
        link.href = url;
        link.append(item);
        item = link;
      }
      media.append(item);
    }

    if (!media.childElementCount) return null;
    if (!sensitive) return media;

    const disclosure = node("details", "xeno-sensitive-media");
    disclosure.append(
      node("summary", "", "Sensitive media"),
      media
    );
    return disclosure;
  }

  // Chooses the photos of a post for the gallery, or takes them out; null
  // when it has none.  The same post can be on the page more than once: the
  // buttons tell each other through the document.
  function galleryButton(status) {
    const photos = (status.media_attachments || [])
      .filter(attachment => attachment.type === "image").length;
    if (!photos) return null;
    const button = node("button", "ui basic compact button xeno-gallery-toggle");
    button.type = "button";
    let chosen;
    function show(value) {
      chosen = value;
      button.replaceChildren(
        icon(chosen ? "image" : "image outline"),
        document.createTextNode(chosen ? "Remove from gallery" : "Add to gallery")
      );
      button.classList.toggle("active", chosen);
    }
    show(Boolean(status.in_gallery));
    button.addEventListener("click", () => perform(button, async () => {
      const answer = await api(
        `/api/v1/dasyure/gallery/${chosen ? "remove" : "add"}`,
        { method: "POST", body: JSON.stringify({ id: status.id }) }
      );
      document.dispatchEvent(new CustomEvent("xeno:gallery", {
        detail: { id: status.id, inGallery: answer.in_gallery }
      }));
    }));
    document.addEventListener("xeno:gallery", function changed(event) {
      if (!button.isConnected) {
        document.removeEventListener("xeno:gallery", changed);
      } else if (event.detail.id === status.id) {
        status.in_gallery = event.detail.inGallery;
        show(status.in_gallery);
      }
    });
    return button;
  }

  function reactionBlock(reactions, status = null) {
    if (!Array.isArray(reactions) || reactions.length === 0) return null;
    const list = node("div", "xeno-reactions");
    for (const reaction of reactions) {
      const item = node(
        reaction.me && status ? "button" : "span",
        `xeno-reaction${reaction.me ? " active" : ""}`
      );
      // Custom emoji reactions carry the image URL; unicode ones only a name.
      const image = reaction.static_url || reaction.url;
      if (image) {
        const img = document.createElement("img");
        img.src = image;
        img.alt = reaction.name || "";
        img.title = reaction.name || "";
        img.className = "xeno-emoji";
        item.append(img);
      } else {
        item.append(document.createTextNode(reaction.name || ""));
      }
      if (reaction.count) {
        item.append(document.createTextNode(` ${reaction.count}`));
      }
      if (item instanceof HTMLButtonElement) {
        item.type = "button";
        item.title = "Remove reaction";
        item.addEventListener("click", () => perform(item, async () => {
          const updated = await api(
            `/api/v1/statuses/${encodeURIComponent(status.id)}/unreact/`
              + encodeURIComponent(reaction.name),
            { method: "POST", body: "{}" }
          );
          status.reactions = updated.reactions || [];
          list.replaceWith(reactionBlock(status.reactions, status) || node("span"));
        }));
      }
      list.append(item);
    }
    return list;
  }

  function pollBlock(poll) {
    if (!poll || !Array.isArray(poll.options)) return null;
    const form = node("form", "xeno-poll");
    const options = node("div", "grouped fields");
    const inputType = poll.multiple ? "checkbox" : "radio";

    poll.options.forEach((option, index) => {
      const field = node("label", "xeno-poll-option");
      const input = document.createElement("input");
      input.type = inputType;
      input.name = "poll-choice";
      input.value = String(index);
      input.disabled = poll.expired || poll.voted;
      const votes = Number(option.votes_count || 0);
      const percent = poll.votes_count
        ? Math.round((votes / Number(poll.votes_count)) * 100)
        : 0;
      field.append(
        input,
        node("span", "xeno-poll-title", option.title || ""),
        node("span", "xeno-poll-votes", `${percent}% (${votes})`)
      );
      options.append(field);
    });
    form.append(options);

    const footer = node(
      "div",
      "xeno-poll-footer",
      `${poll.votes_count || 0} votes`
    );
    if (poll.expires_at) {
      footer.append(
        document.createTextNode(
          poll.expired
            ? ` · Closed ${formatDate(poll.expires_at)}`
            : ` · Closes ${formatDate(poll.expires_at)}`
        )
      );
    }
    form.append(footer);

    if (!poll.expired && !poll.voted) {
      const vote = node("button", "ui basic compact button", "Vote");
      vote.type = "submit";
      form.append(vote);
      form.addEventListener("submit", async event => {
        event.preventDefault();
        const choices = [...form.querySelectorAll("input:checked")]
          .map(input => Number(input.value));
        if (!choices.length) return;
        await perform(vote, async () => {
          const updated = await api(
            `/api/v1/polls/${encodeURIComponent(poll.id)}/votes`,
            {
              method: "POST",
              body: JSON.stringify({ choices })
            }
          );
          form.replaceWith(pollBlock(updated));
          toast("Vote recorded");
        });
      });
    }

    return form;
  }

  function inlineTextForm(className, value, submitLabel, onSubmit) {
    const form = node("form", `ui form ${className}`);
    const field = node("div", "field");
    const textarea = document.createElement("textarea");
    textarea.required = true;
    textarea.value = value || "";
    field.append(textarea);
    const controls = node("div", "xeno-inline-controls");
    const cancel = node("button", "ui basic button", "Cancel");
    cancel.type = "button";
    const submit = node("button", "ui black button", submitLabel);
    submit.type = "submit";
    controls.append(cancel, submit);
    form.append(field, controls);
    cancel.addEventListener("click", () => form.remove());
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const text = textarea.value.trim();
      if (!text) return;
      await perform(submit, () => onSubmit(text, form));
    });
    window.setTimeout(() => textarea.focus(), 0);
    return form;
  }

  function reactionForm(status) {
    const form = node("form", "ui form xeno-reaction-form");
    const field = node("div", "xeno-emoji-picker-field");
    const input = document.createElement("input");
    input.required = true;
    input.placeholder = ":emoji:";
    input.setAttribute("aria-label", "Emoji reaction");
    input.autocomplete = "off";
    field.append(input, emojiPicker(input));
    const submit = node("button", "ui basic compact button", "React");
    submit.type = "submit";
    form.append(field, submit);
    form.addEventListener("submit", async event => {
      event.preventDefault();
      const emoji = input.value.trim();
      if (!emoji) return;
      await perform(submit, async () => {
        const updated = await api(
          `/api/v1/statuses/${encodeURIComponent(status.id)}/react/`
            + encodeURIComponent(emoji),
          { method: "POST", body: "{}" }
        );
        status.reactions = updated.reactions || status.reactions;
        form.replaceWith(reactionBlock(status.reactions, status) || node("span"));
        toast("Reaction sent");
      });
    });
    return form;
  }

  // The communities a post is tied to, as the server lists them (at most
// three): two are named, a third only adds "...".
function viaCommunities(status) {
  const groups = Array.isArray(status.instance_community) ? status.instance_community : [];
  if (groups.length === 0) return "";
  return ` via ${groups.slice(0, 2).join(",")}${groups.length > 2 ? "..." : ""}`;
}

// The paragraph a quoting post carries for software that shows no
// quotes ("RE: link").  Dropped only when the quote itself is shown.
function withoutQuoteInline(html) {
  const parsed = new DOMParser().parseFromString(html || "", "text/html");
  for (const element of [...parsed.body.querySelectorAll(".quote-inline")]) {
    element.remove();
  }
  return parsed.body.innerHTML;
}

// The quoted post, as the server took it when the status was built:
// author, text, the first image.  It opens like any other post.
function quoteBlock(quote) {
  const quoted = quote && quote.quoted_status;
  if (!quoted || !quoted.account) return null;
  // A div, not a link: the quoted text has links of its own, and a
  // link inside a link is not HTML.
  const box = node("div", "xeno-quote");
  box.addEventListener("click", event => {
    if (event.target.closest("a")) return;
    window.location.href = statusHref(quoted);
  });
  const header = node("div", "xeno-quote-header");
  header.append(
    accountAvatar(quoted.account),
    emojiNode(
      "span",
      "xeno-display-name",
      quoted.account.display_name || quoted.account.username || quoted.account.acct,
      quoted.account.emojis
    ),
    node("span", "xeno-acct", `@${quoted.account.acct}`)
  );
  box.append(header);
  const text = node("div", "xeno-quote-content");
  if (quoted.spoiler_text) {
    text.append(emojiNode("span", "", quoted.spoiler_text, quoted.emojis));
  } else {
    text.append(linkHashtags(contentWithEmojis(quoted.content, quoted.emojis), quoted.tags));
  }
  box.append(text);
  const image = (quoted.media_attachments || []).find(item => item.type === "image");
  const src = image ? safeURL(image.preview_url || image.url) : "";
  if (src && !quoted.sensitive) {
    const thumb = node("img", "xeno-quote-image");
    thumb.alt = image.description || "";
    thumb.loading = "lazy";
    thumb.src = src;
    box.append(thumb);
  }
  return box;
}

// Why a quoted post is not shown.  Its link stays in the text.
const quoteStateWords = {
  pending: "The quoted post appears here once its author agrees.",
  rejected: "The author of the quoted post did not agree to this quote.",
  revoked: "The author of the quoted post withdrew it from this quote."
};

function quoteNote(quote) {
  const words = quote && quoteStateWords[quote.state];
  return words ? node("p", "xeno-quote-note", words) : null;
}

const deliveryWords = [
  ["sent", "sent to"],
  ["rate", "waiting in rate"],
  ["tarpit", "in tarpit"],
  ["retry", "retrying"],
  ["sending", "sending"],
  ["failed", "failed"]
];

// One check mark, coloured by where the copies of the post went to the
// remote inboxes; the counts are in its title.  Asked when the post is
// drawn, then once a day while a copy still waits; a post with no
// remote copies has none and shows nothing.
// The marks of a page are asked at most two at a time: all at once, the
// server's window for one user's requests turned part of them away and
// those posts stayed without their mark.
const deliveryQueue = { running: 0, waiting: [] };

function deliveryAsk(task) {
  return new Promise((resolve, reject) => {
    deliveryQueue.waiting.push({ task, resolve, reject });
    deliveryNext();
  });
}

function deliveryNext() {
  if (deliveryQueue.running >= 2 || deliveryQueue.waiting.length === 0) return;
  const { task, resolve, reject } = deliveryQueue.waiting.shift();
  deliveryQueue.running += 1;
  task().then(resolve, reject).finally(() => {
    deliveryQueue.running -= 1;
    deliveryNext();
  });
}

function deliveryMark(statusId) {
  const mark = node("span", "xeno-receipt", "\u2714\uFE0E");
  mark.hidden = true;
  const ask = async () => {
    if (!mark.isConnected && mark.dataset.asked) return;
    mark.dataset.asked = "1";
    let counts;
    try {
      counts = await deliveryAsk(() =>
        api(`/api/v1/statuses/${encodeURIComponent(statusId)}/deliveries`));
    } catch (_) {
      return;
    }
    if (!counts || !counts.colour) return;
    mark.className = `xeno-receipt xeno-receipt-${counts.colour}`;
    mark.title = deliveryWords
      .filter(([key]) => counts[key] > 0)
      .map(([key, words]) => `${words} ${counts[key]}`)
      .join(", ");
    const reachable = deliveryWords.reduce((n, [key]) => n + (counts[key] || 0), 0)
      - (counts.failed || 0);
    if (reachable > 0 && counts.sent + counts.failed > 0) {
      mark.title += ` (${Math.floor((100 * counts.sent) / reachable)}%)`;
    }
    mark.hidden = false;
    if (counts.sending + counts.rate + counts.tarpit + counts.retry > 0) {
      window.setTimeout(ask, 86400000);
    }
  };
  ask();
  return mark;
}

function renderStatus(inputStatus, depth = 0) {
    const boostedBy = inputStatus.reblog ? inputStatus.account : null;
    const status = inputStatus.reblog || inputStatus;
    const privateState = status.instance_state || "";
    const article = node(
      "article",
      `xeno-status xeno-depth-${Math.min(depth, 2)}`
    );
    article.dataset.statusId = status.id;

    if (boostedBy) {
      const boostLabel = node("div", "xeno-boost-label");
      boostLabel.append(
        emojiFragment(
          boostedBy.display_name || boostedBy.acct,
          boostedBy.emojis
        ),
        document.createTextNode(" reposted")
      );
      article.append(boostLabel);
    }

    const header = node("header", "xeno-status-header");
    const authorLink = node("a", "xeno-author");
    authorLink.href = profileHref(status.account);
    authorLink.append(accountAvatar(status.account));

    const identity = node("a", "xeno-author");
    identity.href = profileHref(status.account);
    identity.append(
      emojiNode(
        "span",
        "xeno-display-name",
        status.account.display_name || status.account.username || status.account.acct,
        status.account.emojis
      ),
      node("span", "xeno-acct", `@${status.account.acct}${viaCommunities(status)}`)
    );

    const time = node("a", "xeno-time", formatDate(status.created_at));
    time.href = statusHref(status);
    time.title = status.created_at || "";
    const when = node("span", "xeno-when");
    // A post or a boost of one's own carries the mark of its deliveries,
    // asked under the id it is shown with: the boost's own for a boost.
    const sentByMe = boostedBy ? isOwnAccount(boostedBy) : isOwnAccount(status.account);
    if (sentByMe) when.append(deliveryMark(inputStatus.id));
    when.append(time);
    header.append(authorLink, identity, when);
    article.append(header);

    const quoted = quoteBlock(status.quote) || quoteNote(status.quote);
    const quotedPost = status.quote && status.quote.quoted_status;
    if (
      quotedPost
      && isOwnAccount(quotedPost.account)
      && !isOwnAccount(status.account)
    ) {
      const withdraw = node("button", "ui basic button xeno-quote-withdraw",
        "Withdraw my post from this quote");
      withdraw.type = "button";
      withdraw.addEventListener("click", event => {
        event.stopPropagation();
        if (!window.confirm(
          "Withdraw your post from this quote? It cannot be given back."
        )) return;
        perform(withdraw, async () => {
          const updated = await api(
            `/api/v1/statuses/${encodeURIComponent(quotedPost.id)}/quotes/`
              + `${encodeURIComponent(status.id)}/revoke`,
            { method: "POST", body: "{}" }
          );
          status.quote = updated.quote;
          quoted.replaceWith(quoteNote(updated.quote) || "");
          toast("Withdrawn");
        });
      });
      quoted.append(withdraw);
    }
    const text = quotedPost ? withoutQuoteInline(status.content) : status.content;
    const content = node("div", "xeno-content");
    if (status.spoiler_text) {
      const details = document.createElement("details");
      const summary = emojiNode("summary", "", status.spoiler_text, status.emojis);
      const body = node("div");
      body.append(linkHashtags(contentWithEmojis(text, status.emojis), status.tags));
      if (quoted) body.append(quoted);
      details.append(summary, body);
      content.append(details);
    } else {
      content.append(linkHashtags(contentWithEmojis(text, status.emojis), status.tags));
      if (quoted) content.append(quoted);
    }
    article.append(content);

    const media = mediaBlock(status.media_attachments, status.sensitive);
    if (media) article.append(media);
    const gallery = privateState ? null : galleryButton(status);
    if (gallery) article.append(gallery);
    const poll = pollBlock(status.poll);
    if (poll) article.append(poll);
    const reactions = reactionBlock(status.reactions, status);
    if (reactions) article.append(reactions);

    const actions = node("div", "xeno-actions");
    const like = actionButton(
      status.favourited ? "star" : "star outline",
      status.favourites_count ? String(status.favourites_count) : "Like",
      status.favourited ? "Unlike" : "Like"
    );
    like.classList.toggle("active", Boolean(status.favourited));

    const reply = actionButton(
      "reply",
      status.replies_count ? String(status.replies_count) : "Reply",
      "Reply"
    );
    reply.disabled = !hasText(status.content);

    const repost = actionButton(
      "retweet",
      status.reblogs_count ? String(status.reblogs_count) : "Repost",
      status.reblogged ? "Undo repost" : "Repost"
    );
    repost.classList.toggle("active", Boolean(status.reblogged));
    repost.disabled = !["public", "unlisted"].includes(status.visibility);

    const hate = actionButton(
      "",
      status.dislikes_count ? String(status.dislikes_count) : "Hate",
      status.disliked ? "Undo hate" : "Hate"
    );
    hate.firstChild.replaceWith(hateSign());
    hate.classList.toggle("active", Boolean(status.disliked));

    const bookmark = actionButton(
      status.bookmarked ? "bookmark" : "bookmark outline",
      "Save",
      status.bookmarked ? "Remove from saved" : "Save"
    );
    bookmark.classList.toggle("active", Boolean(status.bookmarked));

    const more = node("details", "xeno-status-more");
    const moreSummary = node("summary", "ui basic compact button");
    moreSummary.title = "More actions";
    moreSummary.setAttribute("aria-label", "More actions");
    moreSummary.append(icon("ellipsis horizontal"));
    const moreMenu = node("div", "xeno-status-menu");
    const react = node("button", "", "Emoji reaction");
    react.type = "button";
    if (!privateState) moreMenu.append(react);
    if (!privateState) moreMenu.append(bookmark);
    // The post where it was written, to pass on; one not for everybody
    // would open to nobody else.
    const original = safeURL(status.url || status.uri);
    if (
      !privateState && original
      && ["public", "unlisted"].includes(status.visibility)
    ) {
      const copy = node("button", "", "Copy link");
      copy.type = "button";
      copy.addEventListener("click", async () => {
        more.removeAttribute("open");
        try {
          await navigator.clipboard.writeText(original);
          toast("Link copied");
        } catch (_) {
          toast(`Unable to copy: ${original}`, true);
        }
      });
      moreMenu.append(copy);
    }
    const hide = node(
      "button",
      "",
      privateState ? "Discard" : "Hide"
    );
    hide.type = "button";
    moreMenu.append(hide);

    const own = isOwnAccount(status.account);
    let pin;
    let edit;
    let remove;
    let publish;
    let report;
    let erase;
    if (own) {
      if (!privateState) {
        pin = node("button", "", status.pinned ? "Unpin" : "Pin");
        pin.type = "button";
        moreMenu.append(pin);
      }
      edit = node("button", "", "Edit");
      edit.type = "button";
      if (privateState === "draft") {
        publish = node("button", "", "Publish");
        publish.type = "button";
        moreMenu.append(publish);
      }
      remove = node("button", "xeno-danger", "Delete");
      remove.type = "button";
      moreMenu.append(edit, remove);
    } else if (!privateState) {
      report = node("button", "", "Report");
      report.type = "button";
      moreMenu.append(report);
      // The administrator alone, and only on a post from elsewhere: a
      // post of this server is deleted by its author.
      if (canLimit && !isLocalURL(status.uri)) {
        erase = node("button", "xeno-danger", "Delete from the server");
        erase.type = "button";
        moreMenu.append(erase);
      }
    }
    more.append(moreSummary, moreMenu);
    actions.append(like, reply, repost, hate, more);
    article.append(actions);

    if (privateState) {
      like.disabled = true;
      reply.disabled = true;
      repost.disabled = true;
      hate.disabled = true;
      bookmark.disabled = true;
    }

    like.addEventListener("click", () => perform(like, async () => {
      const operation = status.favourited ? "unfavourite" : "favourite";
      const updated = await api(
        `/api/v1/statuses/${encodeURIComponent(status.id)}/${operation}`,
        { method: "POST", body: "{}" }
      );
      status.favourited = updated.favourited;
      status.favourites_count = updated.favourites_count;
      like.classList.toggle("active", Boolean(status.favourited));
      like.title = status.favourited ? "Unlike" : "Like";
      like.replaceChildren(
        icon(status.favourited ? "star" : "star outline"),
        document.createTextNode(
          status.favourites_count ? String(status.favourites_count) : "Like"
        )
      );
    }));

    reply.addEventListener("click", () => {
      article.querySelector(".xeno-reply-form")?.remove();
      article.append(replyForm(status, created => {
        article.append(renderStatus(created, Math.min(depth + 1, 2), false));
      }));
    });

    repost.addEventListener("click", () => perform(repost, async () => {
      const operation = status.reblogged ? "unreblog" : "reblog";
      const updated = await api(
        `/api/v1/statuses/${encodeURIComponent(status.id)}/${operation}`,
        { method: "POST", body: "{}" }
      );
      status.reblogged = updated.reblogged;
      status.reblogs_count = updated.reblogs_count;
      repost.classList.toggle("active", Boolean(status.reblogged));
      repost.title = status.reblogged ? "Undo repost" : "Repost";
      repost.replaceChildren(
        icon("retweet"),
        document.createTextNode(
          status.reblogs_count ? String(status.reblogs_count) : "Repost"
        )
      );
    }));

    bookmark.addEventListener("click", () => perform(bookmark, async () => {
      const operation = status.bookmarked ? "unbookmark" : "bookmark";
      const updated = await api(
        `/api/v1/statuses/${encodeURIComponent(status.id)}/${operation}`,
        { method: "POST", body: "{}" }
      );
      status.bookmarked = updated.bookmarked;
      bookmark.classList.toggle("active", Boolean(status.bookmarked));
      bookmark.title = status.bookmarked ? "Remove from saved" : "Save";
      bookmark.replaceChildren(
        icon(status.bookmarked ? "bookmark" : "bookmark outline"),
        document.createTextNode("Save")
      );
    }));

    hate.addEventListener("click", () => perform(hate, async () => {
      const operation = status.disliked ? "undislike" : "dislike";
      const updated = await api(
        `/api/v1/statuses/${encodeURIComponent(status.id)}/${operation}`,
        { method: "POST", body: "{}" }
      );
      status.disliked = updated.disliked;
      status.dislikes_count = updated.dislikes_count;
      hate.classList.toggle("active", Boolean(status.disliked));
      hate.title = status.disliked ? "Undo hate" : "Hate";
      hate.replaceChildren(
        hateSign(),
        document.createTextNode(
          status.dislikes_count ? String(status.dislikes_count) : "Hate"
        )
      );
    }));

    if (!privateState) {
      react.addEventListener("click", () => {
        more.removeAttribute("open");
        article.querySelector(".xeno-reaction-form")?.remove();
        article.append(reactionForm(status));
      });
    }

    hide.addEventListener("click", async () => {
      more.removeAttribute("open");
      const question = privateState
        ? "Discard this saved post?"
        : "Hide this post and its replies?";
      if (!window.confirm(question)) return;
      await perform(hide, async () => {
        await api("/api/v1/dasyure/hide", {
          method: "POST",
          body: JSON.stringify({ id: status.id })
        });
        article.remove();
        toast(privateState ? "Saved post discarded" : "Post hidden");
      });
    });

    if (pin) {
      pin.addEventListener("click", () => perform(pin, async () => {
        const operation = status.pinned ? "unpin" : "pin";
        const updated = await api(
          `/api/v1/statuses/${encodeURIComponent(status.id)}/${operation}`,
          { method: "POST", body: "{}" }
        );
        status.pinned = updated.pinned;
        pin.textContent = status.pinned ? "Unpin" : "Pin";
        more.removeAttribute("open");
      }));
    }

    if (edit) {
      edit.addEventListener("click", async () => {
        more.removeAttribute("open");
        article.querySelector(".xeno-edit-form")?.remove();
        try {
          const source = await api(
            `/api/v1/statuses/${encodeURIComponent(status.id)}/source`
          );
          article.append(inlineTextForm(
            "xeno-edit-form",
            source.text || status.text || "",
            "Save",
            async (text, form) => {
              const updated = await api(
                `/api/v1/statuses/${encodeURIComponent(status.id)}`,
                {
                  method: "PUT",
                  body: JSON.stringify({ status: text })
                }
              );
              Object.assign(status, updated);
              const replacement = renderStatus(status, depth);
              article.replaceWith(replacement);
              toast("Post updated");
              form.remove();
            }
          ));
        } catch (error) {
          toast(error.message || String(error), true);
        }
      });
    }

    if (publish) {
      publish.addEventListener("click", () => perform(publish, async () => {
        const updated = await api("/api/v1/dasyure/publish-draft", {
          method: "POST",
          body: JSON.stringify({ id: status.id })
        });
        article.remove();
        toast(
          updated.instance_state === "scheduled"
            ? "Draft scheduled"
            : "Draft published"
        );
      }));
    }

    if (remove) {
      remove.addEventListener("click", async () => {
        more.removeAttribute("open");
        if (!window.confirm("Delete this post?")) return;
        await perform(remove, async () => {
          if (privateState) {
            await api("/api/v1/dasyure/hide", {
              method: "POST",
              body: JSON.stringify({ id: status.id })
            });
          } else {
            await api(`/api/v1/statuses/${encodeURIComponent(status.id)}`, {
              method: "DELETE"
            });
          }
          article.remove();
          toast(privateState ? "Saved post discarded" : "Post deleted");
        });
      });
    }

    if (erase) {
      erase.addEventListener("click", async () => {
        more.removeAttribute("open");
        if (!window.confirm(
          "Delete this post from this server? Nothing of it stays on the disk "
          + "and it cannot come back. Other servers are not told."
        )) return;
        await perform(erase, async () => {
          await api("/api/v1/dasyure/erase", {
            method: "POST",
            body: JSON.stringify({ id: status.id, uri: status.uri })
          });
          article.remove();
          toast("Post deleted from the server");
        });
      });
    }

    if (report) {
      report.addEventListener("click", async () => {
        more.removeAttribute("open");
        if (!window.confirm("Report this post to the admin?")) return;
        await perform(report, async () => {
          await api("/api/v1/reports", {
            method: "POST",
            body: JSON.stringify({
              account_id: status.account.id,
              "status_ids[]": [status.id]
            })
          });
          toast("Report sent");
        });
      });
    }

    // A post the server marked with a warn filter (one by an account the
    // reader blocked, in the federated timeline) is shown covered.
    const warned = (inputStatus.filtered || []).find(
      (one) => one && one.filter && one.filter.filter_action === "warn"
    );
    if (warned) {
      const cover = node("details", "xeno-filtered");
      cover.dataset.statusId = status.id;
      const summary = node(
        "summary",
        "",
        `${warned.filter.title || "Filtered"}: @${status.account.acct}`
      );
      cover.append(summary, article);
      return cover;
    }

    return article;
  }

  function appendReplyTree(
    container,
    statuses,
    parentId,
    depth,
    visited = new Set()
  ) {
    for (const status of statuses.filter(item => item.in_reply_to_id === parentId)) {
      if (visited.has(status.id)) continue;
      visited.add(status.id);
      container.append(renderStatus(status, Math.min(depth, 2)));
      appendReplyTree(
        container,
        statuses,
        status.id,
        depth + 1,
        visited
      );
    }
  }

  function statusThreadId(status) {
    return (status?.reblog || status)?.id || "";
  }

  function statusParentId(status) {
    return (status?.reblog || status)?.in_reply_to_id || "";
  }

  function appendTimelineStatuses(container, statuses) {
    const knownIds = new Set(statuses.map(statusThreadId).filter(Boolean));
    const children = new Map();
    const roots = [];

    for (const status of statuses) {
      const parentId = statusParentId(status);
      if (parentId && knownIds.has(parentId)) {
        const childList = children.get(parentId) || [];
        childList.push(status);
        children.set(parentId, childList);
      } else {
        roots.push(status);
      }
    }

    const visited = new Set();

    function appendBranch(status, depth) {
      const id = statusThreadId(status);
      if (!id || visited.has(id)) return;
      visited.add(id);
      container.append(renderStatus(status, Math.min(depth, 2)));
      for (const child of children.get(id) || []) {
        appendBranch(child, depth + 1);
      }
    }

    for (const status of roots) appendBranch(status, 0);
    for (const status of statuses) appendBranch(status, 0);
  }

  // text: what the box starts with, and starts with again once posted.
  function composeBox({ text = "" } = {}) {
    const segment = node("section", "ui segment xeno-compose");
    const form = node("form", "ui form");
    const field = node("div", "field");
    const textarea = document.createElement("textarea");
    textarea.placeholder = "What's on your mind?";
    textarea.defaultValue = text;
    field.append(textarea);

    // A page elsewhere sent the user here to share something (/share):
    // the text waits in the box, and nothing goes out until Post.  The
    // link may name the post this answers, and where to go once posted
    // or cancelled; /leave shows that address before going there.
    const sharedParams = new URLSearchParams(window.location.search);
    const shared = sharedParams.get("share");
    const leaveTo = target =>
      target ? `/leave?${new URLSearchParams({ to: target })}` : "";
    const sharedDone = shared === null ? "" : leaveTo(sharedParams.get("on-success"));
    const sharedCancel = shared === null ? "" : leaveTo(sharedParams.get("on-cancel"));
    const sharedReply = shared === null ? "" : sharedParams.get("inReplyTo") || "";
    let replyId = "";
    if (shared !== null) {
      textarea.value = shared;
      history.replaceState(null, "", window.location.pathname);
    }
    if (sharedReply) {
      const query = new URLSearchParams({ q: sharedReply, type: "statuses", resolve: "true" });
      api(`/api/v2/search?${query}`)
        .then(found => {
          replyId = found.statuses?.[0]?.id || "";
          if (replyId) {
            textarea.placeholder = `Reply to ${found.statuses[0].account.acct}`;
          } else {
            toast("The post this answers could not be found", true);
          }
        })
        .catch(() => toast("The post this answers could not be found", true));
    }

    const options = node("details", "xeno-compose-options");
    options.append(node("summary", "", "Post options"));
    const optionBody = node("div", "xeno-compose-options-body");

    const warningField = node("div", "field");
    const warning = document.createElement("input");
    warning.placeholder = "Content warning";
    warning.setAttribute("aria-label", "Content warning");
    warningField.append(warning);

    const format = contentFormatField();
    const group = groupField();
    const attachments = attachmentPicker(textarea);

    const remoteMediaDetails = node("details", "xeno-compose-remote-media");
    remoteMediaDetails.append(node("summary", "", "Remote media URLs"));
    const remoteMediaRows = node("div", "xeno-remote-media-rows");
    for (let index = 0; index < 4; index += 1) {
      const row = node("div", "two fields");
      const urlField = node("div", "field");
      const url = document.createElement("input");
      url.type = "url";
      url.placeholder = `Remote media URL ${index + 1}`;
      url.dataset.remoteMediaUrl = String(index);
      url.setAttribute("aria-label", `Remote media URL ${index + 1}`);
      urlField.append(url);
      const descriptionField = node("div", "field");
      const description = document.createElement("input");
      description.placeholder = "Alt text";
      description.dataset.remoteMediaDescription = String(index);
      description.setAttribute("aria-label", `Remote media alt text ${index + 1}`);
      descriptionField.append(description);
      row.append(urlField, descriptionField);
      remoteMediaRows.append(row);
    }
    remoteMediaDetails.append(remoteMediaRows);

    const pollDetails = node("details", "xeno-compose-poll");
    pollDetails.append(node("summary", "", "Poll"));
    const pollOptions = node("div", "xeno-poll-options");
    for (let index = 0; index < 4; index += 1) {
      const input = document.createElement("input");
      input.placeholder = `Option ${index + 1}`;
      input.setAttribute("aria-label", `Poll option ${index + 1}`);
      pollOptions.append(input);
    }
    const pollSettings = node("div", "two fields");
    const pollExpiryField = node("div", "field");
    const pollExpiry = document.createElement("select");
    for (const [seconds, label] of [
      ["300", "5 minutes"],
      ["3600", "1 hour"],
      ["86400", "1 day"],
      ["604800", "1 week"]
    ]) {
      const option = document.createElement("option");
      option.value = seconds;
      option.textContent = label;
      pollExpiry.append(option);
    }
    pollExpiryField.append(pollExpiry);
    const multipleField = node("label", "field xeno-checkbox");
    const multiple = document.createElement("input");
    multiple.type = "checkbox";
    multipleField.append(multiple, document.createTextNode(" Multiple choices"));
    pollSettings.append(pollExpiryField, multipleField);
    pollDetails.append(pollOptions, pollSettings);

    const extraFields = node("div", "two fields");
    const scheduleField = node("div", "field");
    const schedule = document.createElement("input");
    schedule.type = "datetime-local";
    schedule.setAttribute("aria-label", "Schedule publication");
    scheduleField.append(schedule);
    const languageField = node("div", "field");
    const language = document.createElement("input");
    language.placeholder = "Language (e.g. en)";
    language.setAttribute("aria-label", "Post language");
    languageField.append(language);
    extraFields.append(scheduleField, languageField);
    const draftField = node("label", "field xeno-checkbox");
    const draft = document.createElement("input");
    draft.type = "checkbox";
    draftField.append(draft, document.createTextNode(" Save as draft"));
    optionBody.append(
      warningField,
      format.element,
      group.element,
      attachments.element,
      remoteMediaDetails,
      pollDetails,
      extraFields,
      draftField
    );
    options.append(optionBody);

    const controls = node("div", "two fields xeno-compose-controls");
    const visibilityField = node("div", "field");
    const select = document.createElement("select");
    select.className = "ui dropdown";
    for (const [value, label] of [
      ["public", "Public"],
      ["unlisted", "Unlisted"],
      ["private", "Followers-only"],
      ["direct", "Direct"]
    ]) {
      const option = document.createElement("option");
      option.value = value;
      option.textContent = label;
      select.append(option);
    }
    visibilityField.append(select);
    // A post in a group is public: Lemmy refuses any other.
    const followGroup = () => {
      if (group.select.value) select.value = "public";
      select.disabled = Boolean(group.select.value);
    };
    group.select.addEventListener("change", followGroup);
    const submitField = node("div", "field");
    const submit = node("button", "ui black fluid button", "Post");
    submit.type = "submit";
    submitField.append(submit);
    if (sharedCancel) {
      const cancel = node("a", "ui basic fluid button", "Cancel");
      cancel.href = sharedCancel;
      submitField.append(cancel);
    }
    controls.append(visibilityField, submitField);
    form.append(field, options, controls);
    segment.append(form);

    form.addEventListener("submit", async event => {
      event.preventDefault();
      const content = textarea.value.trim();
      const remoteAttachments = [
        ...remoteMediaRows.querySelectorAll("[data-remote-media-url]")
      ].map(input => {
        const index = input.dataset.remoteMediaUrl;
        return {
          url: input.value.trim(),
          description: remoteMediaRows.querySelector(
            `[data-remote-media-description="${index}"]`
          )?.value.trim() || ""
        };
      }).filter(attachment => attachment.url);
      const selectedPollOptions = [...pollOptions.querySelectorAll("input")]
        .map(input => input.value.trim())
        .filter(Boolean);
      const storeAsDraft = draft.checked;
      if (
        !content
        && !attachments.count()
        && !remoteAttachments.length
        && selectedPollOptions.length < 2
      ) {
        return;
      }
      if (
        (attachments.count() || remoteAttachments.length)
        && selectedPollOptions.length >= 2
      ) {
        toast("Polls and media cannot be combined", true);
        return;
      }
      await perform(submit, async () => {
        const mediaIds = await attachments.upload();

        const scheduledAt = schedule.value
          ? new Date(schedule.value).toISOString()
          : "";
        const payload = {
          status: content,
          content_type: format.select.value,
          visibility: select.value,
          spoiler_text: warning.value.trim(),
          language: language.value.trim(),
          scheduled_at: scheduledAt,
          media_ids: mediaIds,
          dasyure_attachment_urls: remoteAttachments.map(item => item.url),
          dasyure_attachment_descriptions:
            remoteAttachments.map(item => item.description)
        };
        if (replyId) payload.in_reply_to_id = replyId;
        if (storeAsDraft) payload.dasyure_draft = "true";
        if (group.select.value) payload.dasyure_group = group.select.value;
        if (selectedPollOptions.length >= 2) {
          payload["poll[options][]"] = selectedPollOptions;
          payload["poll[expires_in]"] = pollExpiry.value;
          payload["poll[multiple]"] = multiple.checked ? "true" : "false";
        }

        const created = await api("/api/v1/statuses", {
          method: "POST",
          body: JSON.stringify(payload)
        });
        if (sharedDone) {
          window.location.href = sharedDone;
          return;
        }
        replyId = "";
        form.reset();
        format.select.value = "text/markdown";
        followGroup();
        attachments.reset();
        if (!scheduledAt && !storeAsDraft) {
          const feed = document.querySelector(".xeno-feed");
          feed?.querySelector(".xeno-empty")?.remove();
          feed?.prepend(renderStatus(created));
          document.dispatchEvent(new CustomEvent("xeno:posted", { detail: created }));
        }
        toast(
          storeAsDraft
            ? "Draft saved"
            : scheduledAt
              ? "Post scheduled"
              : "Post published"
        );
      });
    });

    return segment;
  }

  // Goes to the box a post is written in, clear of the bar that stays on
  // top.  False when this page has none.
  function goToComposer() {
    const textarea = document.querySelector(".xeno-compose textarea");
    if (!textarea) return false;
    textarea.focus({ preventScroll: true });
    textarea.scrollIntoView({ block: "center" });
    return true;
  }

  // The pencil in the bar.  Where there is no box its link leads to the home
  // page, which finds the fragment and does the same.
  document.addEventListener("click", event => {
    if (event.button !== 0 || event.ctrlKey || event.metaKey
        || event.shiftKey || event.altKey) {
      return;
    }
    if (event.target.closest(".xeno-nav-compose") && goToComposer()) {
      event.preventDefault();
    }
  });

  function moreButton(load) {
    const button = node("button", "ui basic button xeno-more", "More");
    button.type = "button";
    button.addEventListener("click", () => perform(button, load));
    return button;
  }

  // Empties the view and, where posts are written, puts the box on top.
  async function composerArea(withComposer) {
    app.replaceChildren();
    const composerBlock = blockSlot("xeno-composer");
    if (withComposer) {
      // The composer is a block of its own where the page has one; an older
      // shell, or an operator's page, keeps it at the top of the view.
      const composeInto = composerBlock ? measured(composerBlock) : app;
      try {
        const announcements = await api("/api/v1/announcements");
        announcements.forEach(announcement => {
          const box = node("section", "ui message xeno-announcement");
          box.append(cleanHTML(announcement.content || ""));
          composeInto.append(box);
        });
      } catch (_) {
        // Announcements are optional and must not block the timeline.
      }
      composeInto.append(composeBox());
      if (window.location.hash === "#xeno-composer") {
        history.replaceState(null, "", window.location.pathname);
        goToComposer();
      }
    } else if (composerBlock) {
      composerBlock.replaceChildren();
    }
  }

  async function timelineFeed(into, path, pageSize = 20) {
    const feed = node("section", "xeno-feed");
    into.append(feed);

    let nextPage = `${path}?${new URLSearchParams({ limit: String(pageSize) })}`;
    const load = async () => {
      if (!nextPage) return false;
      const page = await api(nextPage, { responseMetadata: true });
      const statuses = page.data;
      nextPage = responseLink(page.response, "next");
      if (!Array.isArray(statuses) || statuses.length === 0) {
        if (!feed.childElementCount && !nextPage) {
          feed.append(emptyState("No posts"));
        }
        return Boolean(nextPage);
      }
      appendTimelineStatuses(feed, statuses);
      return Boolean(nextPage);
    };

    try {
      if (await load()) {
        into.append(moreButton(async () => {
          if (!await load()) into.querySelector(".xeno-more")?.remove();
        }));
      }
    } catch (error) {
      feed.replaceChildren(errorState(error));
    }
  }

  async function timelinePage(path, withComposer, pageSize = 20) {
    await composerArea(withComposer);
    await timelineFeed(app, path, pageSize);
  }

  // The photos the user chose, whole, in rows, by the month they came out.
  // Each is shown from where its author keeps it.
  async function galleryPage() {
    app.replaceChildren();
    const count = node("p", "xeno-gallery-count");
    const months = node("div", "xeno-gallery");
    app.append(node("h1", "ui header xeno-section-title", "Gallery"), count, months);

    const monthName = new Intl.DateTimeFormat("en", { month: "long", year: "numeric" });
    const photos = []; // those on the page, in its order
    let total = 0;
    let nextPage = "/api/v1/dasyure/gallery";
    let viewer = null;

    const authorOf = ({ status: { account } }) =>
      account.display_name || account.username || account.acct;

    function showCount() {
      count.textContent = total === 1 ? "1 photo" : `${total} photos`;
      if (total > 0) return;
      count.remove();
      months.replaceChildren(emptyState(
        'No photos yet. Use "Add to gallery" under the photos of a post.'
      ));
    }

    // The picture, or why it is not there; tried is what to do when it
    // turns out not to load.
    function pictureOf(photo, className) {
      const image = node("img", className);
      image.alt = photo.description || `Photo by ${authorOf(photo)}`;
      image.addEventListener("error", () => {
        if (photo.lost) return;
        photo.lost = true;
        drawTile(photo);
        if (viewer) viewer.changed(photo);
      });
      return image;
    }

    function lostText(photo) {
      const box = node("div", "xeno-gallery-lost-text");
      box.append(node("p", "", "This photo can no longer be loaded."));
      if (photo.description) box.append(node("p", "", photo.description));
      return box;
    }

    // A photo in its row: as wide as its shape asks, never cut.
    function drawTile(photo) {
      const before = photo.tile;
      const tile = node(photo.lost ? "div" : "button", "xeno-gallery-photo");
      const shape = ratio => {
        tile.style.flex = `${ratio} 1 ${Math.round(ratio * 150)}px`;
        tile.style.aspectRatio = String(ratio);
      };
      photo.tile = tile;
      if (photo.lost) {
        tile.classList.add("xeno-gallery-lost");
        tile.tabIndex = -1;
        const text = lostText(photo);
        text.append(node("p", "xeno-gallery-author", authorOf(photo)));
        tile.append(text, galleryButton(photo.status));
      } else {
        tile.type = "button";
        shape(photo.ratio);
        if (photo.covered) {
          tile.append(node("span", "xeno-gallery-covered", "Sensitive media"));
        } else {
          const image = pictureOf(photo, "");
          image.loading = "lazy";
          // What its server said of its size can be missing, or wrong.
          image.addEventListener("load", () => {
            if (!image.naturalWidth || !image.naturalHeight) return;
            photo.ratio = image.naturalWidth / image.naturalHeight;
            shape(photo.ratio);
          });
          image.src = photo.url;
          tile.append(image);
        }
        tile.addEventListener("click", () => {
          if (photo.covered) uncover(photo);
          else openPhoto(photo);
        });
      }
      if (before) {
        const focused = before === document.activeElement;
        before.replaceWith(tile);
        if (focused) tile.focus();
      }
      return tile;
    }

    function uncover(photo) {
      photo.covered = false;
      drawTile(photo);
      if (viewer) viewer.changed(photo);
    }

    function rowFor(published) {
      const name = monthName.format(new Date(published * 1000));
      const last = months.lastElementChild;
      if (last && last.dataset.month === name) return last.lastElementChild;
      const month = node("section", "xeno-gallery-month");
      month.dataset.month = name;
      const row = node("div", "xeno-gallery-row");
      month.append(node("h2", "", name), row);
      months.append(month);
      return row;
    }

    function addItem({ published, status }) {
      const row = rowFor(published);
      for (const attachment of status.media_attachments || []) {
        if (attachment.type !== "image") continue;
        const url = safeURL(attachment.url || attachment.preview_url);
        const { width, height } = attachment.meta?.original || {};
        const photo = {
          status, url, description: attachment.description || "",
          ratio: width > 0 && height > 0 ? width / height : 1,
          covered: Boolean(status.sensitive), lost: !url, tile: null
        };
        photos.push(photo);
        row.append(drawTile(photo));
      }
    }

    // The photo, large, with what its author wrote.
    function openPhoto(first) {
      let current = first;
      const dialog = node("dialog", "xeno-gallery-viewer");
      dialog.setAttribute("aria-label", "Photo");
      dialog.tabIndex = -1;
      const stage = node("div", "xeno-gallery-stage");
      const about = node("div", "xeno-gallery-about");
      about.setAttribute("aria-live", "polite");
      const control = (className, name, sign, act) => {
        const button = node("button", className, sign);
        button.type = "button";
        button.title = name;
        button.setAttribute("aria-label", name);
        button.addEventListener("click", act);
        return button;
      };
      // The photo at a place, from the next page when it is not here yet.
      // False when there is none, or when it could not be had.
      const showAt = async index => {
        const from = current;
        if (index >= photos.length && nextPage) {
          await perform(next, load);
          // Closed, or gone elsewhere, while it came.
          if (!dialog.open || current !== from) return true;
        }
        if (photos[index]) show(photos[index]);
        else if (photos.includes(current)) drawStage();
        return Boolean(photos[index]);
      };
      const step = by => showAt(photos.indexOf(current) + by);
      const previous = control("xeno-gallery-previous", "Previous photo", "\u2039", () => step(-1));
      const next = control("xeno-gallery-next", "Next photo", "\u203a", () => step(1));
      const close = control("xeno-gallery-close", "Close", "\u00d7", () => dialog.close());

      function drawStage() {
        if (current.lost) {
          stage.replaceChildren(lostText(current));
        } else if (current.covered) {
          const cover = node("button", "ui basic button", "Sensitive media");
          cover.type = "button";
          cover.addEventListener("click", () => uncover(current));
          stage.replaceChildren(cover);
        } else {
          const image = pictureOf(current, "xeno-gallery-large");
          image.src = current.url;
          stage.replaceChildren(image);
        }
        const index = photos.indexOf(current);
        previous.disabled = index <= 0;
        next.disabled = index >= photos.length - 1 && !nextPage;
        // The keys go where the focus is, and a button that went, or
        // that is off, has none.
        const focused = document.activeElement;
        if (!dialog.contains(focused) || focused.disabled) dialog.focus();
      }

      function show(photo) {
        current = photo;
        const { status } = photo;
        const line = node("p", "xeno-gallery-line");
        const author = node("a", "xeno-gallery-author");
        author.href = profileHref(status.account);
        author.append(emojiFragment(authorOf(photo), status.account.emojis));
        line.append(author, node("span", "xeno-gallery-date", formatDate(status.created_at)));

        const text = linkHashtags(contentWithEmojis(status.content, status.emojis), status.tags);
        let words = node("div", "xeno-gallery-text");
        words.append(text);
        if (status.spoiler_text) {
          const details = document.createElement("details");
          details.append(emojiNode("summary", "", status.spoiler_text, status.emojis), words);
          words = details;
        }

        const actions = node("div", "xeno-gallery-actions");
        const link = node("a", "ui basic compact button", "Open post");
        link.href = statusHref(status);
        actions.append(link, galleryButton(status));
        about.replaceChildren(line, words, actions);
        drawStage();
      }

      dialog.addEventListener("keydown", event => {
        if (event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
        if (event.key === "ArrowLeft") step(-1);
        else if (event.key === "ArrowRight") step(1);
        else return;
        event.preventDefault();
      });
      dialog.addEventListener("close", () => {
        viewer = null;
        dialog.remove();
        current.tile.focus();
      });
      viewer = {
        changed(photo) {
          if (photo === current) drawStage();
        },
        // Before the photos of a post go from the page.
        leave(leaving) {
          if (!leaving.includes(current)) return () => drawStage();
          const index = photos.indexOf(leaving[0]);
          return async () => {
            if (!await showAt(index)) dialog.close();
          };
        }
      };
      dialog.append(stage, previous, next, close, about);
      document.body.append(dialog);
      dialog.showModal();
      show(first);
    }

    // A post taken out goes with all its photos, wherever it was asked.
    document.addEventListener("xeno:gallery", ({ detail }) => {
      if (detail.inGallery) return;
      const leaving = photos.filter(photo => photo.status.id === detail.id);
      if (!leaving.length) return;
      const then = viewer ? viewer.leave(leaving) : null;
      for (const photo of leaving) {
        photos.splice(photos.indexOf(photo), 1);
        const row = photo.tile.parentElement;
        photo.tile.remove();
        if (!row.childElementCount) row.parentElement.remove();
      }
      total -= leaving.length;
      showCount();
      if (then) then();
    });

    // The next page, asked once whoever asks for it.
    let loading = null;
    const load = () => {
      loading ||= (async () => {
        const page = await api(nextPage, { responseMetadata: true });
        if (page.data.total !== undefined) total = page.data.total;
        nextPage = responseLink(page.response, "next");
        page.data.items.forEach(addItem);
        if (!nextPage) app.querySelector(".xeno-more")?.remove();
      })().finally(() => { loading = null; });
      return loading;
    };
    try {
      await load();
      showCount();
      if (nextPage) app.append(moreButton(load));
    } catch (error) {
      count.remove();
      months.replaceChildren(errorState(error));
    }
  }

  // One discussion: its title, who opened it, and what came of it.
  function forumRow(item) {
    const person = account => emojiFragment(
      account.display_name || account.username || account.acct, account.emojis
    );
    const row = node("article", "xeno-forum-row");
    const body = node("div", "xeno-forum-body");
    const line = node("div", "xeno-forum-line");
    const title = node("a", "xeno-forum-title");
    title.href = statusHref(item);
    title.append(emojiFragment(item.title, item.emojis));
    line.append(title);
    if (item.new_count) {
      line.append(node(
        "span", "xeno-forum-new",
        // The new ones are counted past the replies shown, up to as many.
        `${item.new_count}${item.replies_more && item.new_count >= item.replies_count ? "+" : ""} new`
      ));
    }

    const about = node("div", "xeno-forum-about");
    const opened = node("span");
    opened.append(person(item.account), ` \u00b7 ${formatDate(item.created_at)}`);
    if (item.boosted_by) {
      opened.append(" \u00b7 reposted by ", person(item.boosted_by));
    }
    const count = item.replies_count;
    const answers = node("span", "", count
      ? `${count}${item.replies_more ? "+" : ""} ${count === 1 ? "reply" : "replies"}`
      : "no replies");
    if (item.last_account) {
      answers.append(" \u00b7 ", person(item.last_account), `, ${formatDate(item.last_at)}`);
    }
    about.append(opened, answers);
    body.append(line, about);
    row.append(accountAvatar(item.account), body);
    return row;
  }

  function followTag(name, follow) {
    return api(`/api/v1/tags/${encodeURIComponent(name)}/${follow ? "follow" : "unfollow"}`, {
      method: "POST",
      body: "{}"
    });
  }

  // The sections of the forum: Home, one's own discussions and the hashtags
  // followed.  tags: a promise of these; without them the first two are there.
  function forumSections(tags) {
    const bar = node("nav", "xeno-forum-sections");
    bar.setAttribute("aria-label", "Forum sections");
    const add = (label, href, current) => {
      const link = node("a", "", label);
      link.href = href;
      if (current) link.setAttribute("aria-current", "page");
      bar.append(link);
    };
    add("Home", `${actorPath}/admin`, view === "home");
    add("Your discussions", `${actorPath}/admin/discussions`, view === "discussions");
    tags.then(all => all.forEach(({ name }) => add(
      `#${name}`, tagHref(name), view === "tag" && foldTag(name) === foldTag(resource)
    ))).catch(() => {});
    return bar;
  }

  // The name of a hashtag and the button that follows it, once it is known
  // whether it is followed.  changed() is told when that is no longer so.
  function tagHead(tag, tags, changed) {
    const head = node("header", "xeno-tag-head");
    head.append(node("h2", "", `#${tag}`));
    tags.then(all => {
      let followed = all.some(({ name }) => foldTag(name) === foldTag(tag));
      const button = node("button", "ui basic compact button");
      button.type = "button";
      const label = () => { button.textContent = followed ? "Unfollow" : "Follow"; };
      label();
      button.addEventListener("click", () => perform(button, async () => {
        await followTag(tag, !followed);
        followed = !followed;
        label();
        changed();
      }));
      head.append(button);
    }).catch(() => {});
    return head;
  }

  // The discussions of path, a page at a time.  tag: the hashtag they are
  // of, empty elsewhere.  composer: where "New discussion" puts the box to
  // write in, on a page that has none.
  // answered: only the discussions with replies, and the reader's own.
  // choose(answered) draws the list again the other way; without it there
  // is no choice.
  async function forumList(into, path, tag, composer, answered, choose) {
    const head = node("header", "xeno-forum-head");
    const start = node("button", "ui basic compact button", "New discussion");
    start.type = "button";
    const only = node("label", "xeno-forum-only");
    const box = node("input");
    box.type = "checkbox";
    box.checked = answered;
    box.addEventListener("change", () => choose(box.checked));
    only.append(box, " Only with replies");
    head.append(node("p", "", "Recent activity grouped by conversation."));
    if (choose) head.append(only);
    head.append(start);
    const forum = node("section", "xeno-forum");
    into.append(head, composer, forum);
    start.addEventListener("click", () => {
      if (!document.querySelector(".xeno-compose")) {
        composer.append(composeBox(tag ? { text: `#${tag} ` } : {}));
      }
      goToComposer();
    });

    const drawn = new Map(); // the row of each discussion, by its id
    let next = path;

    // Draws the pages that follow until one has something not yet drawn, for
    // a discussion comes back on a later page with every older post of it.
    async function following() {
      const before = drawn.size;
      for (let pages = 0; next && drawn.size === before && pages < 5; pages += 1) {
        const page = await api(next, { responseMetadata: true });
        next = responseLink(page.response, "next");
        for (const item of page.data) {
          if (drawn.has(item.id)) continue;
          drawn.set(item.id, forumRow(item));
          forum.append(drawn.get(item.id));
        }
      }
    }

    async function begin() {
      forum.replaceChildren();
      try {
        await following();
      } catch (error) {
        forum.replaceChildren(errorState(error));
        return;
      }
      if (next) {
        const button = moreButton(async () => {
          await following();
          if (!next) button.remove();
        });
        into.append(button);
      } else if (!drawn.size) {
        const empty = emptyState(answered ? "No discussions with replies" : "No discussions");
        if (answered) {
          const all = node("button", "ui basic compact button", "Show all");
          all.type = "button";
          all.addEventListener("click", () => choose(false));
          empty.append(all);
        }
        forum.append(empty);
      }
    }

    // Reads the first page again and puts it on top of what is there.
    let latest = 0;
    async function refresh() {
      const turn = latest += 1;
      const items = await api(path);
      // A later reading takes its place.
      if (turn !== latest) return;
      forum.querySelector(".xeno-empty")?.remove();
      for (const item of items) {
        drawn.get(item.id)?.remove();
        drawn.set(item.id, forumRow(item));
      }
      forum.prepend(...items.map(item => drawn.get(item.id)));
    }

    let ready = begin();

    // What was just written has its row, once the server has filed it.
    document.addEventListener("xeno:posted", async function posted(event) {
      if (!into.isConnected) {
        document.removeEventListener("xeno:posted", posted);
        return;
      }
      composer.replaceChildren();
      await ready;
      // The first page never came: from the start, then.
      if (next === path) await (ready = begin());
      try {
        if (!drawn.has(event.detail.id)) await refresh();
        if (!drawn.has(event.detail.id)) {
          await new Promise(resolve => window.setTimeout(resolve, 1500));
          if (into.isConnected) await refresh();
        }
      } catch (_) {
        // The post is out; the list stays as it was.
      }
    });

    await ready;
  }

  async function forumOrTimeline(timelinePath, forumPath, { withComposer = false, tag = "" } = {}) {
    const key = "dasyure-view";
    const allKey = "dasyure-forum-all";
    let chosen = "";
    let answered = true;
    try {
      chosen = localStorage.getItem(key) || "";
      answered = !localStorage.getItem(allKey);
    } catch (_) {
      // Not remembered, then.
    }

    await composerArea(withComposer);
    // Asked for once, when first needed.
    let tags = null;
    const followed = () => (tags ||= api("/api/v1/followed_tags"));
    if (tag) {
      app.append(tagHead(tag, followed(), () => {
        tags = null;
        const old = app.querySelector(".xeno-forum-sections");
        if (old) old.replaceWith(forumSections(followed()));
      }));
    }
    const bar = node("div", "xeno-view-switch");
    bar.setAttribute("role", "group");
    bar.setAttribute("aria-label", "View");
    app.append(bar);
    let body = null;
    // Kept from one view to the other, with the draft in it.
    const composer = node("div");

    const show = forum => {
      buttons.forEach(([button, isForum]) => {
        button.setAttribute("aria-pressed", String(isForum === forum));
      });
      // A new place each time: what the other view still waits for lands
      // in one that is no longer on the page.
      body?.remove();
      body = node("div", "xeno-view-body");
      app.append(body);
      if (forum) body.append(forumSections(followed()));
      return forum
        ? forumList(body, answered ? `${forumPath}?answered=1` : forumPath,
          tag, composer, answered, choose)
        : timelineFeed(body, timelinePath);
    };

    const choose = value => {
      answered = value;
      try {
        if (value) localStorage.removeItem(allKey);
        else localStorage.setItem(allKey, "1");
      } catch (_) {
        // It holds for this page only.
      }
      show(true);
    };

    const buttons = [["Timeline", false], ["Forum", true]].map(([label, isForum]) => {
      const button = node("button", "", label);
      button.type = "button";
      button.addEventListener("click", () => {
        if (button.getAttribute("aria-pressed") === "true") return;
        try {
          if (isForum) localStorage.setItem(key, "forum");
          else localStorage.removeItem(key);
        } catch (_) {
          // It holds for this page only.
        }
        show(isForum);
      });
      bar.append(button);
      return [button, isForum];
    });
    await show(chosen === "forum");
  }

  // The discussions the reader started or wrote in.
  async function discussionsPage() {
    await composerArea(false);
    const body = node("div", "xeno-view-body");
    app.append(body);
    body.append(forumSections(api("/api/v1/followed_tags")));
    await forumList(body, "/api/v1/dasyure/forum/yours", "", node("div"), false, null);
  }

  function notificationLabel(notification) {
    const account = notification.account;
    const who = account?.display_name || account?.acct || "Someone";
    const suffixes = {
      favourite: "liked your post",
      reblog: "reposted your post",
      follow: "followed you",
      follow_request: "requested to follow you",
      mention: "mentioned you",
      quote: "quoted your post",
      status: "posted",
      update: "edited a post",
      reaction: "reacted to your post",
      move: "moved to another account",
      block: "blocked you",
      block_attempt: notification.instance_claimed_actor
        ? `sent a forged Block, in the name of ${notification.instance_claimed_actor}`
        : "sent a forged Block",
      unfollow: "stopped following you",
      follow_repaired: notification.instance_reason === "silent-follow"
        ? "was sent your follow again"
        : "was sent a follow"
    };
    const fragment = document.createDocumentFragment();
    if (notification.type === "poll") {
      fragment.append(document.createTextNode("A poll has ended"));
      return fragment;
    }
    fragment.append(emojiFragment(who, account?.emojis));
    const suffix = suffixes[notification.type];
    fragment.append(
      document.createTextNode(suffix ? ` ${suffix}` : `: ${notification.type}`)
    );
    return fragment;
  }

  // A follow lost between two servers, asked for again by this instance:
  // say why, and that it is undone in Settings > Publishing.
  function followRepairedNote(reason) {
    const why = reason === "silent-follow"
      ? "You follow them, but nothing has reached you from them for two weeks"
        + " while they kept posting: their server has probably forgotten your"
        + " follow."
      : "They keep writing to you as to a follower, but you do not follow"
        + " them: the follow was probably lost between the two servers.";
    return `${why} This instance sent them a follow request, once.`
      + " If they accept, their posts reach you again; with no answer in"
      + " three days the request is withdrawn. It can be turned off"
      + " in Settings, under Publishing.";
  }

  function renderNotification(notification) {
    const wrapper = node(
      "article",
      notification.type === "block_attempt"
        ? "xeno-notification xeno-notification-attempt"
        : "xeno-notification"
    );
    const label = node("div", "xeno-notification-label");
    label.append(notificationLabel(notification));
    wrapper.append(label);
    if (notification.type === "follow_repaired") {
      wrapper.append(node("p", "xeno-notification-note",
        followRepairedNote(notification.instance_reason)));
    }
    if (notification.type === "follow_request" && notification.account) {
      const answer = (operation, done) => {
        const button = node("button",
          operation === "authorize" ? "ui black compact button" : "ui basic compact button",
          operation === "authorize" ? "Accept" : "Reject");
        button.type = "button";
        button.addEventListener("click", () => perform(button, async () => {
          await api(
            `/api/v1/follow_requests/${encodeURIComponent(notification.account.id)}/${operation}`,
            { method: "POST", body: "{}" }
          );
          answers.replaceChildren(node("p", "xeno-notification-note", done));
        }));
        return button;
      };
      const answers = node("div", "xeno-follow-request-answers");
      answers.append(answer("authorize", "Accepted."), answer("reject", "Rejected."));
      wrapper.append(answers);
    }
    if (
      (notification.type === "mention" || notification.type === "quote")
      && notification.status
      && hasText(notification.status.content)
    ) {
      wrapper.append(renderStatus(notification.status));
    } else {
      if (notification.account) {
        const profileLink = node("a", "ui basic button", "Open profile");
        profileLink.href = profileHref(notification.account);
        wrapper.append(profileLink);
      }
      if (notification.status) {
        const postLink = node("a", "ui basic button", "Open post");
        postLink.href = statusHref(notification.status);
        wrapper.append(postLink);
      }
    }
    const dismiss = node("button", "ui basic button", "Dismiss");
    dismiss.type = "button";
    dismiss.addEventListener("click", () => perform(dismiss, async () => {
      // Without the newest, the one below it is the last seen: it is no news.
      const [newest, below] = await api("/api/v1/notifications?limit=2").catch(() => []);
      await api(`/api/v1/notifications/${encodeURIComponent(notification.id)}/dismiss`, {
        method: "POST",
        body: "{}"
      });
      wrapper.remove();
      if (below && newest.id === notification.id) await noticesSeen(below.id);
    }));
    wrapper.append(dismiss);
    return wrapper;
  }

  // The mark on "Notifications" in the bar: there is one, not yet seen.
  const noticesLink = document.querySelector('#xeno-nav a[href$="/admin/notifications"]');

  function markNotices(isNew) {
    if (!noticesLink) return;
    noticesLink.classList.toggle("xeno-has-new", isNew);
    noticesLink.setAttribute("aria-label", isNew ? "Notifications, new" : "Notifications");
  }

  const newestNotice = async () => (await api("/api/v1/notifications?limit=1"))[0]?.id || "";

  // The mark is a help: when the server does not answer, it stays as it was.
  async function checkNotices() {
    if (!noticesLink || document.hidden) return;
    try {
      const [newest, markers] = await Promise.all([
        newestNotice(),
        api(`/api/v1/markers?${new URLSearchParams({ "timeline[]": "notifications" })}`)
      ]);
      markNotices(Boolean(newest) && newest !== markers.notifications?.last_read_id);
    } catch (_) {
      // Asked again later.
    }
  }

  // id: the newest notification the reader was shown.
  async function noticesSeen(id) {
    try {
      if (id) {
        await api("/api/v1/markers", {
          method: "POST",
          body: JSON.stringify({ notifications: { last_read_id: id } })
        });
      }
      markNotices(false);
    } catch (_) {
      // The mark stays, then.
    }
  }

  async function notificationsPage() {
    app.replaceChildren();
    const toolbar = node("div", "xeno-view-toolbar");
    const filters = node("details", "xeno-notification-filters");
    filters.append(node("summary", "ui basic button", "Filters"));
    const filterBody = node("form", "xeno-filter-menu");
    const notificationTypes = [
      ["mention", "Mentions"],
      ["quote", "Quotes"],
      ["favourite", "Likes"],
      ["reaction", "Emoji reactions"],
      ["reblog", "Reposts"],
      ["follow", "Follows"],
      ["follow_request", "Follow requests"],
      ["follow_repaired", "Repaired follows"],
      ["unfollow", "Unfollows"],
      ["block", "Blocks"],
      ["block_attempt", "Forged blocks"],
      ["move", "Moves"],
      ["poll", "Polls"]
    ];
    notificationTypes.forEach(([value, label]) => {
      const item = node("label", "");
      const checkbox = document.createElement("input");
      checkbox.type = "checkbox";
      checkbox.value = value;
      checkbox.checked = true;
      item.append(checkbox, document.createTextNode(` ${label}`));
      filterBody.append(item);
    });
    const applyFilters = node("button", "ui black compact button", "Apply");
    applyFilters.type = "submit";
    filterBody.append(applyFilters);
    filters.append(filterBody);
    const clear = node("button", "ui basic button", "Clear all");
    clear.type = "button";
    toolbar.append(filters, clear);
    app.append(toolbar);

    const feed = node("section", "xeno-feed");
    app.append(feed);
    let nextPage = "";
    let selectedTypes = notificationTypes.map(([value]) => value);
    const pageSize = 8;
    let moreControl = null;
    let newestShown = "";

    const firstNotificationsPage = () => {
      const query = new URLSearchParams({ limit: String(pageSize) });
      selectedTypes.forEach(type => query.append("types[]", type));
      return `/api/v1/notifications?${query}`;
    };

    const load = async () => {
      if (!nextPage) nextPage = firstNotificationsPage();
      const page = await api(nextPage, { responseMetadata: true });
      const notifications = page.data;
      nextPage = responseLink(page.response, "next");
      if (!Array.isArray(notifications) || notifications.length === 0) {
        if (!feed.childElementCount && !nextPage) {
          feed.append(emptyState("No notifications"));
        }
        return Boolean(nextPage);
      }
      newestShown ||= notifications[0].id;
      for (const notification of notifications) {
        feed.append(renderNotification(notification));
      }
      return Boolean(nextPage);
    };

    const showMoreIfNeeded = hasMore => {
      if (!hasMore) {
        moreControl?.remove();
        moreControl = null;
        return;
      }
      if (moreControl) return;
      moreControl = moreButton(async () => {
        if (!await load()) {
          moreControl?.remove();
          moreControl = null;
        }
      });
      app.append(moreControl);
    };

    filterBody.addEventListener("submit", async event => {
      event.preventDefault();
      selectedTypes = [...filterBody.querySelectorAll("input:checked")]
        .map(input => input.value);
      nextPage = "";
      feed.replaceChildren(node("div", "ui active centered inline loader"));
      filters.removeAttribute("open");
      try {
        feed.replaceChildren();
        showMoreIfNeeded(await load());
      } catch (error) {
        feed.replaceChildren(errorState(error));
      }
    });

    clear.addEventListener("click", () => perform(clear, async () => {
      if (!window.confirm("Clear all notifications?")) return;
      await api("/api/v1/notifications/clear", {
        method: "POST",
        body: "{}"
      });
      nextPage = "";
      showMoreIfNeeded(false);
      feed.replaceChildren(emptyState("No notifications"));
      markNotices(false);
    }));

    try {
      showMoreIfNeeded(await load());
      // All kinds are chosen at first: the one on top is the newest.
      noticesSeen(newestShown);
    } catch (error) {
      feed.replaceChildren(errorState(error));
    }
  }

  async function statusPage() {
    app.replaceChildren();
    try {
      const [status, context] = await Promise.all([
        api(`/api/v1/statuses/${encodeURIComponent(resource)}`),
        api(`/api/v1/statuses/${encodeURIComponent(resource)}/context`)
      ]);
      const feed = node("section", "xeno-feed");
      const ancestors = (context.ancestors || []).slice(-2);
      ancestors.forEach((item, index) => {
        feed.append(renderStatus(item, index));
      });
      const rootDepth = Math.min(ancestors.length, 2);
      const root = renderStatus(status, rootDepth);
      feed.append(root);
      const replies = context.descendants || [];
      const drawn = new Set([...ancestors.map(item => item.id), status.id]);
      appendReplyTree(feed, replies, status.id, rootDepth + 1, drawn);
      // What answers a post that is not among these: hidden, or by someone
      // blocked.
      for (const reply of replies) {
        if (drawn.has(reply.id)) continue;
        drawn.add(reply.id);
        feed.append(renderStatus(reply, 1));
        appendReplyTree(feed, replies, reply.id, 2, drawn);
      }
      app.append(feed);
      markRead(feed, status.id, [...drawn]);
    } catch (error) {
      app.append(errorState(error));
    }
  }

  // Tells the server what this page shows, and points out what was new in
  // it.  A conversation is read just as well without.
  async function markRead(feed, id, shown) {
    let fresh;
    try {
      const answer = await api("/api/v1/dasyure/forum/read", {
        method: "POST",
        body: JSON.stringify({ id, shown })
      });
      fresh = new Set(answer.new);
    } catch (_) {
      return;
    }
    const added = [...feed.children].filter(one => fresh.has(one.dataset.statusId));
    for (const one of added) {
      one.classList.add("xeno-reply-new");
      (one.querySelector(":scope > summary") || one)
        .prepend(node("span", "xeno-forum-new", "new"));
    }
    // Not under the eyes of who has begun to read.
    if (window.scrollY === 0) added[0]?.scrollIntoView({ block: "start" });
  }

  function directMessageForm(account) {
    return inlineTextForm(
      "xeno-direct-form",
      `@${account.acct} `,
      "Send",
      async (text, form) => {
        await api("/api/v1/statuses", {
          method: "POST",
          body: JSON.stringify({
            status: text,
            visibility: "direct"
          })
        });
        form.remove();
        toast("Direct message sent");
      }
    );
  }

  function listMembershipControl(account) {
    const details = node("details", "xeno-list-membership");
    details.append(node("summary", "ui basic button", "Lists"));
    const body = node("div", "xeno-list-membership-menu");
    details.append(body);

    details.addEventListener("toggle", async () => {
      if (!details.open || body.dataset.loaded) return;
      body.dataset.loaded = "1";
      body.append(node("div", "ui active inline loader"));
      try {
        const [lists, memberships] = await Promise.all([
          api("/api/v1/lists"),
          api(`/api/v1/accounts/${encodeURIComponent(account.id)}/lists`)
        ]);
        const memberIds = new Set((memberships || []).map(item => item.id));
        body.replaceChildren();
        if (!lists.length) {
          body.append(node("span", "", "No lists"));
          return;
        }
        lists.forEach(list => {
          const label = node("label", "xeno-list-choice");
          const checkbox = document.createElement("input");
          checkbox.type = "checkbox";
          checkbox.checked = memberIds.has(list.id);
          label.append(checkbox, document.createTextNode(list.title));
          body.append(label);
          checkbox.addEventListener("change", async () => {
            checkbox.disabled = true;
            try {
              await api(
                `/api/v1/lists/${encodeURIComponent(list.id)}/accounts`,
                {
                  method: checkbox.checked ? "POST" : "DELETE",
                  body: JSON.stringify({ account_ids: [account.id] })
                }
              );
            } catch (error) {
              checkbox.checked = !checkbox.checked;
              toast(error.message || String(error), true);
            } finally {
              checkbox.disabled = false;
            }
          });
        });
      } catch (error) {
        body.replaceChildren(errorState(error));
      }
    });
    return details;
  }

  function profileSummary(account, relationship) {
    const section = node("section", "ui segment xeno-profile");
    const headerURL = safeURL(account.header || account.header_static);
    if (headerURL) {
      const header = node("img", "xeno-profile-banner");
      header.src = headerURL;
      header.alt = "";
      section.append(header);
    }
    const head = node("div", "xeno-profile-head");
    const identity = node("div");
    const name = emojiNode(
      "h1",
      "xeno-account-name",
      account.display_name || account.username || account.acct,
      account.emojis
    );
    // A remote account opens on its own server too.
    const remoteURL = safeURL(account.url || account.uri);
    if (remoteURL && new URL(remoteURL).origin !== siteURL.origin) {
      const remote = node("a", "xeno-remote-profile");
      remote.href = remoteURL;
      remote.target = "_blank";
      remote.rel = "nofollow noopener noreferrer";
      remote.title = `Open on ${new URL(remoteURL).hostname}`;
      remote.append(icon("external square alternate"));
      name.append(" ", remote);
    }
    // Following it takes the account's approval.
    if (account.locked) {
      const lock = icon("lock");
      lock.title = "Follow requests are approved";
      name.append(" ", lock);
    }
    identity.append(name, node("div", "xeno-acct", `@${account.acct}`));
    head.append(accountAvatar(account, true), identity);
    section.append(head);

    if (account.note) {
      const note = node("div", "xeno-profile-note");
      note.append(contentWithEmojis(account.note, account.emojis));
      section.append(note);
    }

    if (Array.isArray(account.fields) && account.fields.length) {
      const fields = node("dl", "xeno-profile-fields");
      account.fields.forEach(field => {
        fields.append(
          emojiNode("dt", "", field.name || "", account.emojis),
          node("dd")
        );
        fields.lastElementChild.append(
          contentWithEmojis(field.value || "", account.emojis)
        );
      });
      section.append(fields);
    }

    const stats = node("div", "xeno-profile-stats");
    stats.append(
      node("span", "ui basic label", `${account.statuses_count || 0} posts`),
      node("span", "ui basic label", `${account.following_count || 0} following`),
      node("span", "ui basic label", `${account.followers_count || 0} followers`)
    );
    section.append(stats);

    if (isOwnAccount(account)) {
      const actions = node("div", "xeno-profile-actions");
      const edit = node("a", "ui black labeled icon button", "Edit profile");
      edit.href = `${actorPath}/admin/user-setup`;
      edit.prepend(icon("edit outline"));
      actions.append(edit);
      section.append(actions);
      return section;
    }

    const actions = node("div", "xeno-profile-actions");
    const follow = node(
      "button",
      "ui black button",
      relationship.following ? "Unfollow" : "Follow"
    );
    follow.type = "button";
    const direct = node("button", "ui basic button", "Direct message");
    direct.type = "button";
    // A rule on a remote account, on the reader's own page of rules:
    // Flag opens it with the account filled in.  The administrator's
    // Limit does the same for the whole instance.
    const accountAddress = account.uri || account.url;
    let remoteHost = "";
    try {
      remoteHost = new URL(accountAddress).hostname;
    } catch (_) {
      remoteHost = "";
    }
    actions.append(follow);
    if (remoteHost && remoteHost !== siteURL.hostname) {
      const flag = node("a", "ui basic button", "Flag");
      flag.href = `${actorPath}/admin/settings/remote-users?account=${encodeURIComponent(accountAddress)}`;
      actions.append(flag);
      if (canLimit) {
        const limit = node("a", "ui red basic button", "Limit");
        limit.href = `${actorPath}/admin/settings/remote-instances?host=${encodeURIComponent(remoteHost)}`;
        actions.append(limit);
      }
    }
    actions.append(direct, listMembershipControl(account));
    section.append(actions);

    direct.addEventListener("click", () => {
      section.querySelector(".xeno-direct-form")?.remove();
      section.append(directMessageForm(account));
    });

    follow.addEventListener("click", () => perform(follow, async () => {
      const operation = relationship.following ? "unfollow" : "follow";
      const updated = await api(
        `/api/v1/accounts/${encodeURIComponent(account.id)}/${operation}`,
        { method: "POST", body: "{}" }
      );
      Object.assign(relationship, updated);
      follow.textContent = relationship.following ? "Unfollow" : "Follow";
    }));

    return section;
  }

  async function accountPage() {
    app.replaceChildren();
    try {
      const account = await api(
        `/api/v1/accounts/${encodeURIComponent(resource)}`
      );
      const relationships = await api(
        `/api/v1/accounts/relationships?id[]=${encodeURIComponent(resource)}`
      );
      const relationship = relationships[0] || { following: false };
      app.append(profileSummary(account, relationship));
      app.append(node("h2", "ui header xeno-section-title", "Posts"));

      const feed = node("section", "xeno-feed");
      app.append(feed);
      let nextPage = (
        `/api/v1/accounts/${encodeURIComponent(resource)}/statuses?limit=20`
      );
      const load = async () => {
        if (!nextPage) return false;
        const page = await api(nextPage, { responseMetadata: true });
        const statuses = page.data;
        nextPage = responseLink(page.response, "next");
        if (!Array.isArray(statuses) || statuses.length === 0) {
          if (!feed.childElementCount && !nextPage) {
            feed.append(emptyState("No posts"));
          }
          return Boolean(nextPage);
        }
        appendTimelineStatuses(feed, statuses);
        return Boolean(nextPage);
      };
      if (await load()) {
        app.append(moreButton(async () => {
          if (!await load()) app.querySelector(".xeno-more")?.remove();
        }));
      }
    } catch (error) {
      app.append(errorState(error));
    }
  }

  function accountCard(account, actions = []) {
    const card = node("article", "xeno-person");
    const link = node("a", "xeno-person-identity");
    link.href = profileHref(account);
    link.append(
      accountAvatar(account),
      emojiNode(
        "span",
        "xeno-display-name",
        account.display_name || account.username || account.acct,
        account.emojis
      ),
      node("span", "xeno-acct", `@${account.acct}`)
    );
    card.append(link);
    if (actions.length) {
      const controls = node("div", "xeno-person-actions");
      controls.append(...actions);
      card.append(controls);
    }
    return card;
  }

  //  Three subjects lived on one page: a box to follow somebody new,
  //  the list of people followed, the list of followers.  Feeds are
  //  accounts now, added on the administrator's Feeds page.
  function followSearchForm() {
    app.replaceChildren();
    const search = node("form", "ui form xeno-people-search");
    const fields = node("div", "fields");
    const inputField = node("div", "twelve wide field");
    const input = document.createElement("input");
    input.required = true;
    input.placeholder = "user@example.net";
    input.setAttribute("aria-label", "Account to follow");
    inputField.append(input);
    const buttonField = node("div", "four wide field");
    const follow = node("button", "ui black fluid button", "Follow");
    follow.type = "submit";
    buttonField.append(follow);
    fields.append(inputField, buttonField);
    search.append(fields);
    app.append(search);

    search.addEventListener("submit", async event => {
      event.preventDefault();
      await perform(follow, async () => {
        const result = await api(
          `/api/v2/search?q=${encodeURIComponent(input.value.trim())}`
            + "&resolve=true&limit=1"
        );
        const account = result.accounts?.[0];
        if (!account) throw new Error("Account not found");
        await api(`/api/v1/accounts/${encodeURIComponent(account.id)}/follow`, {
          method: "POST",
          body: "{}"
        });
        input.value = "";
        toast(`Following @${account.acct}`);
      });
    });
  }

  async function followingPage() {
    followSearchForm();
    try {
      const me = await currentAccount();
      const following = await api(
        `/api/v1/accounts/${encodeURIComponent(me.id)}/following?limit=80`
      );
      app.append(node("h1", "ui header xeno-section-title", "People you follow"));
      const followingList = node("section", "xeno-people");
      app.append(followingList);
      if (!following.length) {
        followingList.append(emptyState("You are not following anyone"));
      } else {
        following.forEach(account => {
          const unfollow = node("button", "ui basic compact button", "Unfollow");
          unfollow.type = "button";
          unfollow.addEventListener("click", () => perform(unfollow, async () => {
            await api(
              `/api/v1/accounts/${encodeURIComponent(account.id)}/unfollow`,
              { method: "POST", body: "{}" }
            );
            unfollow.closest(".xeno-person")?.remove();
          }));
          followingList.append(accountCard(account, [unfollow]));
        });
      }
    } catch (error) {
      app.append(errorState(error));
    }
  }

  async function followersPage() {
    try {
      const me = await currentAccount();
      const followers = await api(
        `/api/v1/accounts/${encodeURIComponent(me.id)}/followers?limit=80`
      );
      app.append(node("h1", "ui header xeno-section-title", "Followers"));
      const followerList = node("section", "xeno-people");
      if (!followers.length) {
        app.append(followerList);
        followerList.append(emptyState("No followers"));
        return;
      }
      //  All of them come at once: a box narrows them by name or server,
      //  so one on a closed instance can be found among thousands.
      const filterForm = node("form", "ui form xeno-people-search");
      const filter = document.createElement("input");
      filter.type = "search";
      filter.placeholder = "Filter by name or server";
      filter.setAttribute("aria-label", "Filter followers");
      filterForm.append(filter);
      filterForm.addEventListener("submit", event => event.preventDefault());
      app.append(filterForm, followerList);
      followers.forEach(account => {
        const remove = node("button", "ui basic compact button", "Remove");
        remove.type = "button";
        remove.addEventListener("click", () => {
          if (!window.confirm(`Remove @${account.acct} from your followers?`)) return;
          perform(remove, async () => {
            await api(
              `/api/v1/accounts/${encodeURIComponent(account.id)}/remove_from_followers`,
              { method: "POST", body: "{}" }
            );
            remove.closest(".xeno-person")?.remove();
            toast(`@${account.acct} no longer follows you`);
          });
        });
        const card = accountCard(account, [remove]);
        card.dataset.filter = [account.acct, account.display_name, account.username]
          .filter(Boolean).join(" ").toLowerCase();
        followerList.append(card);
      });
      filter.addEventListener("input", () => {
        const wanted = filter.value.trim().toLowerCase();
        followerList.querySelectorAll(".xeno-person").forEach(card => {
          card.hidden = wanted !== "" && !card.dataset.filter.includes(wanted);
        });
      });
    } catch (error) {
      app.append(errorState(error));
    }
  }

  async function followRequestsPage() {
    app.replaceChildren();
    app.append(node("h1", "ui header xeno-section-title", "Follow requests"));
    const list = node("section", "xeno-people");
    app.append(list);
    try {
      const requests = await api("/api/v1/follow_requests");
      if (!requests.length) {
        list.append(emptyState("No pending follow requests"));
        return;
      }
      requests.forEach(account => {
        const authorize = node("button", "ui black compact button", "Authorize");
        authorize.type = "button";
        const reject = node("button", "ui basic compact button", "Reject");
        reject.type = "button";
        const card = accountCard(account, [authorize, reject]);
        list.append(card);
        authorize.addEventListener("click", () => perform(authorize, async () => {
          await api(
            `/api/v1/follow_requests/${encodeURIComponent(account.id)}/authorize`,
            { method: "POST", body: "{}" }
          );
          card.remove();
        }));
        reject.addEventListener("click", () => perform(reject, async () => {
          await api(
            `/api/v1/follow_requests/${encodeURIComponent(account.id)}/reject`,
            { method: "POST", body: "{}" }
          );
          card.remove();
        }));
      });
    } catch (error) {
      list.replaceChildren(errorState(error));
    }
  }

  async function pinnedPage() {
    app.replaceChildren();
    app.append(node("h1", "ui header xeno-section-title", "Pinned posts"));
    const feed = node("section", "xeno-feed");
    app.append(feed);
    try {
      const me = await currentAccount();
      const statuses = await api(
        `/api/v1/accounts/${encodeURIComponent(me.id)}/statuses?limit=40`
      );
      const pinned = statuses.filter(status => status.pinned);
      if (!pinned.length) {
        feed.append(emptyState("No pinned posts"));
      } else {
        appendTimelineStatuses(feed, pinned);
      }
    } catch (error) {
      feed.append(errorState(error));
    }
  }

  async function followedTagsPage() {
    app.replaceChildren();
    const addForm = node("form", "ui form xeno-tag-form");
    const fields = node("div", "fields");
    const inputField = node("div", "twelve wide field");
    const input = document.createElement("input");
    input.required = true;
    input.placeholder = "#hashtag";
    input.setAttribute("aria-label", "Hashtag to follow");
    inputField.append(input);
    const buttonField = node("div", "four wide field");
    const add = node("button", "ui black fluid button", "Follow");
    add.type = "submit";
    buttonField.append(add);
    fields.append(inputField, buttonField);
    addForm.append(fields);
    app.append(addForm);
    const list = node("section", "xeno-tag-list");
    app.append(list);

    const render = async () => {
      const tags = await api("/api/v1/followed_tags");
      list.replaceChildren();
      if (!tags.length) {
        list.append(emptyState("No followed hashtags"));
        return;
      }
      tags.forEach(tag => {
        const row = node("div", "xeno-tag-row");
        const link = node("a", "", `#${tag.name}`);
        link.href = tagHref(tag.name);
        const remove = node("button", "ui basic compact button", "Unfollow");
        remove.type = "button";
        row.append(link, remove);
        list.append(row);
        remove.addEventListener("click", () => perform(remove, async () => {
          await followTag(tag.name, false);
          row.remove();
        }));
      });
    };

    addForm.addEventListener("submit", async event => {
      event.preventDefault();
      const tag = input.value.trim().replace(/^#/, "");
      if (!tag) return;
      await perform(add, async () => {
        await api(`/api/v1/tags/${encodeURIComponent(tag)}/follow`, {
          method: "POST",
          body: "{}"
        });
        input.value = "";
        await render();
      });
    });

    try {
      await render();
    } catch (error) {
      list.replaceChildren(errorState(error));
    }
  }

  async function listsPage() {
    app.replaceChildren();
    const form = node("form", "ui form xeno-list-form");
    const fields = node("div", "fields");
    const inputField = node("div", "twelve wide field");
    const input = document.createElement("input");
    input.required = true;
    input.placeholder = "List name";
    input.setAttribute("aria-label", "List name");
    inputField.append(input);
    const buttonField = node("div", "four wide field");
    const create = node("button", "ui black fluid button", "Create");
    create.type = "submit";
    buttonField.append(create);
    fields.append(inputField, buttonField);
    form.append(fields);
    app.append(form);
    const list = node("section", "xeno-list-index");
    app.append(list);

    const render = async () => {
      const lists = await api("/api/v1/lists");
      list.replaceChildren();
      if (!lists.length) {
        list.append(emptyState("No lists"));
        return;
      }
      lists.forEach(item => {
        const row = node("div", "xeno-list-row");
        const link = node("a", "", item.title);
        link.href = `${actorPath}/admin/list/${encodeURIComponent(item.id)}`;
        const remove = node("button", "ui basic compact button", "Delete");
        remove.type = "button";
        row.append(link, remove);
        list.append(row);
        remove.addEventListener("click", async () => {
          if (!window.confirm(`Delete list "${item.title}"?`)) return;
          await perform(remove, async () => {
            await api(`/api/v1/lists/${encodeURIComponent(item.id)}`, {
              method: "DELETE"
            });
            row.remove();
          });
        });
      });
    };
    form.addEventListener("submit", async event => {
      event.preventDefault();
      await perform(create, async () => {
        await api("/api/v1/lists", {
          method: "POST",
          body: JSON.stringify({
            title: input.value.trim(),
            replies_policy: "list"
          })
        });
        input.value = "";
        await render();
      });
    });
    try {
      await render();
    } catch (error) {
      list.replaceChildren(errorState(error));
    }
  }

  async function listPage() {
    app.replaceChildren();
    try {
      const [list, accounts, statuses] = await Promise.all([
        api(`/api/v1/lists/${encodeURIComponent(resource)}`),
        api(`/api/v1/lists/${encodeURIComponent(resource)}/accounts`),
        api(`/api/v1/timelines/list/${encodeURIComponent(resource)}?limit=20`)
      ]);
      app.append(node("h1", "ui header xeno-section-title", list.title));
      if (accounts.length) {
        const members = node("details", "xeno-list-members");
        members.append(node("summary", "", `${accounts.length} members`));
        const memberList = node("section", "xeno-people");
        accounts.forEach(account => {
          const remove = node("button", "ui basic compact button", "Remove");
          remove.type = "button";
          const card = accountCard(account, [remove]);
          memberList.append(card);
          remove.addEventListener("click", () => perform(remove, async () => {
            await api(
              `/api/v1/lists/${encodeURIComponent(resource)}/accounts`,
              {
                method: "DELETE",
                body: JSON.stringify({ account_ids: [account.id] })
              }
            );
            card.remove();
          }));
        });
        members.append(memberList);
        app.append(members);
      }
      const feed = node("section", "xeno-feed");
      app.append(feed);
      if (!statuses.length) {
        feed.append(emptyState("No posts in this list"));
      } else {
        appendTimelineStatuses(feed, statuses);
      }
    } catch (error) {
      app.append(errorState(error));
    }
  }

  async function searchPage() {
    app.replaceChildren();
    const form = node("form", "ui form xeno-search-form");
    const fields = node("div", "fields");
    const inputField = node("div", "twelve wide field");
    const input = document.createElement("input");
    input.required = true;
    input.placeholder = "Search";
    input.value = new URL(window.location.href).searchParams.get("q") || "";
    inputField.append(input);
    const buttonField = node("div", "four wide field");
    const submit = node("button", "ui black fluid button", "Search");
    submit.type = "submit";
    buttonField.append(submit);
    fields.append(inputField, buttonField);
    form.append(fields);
    app.append(form);
    const results = node("section", "xeno-search-results");
    app.append(results);

    const run = async () => {
      const query = input.value.trim();
      if (!query) return;
      results.replaceChildren(node("div", "ui active centered inline loader"));
      const found = await api(
        `/api/v2/search?q=${encodeURIComponent(query)}&resolve=true&limit=40`
      );
      results.replaceChildren();
      if (found.accounts?.length) {
        results.append(node("h2", "ui header xeno-section-title", "Accounts"));
        found.accounts.forEach(account => results.append(accountCard(account)));
      }
      if (found.statuses?.length) {
        results.append(node("h2", "ui header xeno-section-title", "Posts"));
        const feed = node("section", "xeno-feed");
        appendTimelineStatuses(feed, found.statuses);
        results.append(feed);
      }
      if (found.hashtags?.length) {
        results.append(node("h2", "ui header xeno-section-title", "Hashtags"));
        found.hashtags.forEach(tag => {
          const link = node("a", "xeno-search-tag", `#${tag.name}`);
          link.href = `${actorPath}/admin/tag/${encodeURIComponent(tag.name)}`;
          results.append(link);
        });
      }
      if (!results.childElementCount) {
        results.append(emptyState("Nothing found"));
      }
    };
    form.addEventListener("submit", event => {
      event.preventDefault();
      run().catch(error => results.replaceChildren(errorState(error)));
    });
    if (input.value) {
      try {
        await run();
      } catch (error) {
        results.replaceChildren(errorState(error));
      }
    }
  }

  // The account view has no card block at all -- the server leaves it out, so
  // the reader's own profile is not repeated beside itself.
  const selfBlock = blockSlot("xeno-self");
  if (selfBlock) {
    const card = measured(selfBlock);
    currentAccount()
      .then(account => card.replaceChildren(profileSummary(account, {}, {})))
      .catch(() => card.replaceChildren());
  }

  if (view !== "notifications") checkNotices();
  document.addEventListener("visibilitychange", checkNotices);
  window.setInterval(checkNotices, 60000);

  switch (view) {
    case "notifications":
      notificationsPage();
      break;
    case "federated":
      // 32 a page: the federated timeline keeps 256 entries, eight pages.
      timelinePage("/api/v1/timelines/public", false, 32);
      break;
    case "groups":
      timelinePage("/api/v1/dasyure/groups", false);
      break;
    case "following":
      followingPage();
      break;
    case "followers":
      followersPage();
      break;
    case "follow-requests":
      followRequestsPage();
      break;
    case "bookmarks":
      timelinePage("/api/v1/bookmarks", false);
      break;
    case "admirations":
      timelinePage("/api/v1/dasyure/admirations", false);
      break;
    case "gallery":
      galleryPage();
      break;
    case "drafts":
      timelinePage("/api/v1/dasyure/drafts", false);
      break;
    case "scheduled":
      timelinePage("/api/v1/dasyure/scheduled", false);
      break;
    case "pinned":
      pinnedPage();
      break;
    case "followed-tags":
      followedTagsPage();
      break;
    case "discussions":
      discussionsPage();
      break;
    case "tag":
      forumOrTimeline(
        `/api/v1/timelines/tag/${encodeURIComponent(resource)}`,
        `/api/v1/dasyure/forum/tag/${encodeURIComponent(resource)}`,
        { tag: resource }
      );
      break;
    case "lists":
      listsPage();
      break;
    case "list":
      listPage();
      break;
    case "search":
      searchPage();
      break;
    case "status":
      statusPage();
      break;
    case "account":
      accountPage();
      break;
    default:
      forumOrTimeline(
        "/api/v1/timelines/home",
        "/api/v1/dasyure/forum/home",
        { withComposer: true }
      );
  }
})();
