// Печатает карту страниц мадинского мусхафа (Хафс, 604 страницы) для сур приложения: {"s:a":страница}
import {findPage} from "/tmp/tj/np/x_qm/package/dist/hafs.js";
const q=JSON.parse((await import("fs")).readFileSync("/home/claude/hasanatiki/q30.json","utf8"));
const out={};
for(const s of Object.keys(q))for(let a=1;a<=q[s].ar.length;a++)out[s+":"+a]=findPage(+s,a);
console.log(JSON.stringify(out));
