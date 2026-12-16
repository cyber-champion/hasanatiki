// Хасанатики — материалы для офлайна и пуш-уведомления.
var CACHE = "hs-v1";
var SHELL_TIMEOUT = 20000;
var NAV_CACHE_WAIT = 3500;
var OFF_FILES = "hs-offline-files-v1";
var OFF_AUDIO = "hs-offline-audio-v1";
var CORE=["index.html","config.js","voice-pack.js","kryukov-pack.js","ekaterina-pack.js","arabic-pack.js","family-lessons.js","taharat-course.js","taharat-voice.js","lesson-date.js","family.css","q30.json","manifest.webmanifest","offline-pack.json",
  "fonts/nunito.woff","fonts/hafs.woff","fonts/sch.woff","fonts/sch-b.woff","fonts/ruqaa.woff",
  "icon-192.png","icon-512.png","apple-touch-icon.png","app-icons/appearance.js?v=2"].concat(
  ["night","book","pattern","asal","sabur","duo","honey","desert","garden","star","badge"].flatMap(function(id){
    return ["manifest-"+id+".webmanifest","app-icons/"+id+"-192.png"];
  })
);
var LETTERS=Array.from("ابتثجحخدذرزسشصضطظعغفقكلمنهوي",function(c){
  return "audio/ab/recorded/"+c.charCodeAt(0).toString(16).padStart(4,"0")+".wav";
});
var START_AUDIO=LETTERS.concat(["bogdan","dmitriy","ekaterina","oksana"].map(function(name){
  return "audio/voice-demo/"+name+"-salam-v2.mp3";
}));
self.addEventListener("install", function(e){
  e.waitUntil((async function(){
    try{
      var cache=await caches.open(CACHE);
      var audio=await caches.open(OFF_AUDIO);
      await Promise.allSettled(CORE.concat(START_AUDIO).map(async function(path){
        var url=new URL(path,self.registration.scope).href;
        var ctrl=new AbortController(),timer=setTimeout(function(){ctrl.abort()},path==="index.html"?SHELL_TIMEOUT:4500);
        try{
          var response=await fetch(url,{cache:"reload",signal:ctrl.signal});
          if(response.ok)await (START_AUDIO.indexOf(path)>=0?audio:cache).put(url,response);
        }finally{clearTimeout(timer)}
      }));
    }finally{await self.skipWaiting()}
  })());
});
self.addEventListener("activate", function (e) { e.waitUntil(self.clients.claim()); });

async function audioResponse(request) {
  var full, cache;
  try { cache = await caches.open(OFF_AUDIO); full = await cache.match(request.url); }
  catch (e) { return fetch(request); }
  if (!full) {
    // Первое прослушивание: скачиваем файл целиком один раз и оставляем в телефоне — дальше без трафика.
    try {
      var net = await fetch(request.url);
      if (net.ok && net.status === 200) { await cache.put(request.url, net.clone()); full = net; }
      else return fetch(request);
    } catch (e) { return fetch(request); }
  }
  return sliceAudio(full, request);
}

// Русский перевод (Кулиев) — один mp3 на суру с чужого сайта: сохраняем целиком после первого прослушивания.
var EXT_AUDIO = "hs-ext-audio-v1";
async function extAudioResponse(request, url) {
  var key = url.origin + url.pathname, cache, full;
  try { cache = await caches.open(EXT_AUDIO); full = await cache.match(key); } catch (e) { return fetch(request); }
  if (!full) {
    try {
      var net = await fetch(key, { mode: "cors" });
      if (net.ok && net.status === 200) { await cache.put(key, net.clone()); full = net; }
      else return fetch(request);
    } catch (e) { return fetch(request); }
  }
  return sliceAudio(full, request);
}

async function sliceAudio(full, request) {
  var range = request.headers.get("Range");
  if (!range) return full;
  var blob = await full.blob();
  var m = /^bytes=(\d*)-(\d*)$/i.exec(range.trim());
  var start = m && m[1] ? Number(m[1]) : 0;
  var end = m && m[2] ? Number(m[2]) : blob.size - 1;
  if (m && !m[1] && m[2]) {
    start = Math.max(0, blob.size - end);
    end = blob.size - 1;
  }
  if (!m || (!m[1] && !m[2]) || !Number.isSafeInteger(start) ||
      !Number.isSafeInteger(end) || start >= blob.size || end < start) {
    return new Response(null, {status:416, headers:{"Content-Range":"bytes */" + blob.size}});
  }
  end = Math.min(end, blob.size - 1);
  return new Response(blob.slice(start, end + 1), {status:206, headers:{
    "Content-Type":full.headers.get("Content-Type") || (/\.wav$/i.test(new URL(request.url).pathname)?"audio/wav":"audio/mpeg"),
    "Accept-Ranges":"bytes", "Content-Length":String(end-start+1),
    "Content-Range":"bytes " + start + "-" + end + "/" + blob.size
  }});
}

