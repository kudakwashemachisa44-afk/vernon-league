// Offline support: keeps the site's own files so the league pages still open with weak signal at the venue.
// Same-origin GET requests only, network first, saved copy as a fallback. League data (Supabase) is never cached here.
const CACHE = 'vmi-shell-v1';
const SHELL = ['./', 'index.html', 'app.js', 'system.js', 'config.js', 'manifest.webmanifest', 'icon-192.png', 'kbmedia-logo-128.png'];
self.addEventListener('install', e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll(SHELL)).then(() => self.skipWaiting())); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener('fetch', e => {
  const r = e.request, u = new URL(r.url);
  if (r.method !== 'GET' || u.origin !== location.origin) return;
  e.respondWith(fetch(r).then(res => { if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(r, copy)); } return res; })
    .catch(() => caches.match(r, {ignoreSearch: true}).then(m => m || caches.match('index.html'))));
});
