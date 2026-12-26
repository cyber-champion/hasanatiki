// Проверяет исходник сайта и при необходимости собирает папку для публикации.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');

const args=process.argv.slice(2);
const value=name=>{const i=args.indexOf(name);return i<0?null:args[i+1]};
const root=path.resolve(value('--root')||path.join(__dirname,'..'));
const out=value('--stage')?path.resolve(value('--stage')):null;
const partial=args.includes('--metadata-only');
const read=p=>fs.readFileSync(path.join(root,p),'utf8');
const html=read('index.html');
const sw=read('sw.js');
const quran=JSON.parse(read('q30.json'));
const pack=JSON.parse(read('offline-pack.json'));
const manifest=JSON.parse(read('manifest.webmanifest'));

for(const [,script] of html.matchAll(/<script(?:\s[^>]*)?>([\s\S]*?)<\/script>/g))if(script.trim())new vm.Script(script);
new vm.Script(sw);
assert.equal(manifest.start_url,'./');
assert.ok(html.includes('function lessonAccount()'));
assert.ok(html.includes('rpc("lesson_done_once"'));
assert.ok(html.includes('rpc("duel_round_finish"'));
assert.ok(!html.includes('rpc("duel_create"'));
assert.ok(sw.includes('hs-offline-audio-v1'));
assert.ok(sw.includes('Content-Range'));
const counts=JSON.parse(html.match(/^var PLN=(.*);$/m)[1]);
const translationRanges=JSON.parse(html.match(/^var KULIEV_VERSES=(\{[\s\S]*?^\});/m)[1]);
assert.deepEqual(Object.keys(translationRanges),Object.keys(quran));
const kursiRange=JSON.parse(html.match(/^var KULIEV_AYAT_AL_KURSI=(.*);$/m)[1]);
assert.ok(kursiRange.length===2&&kursiRange.every(Number.isFinite)&&kursiRange[0]>0&&kursiRange[1]>kursiRange[0],'Границы перевода аята 2:255');
assert.equal(pack.version,1);
const files=new Map(pack.files);
assert.equal(files.size,pack.files.length,'Повтор в офлайн-пакете');
const expected=new Set(['audio/hm/002255.mp3','audio/h/002255.mp3']);
for(const [sura,d] of Object.entries(quran)){
  assert.equal(counts[sura],d.ar.length,sura);
  assert.equal(d.ar.length,d.ru.length,sura);
  assert.equal(d.ar.length,d.tj.length,sura);
  const ranges=translationRanges[sura];
  assert.equal(ranges.length,d.ar.length,'Таймкоды перевода суры '+sura);
  let lastTranslationEnd=0;
  for(const [start,end] of ranges){
    assert.ok(Number.isFinite(start)&&Number.isFinite(end)&&start>=lastTranslationEnd&&end>start,'Границы перевода суры '+sura);
    lastTranslationEnd=end;
  }
  d.ar.forEach((verse,i)=>{
    let prev=0;
    for(const [start,end,rule] of d.tj[i]){
      assert.ok(Number.isInteger(start)&&Number.isInteger(end)&&start>=prev&&end>start&&end<=verse.length,sura+':'+(i+1));
      assert.ok(Number.isInteger(rule)&&rule>=0&&rule<=17);
      prev=end;
    }
    const key=sura.padStart(3,'0')+String(i+1).padStart(3,'0');
    expected.add('audio/hm/'+key+'.mp3');
    expected.add('audio/h/'+key+'.mp3');
  });
}
assert.deepEqual(new Set([...files.keys()].filter(x=>/^audio\/(?:h|hm)\/\d{6}\.mp3$/.test(x))),expected);

// Check the actual text renderer and both page layouts against the verse data.
const sourceBetween=(start,end)=>html.slice(html.indexOf(start),html.indexOf(end,html.indexOf(start)));
const mushaf={QD:quran,esc:s=>s,store:{get:()=>1}};
vm.runInNewContext([
  sourceBetween('var MSHL=','var MSHLAND='),
  'var MSHW={};',
  sourceBetween('function mshWords(','function mshPaneLand('),
  sourceBetween('var TJN=','function tjLeg('),
  sourceBetween('function tjIzh(','function tjGen('),
].join('\n'),mushaf);
const withoutTags=s=>s.replace(/<[^>]+>/g,'');
const actualWords=[];
const expectedWords=[];
const verseEnds=[];
for(const [sura,d] of Object.entries(quran)){
  d.ar.forEach((verse,index)=>{
    const ayah=index+1;
    const words=mushaf.mshWords(sura,ayah).map(({s,e})=>verse.slice(s,e));
    assert.equal(words.join(' '),verse,`${sura}:${ayah}`);
    for(const word of words)expectedWords.push(`${sura}:${ayah} ${word}`);
    verseEnds.push(`${sura}:${ayah}`);
    assert.equal(withoutTags(mushaf.tjw(verse,d.tj[index])),verse);
  });
}
const actualEnds=[];
mushaf.MSHV.forEach((verses,page)=>{
  const lines=mushaf.MSHL[page].filter(line=>Array.isArray(line[0])).flat();
  const renderWords=segments=>segments.flatMap(([s,a,first,last])=>{
    const key=`${s}:${a}`;
    return Array.from({length:last-first+1},(_,i)=>`${key} ${withoutTags(mushaf.mshText(s,a,first+i,first+i))}`);
  });
  const words=renderWords(verses);
  assert.deepEqual([...words],[...renderWords(lines)],`Мусхаф, стр. ${mushaf.MSH[page][0]}`);
  actualWords.push(...words);
  for(const [s,a,first,last,end] of verses){
    if(end)actualEnds.push(`${s}:${a}`);
    const offsets=mushaf.mshWords(s,a);
    const text=quran[s].ar[a-1].slice(offsets[first].s,offsets[last].e);
    assert.equal(withoutTags(mushaf.mshText(s,a,first,last)),text);
  }
});
assert.deepEqual(actualWords,expectedWords);
assert.deepEqual(actualEnds,verseEnds);
assert.deepEqual([...mushaf.MSH.find(page=>page[0]===588)],[588,83,5,83,33]);

