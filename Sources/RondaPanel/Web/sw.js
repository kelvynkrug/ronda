'use strict';
// Guarda só a casca, para o app abrir e dizer que o Mac não responde. Nenhum dado do Mac passa por aqui.
const CASCA = 'ronda-casca', ARQUIVOS = ['/', '/app.css', '/desenho.js', '/telas.js', '/movimento.js', '/app.js', '/app.webmanifest', '/icon-180.png'];

self.addEventListener('install', e => e.waitUntil(caches.open(CASCA).then(c => c.addAll(ARQUIVOS)).then(() => self.skipWaiting())));
self.addEventListener('activate', e => e.waitUntil(self.clients.claim()));
self.addEventListener('fetch', e => {
  if (e.request.method !== 'GET' || !ARQUIVOS.includes(new URL(e.request.url).pathname)) return;
  e.respondWith((async () => {
    const casca = await caches.open(CASCA);
    try {
      const nova = await fetch(e.request, { signal: AbortSignal.timeout(4000) });
      if (nova.ok) { await casca.put(e.request, nova.clone()); return nova; }
    } catch { /* sem rede vale a guardada */ }
    return await casca.match(e.request) || Response.error();
  })());
});
