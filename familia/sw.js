const CACHE = 'dra-joice-familia-v2';
const SHELL = '/familia/';
const STATIC = new Set([SHELL, '/familia/icon-192.png', '/familia/icon-512.png', '/familia/icon-180.png', '/familia/icon-maskable-512.png', '/familia/manifest.webmanifest']);
self.addEventListener('install', e => { e.waitUntil(caches.open(CACHE).then(c => c.addAll([SHELL, '/familia/icon-192.png'])).then(() => self.skipWaiting())); });
self.addEventListener('activate', e => { e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k.startsWith('dra-joice-familia-') && k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim())); });
self.addEventListener('fetch', e => {
  const u = new URL(e.request.url);
  if (e.request.method !== 'GET' || u.origin !== location.origin || !u.pathname.startsWith('/familia/')) return;
  const navigation = e.request.mode === 'navigate';
  if (!navigation && (!STATIC.has(u.pathname) || u.search)) return;
  e.respondWith(fetch(e.request).then(r => {
    if (r.ok && !r.redirected && !u.search && STATIC.has(u.pathname)) {
      const copy = r.clone();
      e.waitUntil(caches.open(CACHE).then(c => c.put(u.pathname, copy)));
    }
    return r;
  }).catch(async () => {
    const cached = await caches.match(navigation ? SHELL : u.pathname, {cacheName:CACHE});
    return cached || new Response('Sem conexão. Tente novamente quando estiver online.', {status:503, headers:{'Content-Type':'text/plain; charset=utf-8'}});
  }));
});