// A queue repeats the selected range, scores each full pass and stops after the last sura.
const scored=[];
const player={PLN:counts,PLSEQ:Object.keys(counts),store:{get:(key,value)=>value},
  plA:{},plFile:(sura,ayah)=>sura+':'+ayah,plRender(){},plPlay(){},
  plCounted:p=>scored.push(p.k)};
vm.runInNewContext([
  sourceBetween('function plCount(','function plVerseNumber('),
  sourceBetween('function plFirst(','function plSequenceOpen('),
  sourceBetween('function plNext(','// засчитать полное прослушивание'),
].join('\n'),player);
const settings=player.plRangeSettings('112','114',2,3,2,false);
assert.equal(settings.from,2);
assert.equal(settings.to,3);
const queue={settings,keys:['112','113','114'],index:0};
player.PL={sequence:queue,rep:1,times:2,translate:false};
player.plSequenceTrack(player.PL,0);
const finish=()=>{player.PL.a=player.PL.to;player.plNext()};
finish();
assert.equal(player.PL.k,'112');
finish();
assert.deepEqual([player.PL.k,player.PL.from,player.PL.to,player.PL.heard],['113',1,5,0]);
finish();finish();
assert.equal(player.PL.k,'114');
finish();finish();
assert.equal(player.PL.done,true);
assert.deepEqual(scored,['113','113','114','114']);
queue.settings.loop=true;
finish();
assert.deepEqual([player.PL.k,player.PL.from,player.PL.to,player.PL.done],['112',2,3,false]);

