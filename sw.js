// Opens the app quickly and shows it even on a weak connection. Data always comes live from Supabase.
const CACHE='yth-1';
self.addEventListener('install',()=>self.skipWaiting());
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(k=>Promise.all(k.filter(x=>x!==CACHE).map(x=>caches.delete(x)))).then(()=>self.clients.claim())));
self.addEventListener('fetch',e=>{
  const r=e.request, u=new URL(r.url); if(r.method!=='GET') return;
  const own=u.origin===location.origin, lib=u.hostname==='cdn.jsdelivr.net'; if(!own&&!lib) return;
  const save=x=>{ if(x.ok){ const c=x.clone(); caches.open(CACHE).then(k=>k.put(own&&r.mode==='navigate'?'./':r,c)) } return x };
  // the app page: newest version first, saved copy when offline. Libraries are pinned versions: saved copy first.
  e.respondWith(own?fetch(r).then(save).catch(()=>caches.match(r.mode==='navigate'?'./':r).then(x=>x||Response.error())):caches.match(r).then(x=>x||fetch(r).then(save)));
});
