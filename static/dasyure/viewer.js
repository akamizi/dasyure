/* A picture in a post opens large over the page.  It is a link to its file,
   so without this script, or with Ctrl held, the file itself opens. */
(() => {
  "use strict";

  function show(link, picture) {
    const dialog = document.createElement("dialog");
    dialog.className = "xeno-viewer";
    dialog.setAttribute("aria-label", picture.alt || "Picture");

    const large = document.createElement("img");
    large.src = link.href;
    large.alt = picture.alt;

    const close = document.createElement("button");
    close.type = "button";
    close.className = "xeno-viewer-close";
    close.setAttribute("aria-label", "Close");
    close.textContent = "\u00d7";

    dialog.append(large, close);
    dialog.addEventListener("click", () => dialog.close());
    dialog.addEventListener("close", () => dialog.remove());
    document.body.append(dialog);
    dialog.showModal();
  }

  document.addEventListener("click", event => {
    if (event.defaultPrevented || event.button !== 0
        || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) {
      return;
    }
    const link = event.target.closest(".xeno-media a, a.xeno-public-media");
    const picture = link && link.querySelector("img");
    if (!picture || typeof HTMLDialogElement !== "function") return;
    event.preventDefault();
    show(link, picture);
  });
})();