const narration=new Set([...files.keys()].filter(x=>/^audio\/voice\/[a-f0-9]{24}\.mp3$/.test(x)));
const demos=[...files.keys()].filter(x=>/^audio\/voice-demo\/(bogdan|dmitriy|ekaterina|oksana)-salam-v2\.mp3$/.test(x));
const arabic=new Set([...files.keys()].filter(x=>/^audio\/arabic\/(asma|dua)\/[a-z0-9_-]+\.(mp3|ogg|mp4)$/.test(x)));
const taharatAudio=new Set([...files.keys()].filter(x=>/^audio\/taharat\/[a-z0-9-]+\.mp3$/.test(x)));
if(files.has('taharat-voice.js')){
  const globals={window:{}};
  new vm.Script(read('taharat-course.js')).runInNewContext(globals);
  new vm.Script(read('taharat-voice.js')).runInNewContext(globals);
  const {HASANATIKI_TAHARAT:course,HASANATIKI_TAHARAT_VOICE:voice}=globals.window;
  assert.equal(files.get('taharat-voice.js'),Buffer.byteLength(read('taharat-voice.js')));
  assert.deepEqual(new Set([...Object.values(voice.ru),...Object.values(voice.dua)].map(r=>r[0])),taharatAudio);
  for(const lesson of course.les){
    const spoken=[lesson.tip,lesson.orderHint,...lesson.c.flatMap(card=>[card[1],card[2]]),
      ...lesson.q.flatMap(q=>[q[0],...q[1],q[3]])].filter(Boolean);
    for(const line of spoken){
      const range=voice.ru[line];
      assert.ok(range&&Number.isFinite(range[1])&&range[1]>=0&&range[2]>range[1],'Нет озвучки: '+line);
    }
    for(const card of lesson.c){
      if(card[3])assert.ok(voice.dua[card[3]]?.[0],'Нет арабской записи: '+card[1]);
      if(card[6])assert.ok(!card[6].some(text=>/^https?:/.test(text)),'Сноска должна быть видна в уроке');
    }
  }
}
const alphabetPreview='audio/elevenlabs/kryukov-alphabet-sample.mp3';
assert.ok(files.has(alphabetPreview),'Пробная запись алфавита входит в офлайн-пакет');
assert.equal([...files.keys()].filter(x=>x.endsWith('.mp3')).length,expected.size+narration.size+taharatAudio.size+demos.length+[...arabic].filter(x=>x.endsWith('.mp3')).length+1+[...files.keys()].filter(x=>/^audio\/(kryukov\/(letters|syl|ru|el|sura|write)|ekaterina(\/el)?)\/[0-9a-fn-]+\.mp3$/.test(x)).length);
assert.equal([...files.keys()].filter(x=>/^audio\/kryukov\/(letters|syl|ru)\//.test(x)).length,207,'Крюков: 28 букв, 84 слога, 93 фразы и 2 записи для «Заль» и «За»');
for(const path of ['audio/kryukov/letters/0632-2.mp3','audio/kryukov/ru/94.mp3'])assert.ok(files.has(path),'Запись Алифбы в офлайн-пакете: '+path);
for(const [v,gl] of [['kryukov','HASANATIKI_KRY'],['ekaterina','HASANATIKI_EKAT']]){if(!files.has(v+'-pack.js'))continue;const g={window:{}};new vm.Script(read(v+'-pack.js')).runInNewContext(g);const ids=new Set(Object.values(g.window[gl]));const pre='audio/'+v+'/el/';assert.deepEqual(ids,new Set([...files.keys()].filter(x=>x.startsWith(pre)).map(x=>x.slice(pre.length,-4))),v+': фразы приложения');assert.equal(files.get(v+'-pack.js'),Buffer.byteLength(read(v+'-pack.js')));}
if(files.has('arabic-pack.js')){
  const globals={window:{}};
  const script=read('arabic-pack.js');
  assert.equal(files.get('arabic-pack.js'),Buffer.byteLength(script));
  new vm.Script(script).runInNewContext(globals,{timeout:1000});
  const mapped=Object.values(globals.window.HASANATIKI_ARABIC).map(value=>typeof value==='string'?value:value.src);
  assert.deepEqual(new Set(mapped),arabic);
}
if(narration.size){
  const globals={window:{}};
  const voiceIndex=read('voice-pack.js');
  assert.equal(files.get('voice-pack.js'),Buffer.byteLength(voiceIndex));
  new vm.Script(voiceIndex).runInNewContext(globals,{timeout:1000});
  const voices=globals.window.HASANATIKI_VOICES;
  const speakers=globals.window.HASANATIKI_VOICE_SPEAKERS;
  if(speakers?.sab_alt==='ru_bogdan')assert.ok(demos.includes('audio/voice-demo/bogdan-salam-v2.mp3'));
  assert.ok(Object.keys(voices.sab).length>0&&Object.keys(voices.asl).length>0);
  if(voices.sab_alt||voices.asl_alt){
    assert.equal(demos.length,4);
    assert.deepEqual(new Set(Object.keys(voices.sab)),new Set(Object.keys(voices.sab_alt)));
    // Асаль озвучивает и реплики Сабура (основной голос), запасной голос Асаль — только свои
    for(const k of Object.keys(voices.asl_alt))assert.ok(Object.prototype.hasOwnProperty.call(voices.asl,k),'нет записи Асаль: '+k);
    if(args.includes('--require-full-asal')){
      assert.deepEqual(new Set(Object.keys(voices.asl_alt)),new Set(Object.keys(voices.asl)),
        'Оксана должна озвучивать все реплики, доступные для Екатерины');
    }
    for(const text of ['Найди букву Та','Как называется эта буква?','Собери слово из Корана'])assert.ok(voices.sab_alt[text],text);
  }
  assert.deepEqual(new Set(Object.values(voices).flatMap(entries=>Object.values(entries)).map(id=>'audio/voice/'+id+'.mp3')),narration);
}
for(const [p,bytes] of files){
  assert.ok(/^[a-z0-9][a-z0-9_.\/-]*$/i.test(p)&&!p.includes('..'),p);
  assert.ok(Number.isSafeInteger(bytes)&&bytes>=0,p);
  if(partial)continue;
  const f=fs.statSync(path.join(root,p));
  assert.ok(f.isFile()&&f.size>0,p);
  if(/\.(mp3|ogg|mp4)$/.test(p))assert.equal(f.size,bytes,p);
}
if(out){
  assert.ok(!partial,'Сборка требует все исходные файлы');
  const first=path.relative(root,out).split(path.sep)[0];
  assert.ok(path.relative(root,out)&&!['audio','fonts','em','em3','em3h','.github','.well-known'].includes(first),'Отдельная папка для сборки обязательна');
  const filesToCopy=[...files.keys(),'sw.js','offline-pack.json','.nojekyll','.well-known/assetlinks.json','hasanatiki.apk'];
  for(const p of filesToCopy){
    const src=path.join(root,p);
    if(!fs.existsSync(src)){assert.ok(p==='hasanatiki.apk'||p==='.well-known/assetlinks.json'||p==='.nojekyll',p);continue}
    const dst=path.join(out,p);
    fs.mkdirSync(path.dirname(dst),{recursive:true});
    fs.copyFileSync(src,dst);
  }
}
console.log('Проверка пройдена: '+Object.keys(quran).length+' сур, '+expected.size+' коранических MP3, '+narration.size+' записей уроков, '+files.size+' файлов.');