self.addEventListener("fetch", function (e) {
  var r = e.request, url = new URL(r.url), scope = self.registration.scope;
  if (r.method === "GET" && url.hostname === "s2.musulmanin.com" && /^\/quran-rus\/quran-rus\/(?:001|06[7-9]|0[7-9]\d|10\d|11[0-4])\.mp3$/.test(url.pathname)) {   // только короткие суры (Фатиха, 67–114)
    e.respondWith(extAudioResponse(r, url));
    return;
  }
  if (r.method !== "GET" || url.origin !== self.location.origin || !url.href.startsWith(scope)) return;
  var path = url.pathname.slice(new URL(scope).pathname.length);
  if (/^audio\/(?:(?:(?:h|hm)\/\d{6}|voice\/[a-f0-9]{24}|voice-demo\/[a-z]+(?:-salam(?:-v2)?)?)\.mp3|arabic\/(?:asma|dua)\/[a-z0-9_-]+\.(?:mp3|ogg|mp4))$/.test(path) || /^audio\/taharat\/[a-z0-9-]+\.mp3$/.test(path) || LETTERS.indexOf(path)>=0) {
    e.respondWith(audioResponse(r));
    return;
  }
  if (/\.(?:apk|mp3)$/i.test(path)) return;
  // Read only public site resources on this origin. Supabase requests bypass the worker.
  var fresh = r.mode === "navigate" || /\/$|\.html$|\.json$|\.webmanifest$|sw\.js$|config\.js$|\/app-icons\/appearance\.js$/.test(url.pathname);
  var shell=r.mode==="navigate"||path==="index.html";
  var controller=new AbortController();
  var timer=setTimeout(function(){controller.abort()},shell?SHELL_TIMEOUT:9000);
  var network=fetch(r,{cache:fresh?"no-cache":r.cache,signal:controller.signal})
    .then(async function(res){
      if(shell&&res.ok)await res.clone().arrayBuffer();
      return res;
    })
    .finally(function(){clearTimeout(timer)});
  var cached=(async function(){
    try{
      var appCache=await caches.open(CACHE),pack=await caches.open(OFF_FILES);
      var options={ignoreSearch:true};
      var hit=r.mode==="navigate"&&(path===""||path==="index.html")?await appCache.match(scope+"index.html"):null;
      hit=hit||await appCache.match(r,options)||await pack.match(r,options);
      if(!hit&&r.mode==="navigate"){
        hit=await appCache.match(scope+"index.html")||await appCache.match(scope)||
            await pack.match(scope+"index.html");
      }
      return hit;
    }catch(e){return null}
  })();
  var save=network.then(async function(res){
    if(res.status!==200)return;
    var copy=res.clone();
    var target=r.mode==="navigate"&&(path===""||path==="index.html")?scope+"index.html":r;
    var cache=await caches.open(CACHE);
    await cache.put(target,copy);
  }).catch(function(){});
  e.waitUntil(save);
  e.respondWith((async function(){
    var hit=await cached;
    var online=network.then(function(res){return res.status>=500?null:res},function(){return null});
    if(hit&&(r.mode==="navigate"||CORE.indexOf(path)>=0)){
      var first=await Promise.race([online,new Promise(function(resolve){setTimeout(function(){resolve(null)},r.mode==="navigate"||/-pack\.js$/.test(path)?NAV_CACHE_WAIT:1200)})]);
      return first||hit;
    }
    return await online||hit||Response.error();
  })());
});
self.addEventListener("push", function (e) {
  var d = {};
  try { d = e.data ? e.data.json() : {}; } catch (x) { d = { body: e.data ? e.data.text() : "" }; }
  e.waitUntil(self.registration.showNotification(d.title || "Хасанатики", {
    body: d.body || "", icon: "notify-icon.png", badge: "badge.png", tag: d.tag, renotify: !!d.tag,
    vibrate: [200, 100, 200], silent: false, data: { url: d.url || "./" }
  }));
});
self.addEventListener("notificationclick", function (e) {
  e.notification.close();
  var url = new URL((e.notification.data && e.notification.data.url) || "./", self.registration.scope).href;
  e.waitUntil(self.clients.matchAll({ type: "window", includeUncontrolled: true }).then(function (ws) {
    for (var i = 0; i < ws.length; i++) {
      if (ws[i].url.split("#")[0] === url.split("#")[0] && "focus" in ws[i]) {
        ws[i].postMessage({ go: url.split("#")[1] || "" });
        return ws[i].focus();
      }
    }
    return self.clients.openWindow(url);
  }));
});
