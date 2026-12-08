/* Пакетная выгрузка озвучки ElevenLabs одним файлом.
 *
 * Запускать в браузере на вкладке elevenlabs.io (javascript_tool).
 * Перед запуском: window.__CLIPS = [{name:"nm-31.mp3", url:"<preview_url из creative_get_generations>"}, ...]
 * Скрипт скачивает все клипы, собирает ОДИН zip (без сжатия, mp3 уже сжат) и сохраняет в «Загрузки» браузера
 * (у Зульфата это D:\Codex\Хасанатики ElevenLabs\). Дальше: device_stage_files → tools/el/unpack.py.
 * Имена внутри архива = поле name; по ним unpack.py понимает, что это за фраза.
 */
(function (root) {
  var T = null;
  function crcTable() {
    if (T) return T;
    T = new Uint32Array(256);
    for (var n = 0; n < 256; n++) {
      var c = n;
      for (var k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
      T[n] = c >>> 0;
    }
    return T;
  }
  function crc32(u8) {
    var t = crcTable(), c = 0xffffffff;
    for (var i = 0; i < u8.length; i++) c = t[(c ^ u8[i]) & 255] ^ (c >>> 8);
    return (c ^ 0xffffffff) >>> 0;
  }
  function utf8(s) {
    return typeof TextEncoder !== "undefined" ? new TextEncoder().encode(s) : Uint8Array.from(Buffer.from(s, "utf8"));
  }
  // entries: [{name:string, data:Uint8Array}] → Uint8Array (zip, method 0 = store, UTF-8 имена)
  function buildZip(entries) {
    var parts = [], central = [], offset = 0;
    function u16(v) { return [v & 255, (v >>> 8) & 255]; }
    function u32(v) { return [v & 255, (v >>> 8) & 255, (v >>> 16) & 255, (v >>> 24) & 255]; }
    entries.forEach(function (e) {
      var name = utf8(e.name), crc = crc32(e.data), size = e.data.length;
      var local = [].concat(u32(0x04034b50), u16(20), u16(0x0800), u16(0), u16(0), u16(0x21),
        u32(crc), u32(size), u32(size), u16(name.length), u16(0));
      var lh = new Uint8Array(local.length + name.length);
      lh.set(local, 0); lh.set(name, local.length);
      parts.push(lh, e.data);
      var cd = [].concat(u32(0x02014b50), u16(20), u16(20), u16(0x0800), u16(0), u16(0), u16(0x21),
        u32(crc), u32(size), u32(size), u16(name.length), u16(0), u16(0), u16(0), u16(0), u32(0), u32(offset));
      var ch = new Uint8Array(cd.length + name.length);
      ch.set(cd, 0); ch.set(name, cd.length);
      central.push(ch);
      offset += lh.length + size;
    });
    var cdSize = central.reduce(function (a, b) { return a + b.length; }, 0);
    var end = new Uint8Array([].concat(u32(0x06054b50), u16(0), u16(0), u16(entries.length), u16(entries.length),
      u32(cdSize), u32(offset), u16(0)));
    var all = parts.concat(central, [end]);
    var total = all.reduce(function (a, b) { return a + b.length; }, 0);
    var out = new Uint8Array(total), p = 0;
    all.forEach(function (b) { out.set(b, p); p += b.length; });
    return out;
  }
  root.buildZip = buildZip;
  if (typeof module !== "undefined" && module.exports) module.exports = { buildZip: buildZip, crc32: crc32 };

  if (typeof window === "undefined" || !window.__CLIPS) return;
  var clips = window.__CLIPS, got = [], bad = [];
  window.__ZIP_STATUS = "качаю 0/" + clips.length;
  (async function () {
    for (var i = 0; i < clips.length; i++) {
      try {
        var r = await fetch(clips[i].url);
        if (!r.ok) throw new Error("HTTP " + r.status);
        got.push({ name: clips[i].name, data: new Uint8Array(await r.arrayBuffer()) });
      } catch (e) { bad.push(clips[i].name + ": " + e.message); }
      window.__ZIP_STATUS = "качаю " + (i + 1) + "/" + clips.length;
    }
    var zip = buildZip(got);
    var blob = new Blob([zip], { type: "application/zip" });
    var a = document.createElement("a");
    a.href = URL.createObjectURL(blob);
    a.download = window.__ZIP_NAME || "elevenlabs-batch.zip";
    document.body.appendChild(a);
    a.click(); // если браузер не засчитал клик скриптом — вкладка покажет кнопку #dlb (см. ПОТОК.md)
    window.__ZIP_STATUS = "готово: " + got.length + " файлов, " + zip.length + " байт" + (bad.length ? "; ошибки: " + bad.join(" | ") : "");
    window.__ZIP_BLOB_URL = a.href;
  })();
})(typeof window !== "undefined" ? window : globalThis);
