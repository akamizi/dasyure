/* Dasyure service worker: caches public static assets only.
   Authenticated HTML, API responses and form posts always go to the network. */
"use strict";

const CACHE_NAME = "dasyure-static-v4";
const PRECACHE = [
  "/manifest.webmanifest",
  "/static/dasyure/default-icon.png",
  "/static/dasyure/icons/icon-192.png",
  "/static/dasyure/icons/apple-touch-icon.png",
  "/static/dasyure/ui.css",
  "/static/dasyure/theme.css",
  "/static/dasyure/theme.js",
  "/static/dasyure/ui.js",
  "/static/dasyure/emoji.js",
  "/static/dasyure/settings.js",
  "/static/dasyure/pwa.js",
  "/static/dasyure/viewer.js",
  "/static/semantic-ui/semantic.journal.min.css",
  "/static/dasyure/themes/pika.css",
  "/static/dasyure/themes/next.css",
  "/static/dasyure/themes/paper.css",
  "/static/dasyure/themes/modern.css",
  "/static/dasyure/themes/white.css"
];

self.addEventListener("install", (event) => {
  event.waitUntil(
    caches.open(CACHE_NAME)
      .then((cache) => cache.addAll(PRECACHE))
      .then(() => self.skipWaiting())
  );
});

self.addEventListener("activate", (event) => {
  event.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(
        keys
          .filter((key) => key.startsWith("dasyure-") && key !== CACHE_NAME)
          .map((key) => caches.delete(key))
      ))
      .then(() => self.clients.claim())
  );
});

self.addEventListener("fetch", (event) => {
  const request = event.request;
  if (request.method !== "GET") return;

  const url = new URL(request.url);
  if (url.origin !== self.location.origin) return;

  // Pages and API responses are private or live: never store them.
  if (request.mode === "navigate") return;
  if (!(url.pathname === "/manifest.webmanifest"
        || url.pathname.startsWith("/static/"))) {
    return;
  }

  const isVersioned = url.searchParams.has("v");
  event.respondWith((async () => {
    const cache = await caches.open(CACHE_NAME);
    const cached = await cache.match(request);
    if (isVersioned && cached) return cached;

    try {
      const response = await fetch(request);
      if (response && response.ok && response.type === "basic") {
        const copy = response.clone();
        cache.put(request, copy).catch(() => {});
      }
      return response;
    } catch (error) {
      if (cached) return cached;
      throw error;
    }
  })());
});

self.addEventListener("message", (event) => {
  if (event.data && event.data.type === "CLEAR_CACHES") {
    event.waitUntil(
      caches.keys().then((keys) => Promise.all(
        keys
          .filter((key) => key.startsWith("dasyure-"))
          .map((key) => caches.delete(key))
      ))
    );
  }
});
