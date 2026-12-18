(() => {
  "use strict";

  if (!("serviceWorker" in navigator)) return;

  window.addEventListener("load", () => {
    navigator.serviceWorker.register("/sw.js", { scope: "/" })
      .catch(() => {});
  }, { once: true });

  // A last tab closing before navigation may not finish a server header:
  // tell the worker to drop its cache when the logout link is clicked.
  document.addEventListener("click", (event) => {
    const target = event.target;
    const anchor = target && target.closest
      ? target.closest("a[href$='/logout']")
      : null;
    if (!anchor) return;
    const controller = navigator.serviceWorker.controller;
    if (controller) {
      controller.postMessage({ type: "CLEAR_CACHES" });
    }
  });
})();
