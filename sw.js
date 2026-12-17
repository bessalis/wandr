const CACHE = 'ferd-v13';
const ASSETS = [
  './',
  'index.html',
  'ferd.css?v=11',
  'manifest.json',
  'icons/apple-touch-icon.png',
  'icons/icon-192.png',
  'icons/icon-512.png',
  'https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3.10.0/dist/tabler-icons.min.css',
  'https://cdn.jsdelivr.net/npm/@tabler/icons-webfont@3.10.0/dist/fonts/tabler-icons.woff2'
];

self.addEventListener('install', e => {
  e.waitUntil(
    caches.open(CACHE)
      .then(c => c.addAll(ASSETS))
      .then(() => self.skipWaiting()) // Aktivera ny SW direkt
  );
});

self.addEventListener('activate', e => {
  e.waitUntil(
    caches.keys()
      .then(keys => Promise.all(
        keys.filter(k => k !== CACHE).map(k => caches.delete(k))
      ))
      .then(() => self.clients.claim()) // Ta över alla öppna flikar direkt
  );
});

self.addEventListener('fetch', e => {
  // Vädret och den delade resan ska aldrig ligga kvar i cachen
  if (e.request.method !== 'GET' || /(^|\.)(open-meteo\.com|supabase\.co)$/.test(new URL(e.request.url).hostname)) return;

  // Network-first för HTML — hämtar alltid senaste versionen om online
  if (e.request.mode === 'navigate' || e.request.url.endsWith('.html')) {
    e.respondWith(
      fetch(e.request)
        .then(response => {
          if (!response.ok) return response;
          const clone = response.clone();
          // Utan det som står efter ?, så att en inbjudan aldrig sparas
          caches.open(CACHE).then(c => c.put(e.request.url.split(/[?#]/)[0], clone));
          return response;
        })
        .catch(() => caches.match(e.request, { ignoreSearch: true }).then(hit => hit || caches.match('./')))
    );
    return;
  }

  // Cache-first för allt annat (ikoner, CSS, fonter)
  e.respondWith(
    caches.match(e.request).then(cached => {
      if (cached) return cached;
      return fetch(e.request).then(response => {
        if (!response || response.status !== 200) return response;
        const clone = response.clone();
        caches.open(CACHE).then(c => c.put(e.request, clone));
        return response;
      });
    })
  );
});
