/* Cache the offline shell only; never cache authenticated API responses. */
const CACHE='preptrack-offline-shell-v1',ASSETS=['/offline.html','/pt-offline-store.js'];
self.addEventListener('install',e=>e.waitUntil(caches.open(CACHE).then(c=>c.addAll(ASSETS)).then(()=>self.skipWaiting())));
self.addEventListener('activate',e=>e.waitUntil(caches.keys().then(keys=>Promise.all(keys.filter(k=>k.startsWith('preptrack-offline-shell-')&&k!==CACHE).map(k=>caches.delete(k)))).then(()=>self.clients.claim())));
self.addEventListener('fetch',e=>{const u=new URL(e.request.url);if(e.request.method!=='GET'||u.origin!==self.location.origin)return;
 if(ASSETS.includes(u.pathname)&&!u.search){e.respondWith(caches.open(CACHE).then(async c=>(await c.match(u.pathname))||fetch(e.request)));return;}
 if(e.request.mode==='navigate'&&['/','/index.html'].includes(u.pathname)&&(!u.search||u.search==='?offlineReturn=1')){e.respondWith((async()=>{let timer;try{return await Promise.race([fetch(e.request),new Promise((_,reject)=>{timer=setTimeout(()=>reject(Error('Connection slow')),5000);})]);}catch{const cached=await caches.match('/offline.html');return cached||new Response('PrepTrack offline shell unavailable. Reconnect and try again.',{status:503});}finally{clearTimeout(timer);}})());}
});