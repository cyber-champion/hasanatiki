"""Собирает фразы Сабура голосом Крюкова (ElevenLabs) в приложение.
Вход: папка с распакованными mp3 <id>.mp3 (из пакетов kry-el-NN.mp3, см. unpack ниже).
Выход: audio/kryukov/el/<id>.mp3 (моно 24 кГц 48 кбит/с, тишина обрезана), kryukov-pack.js, записи в offline-pack.json.
Запуск: python3 tools/el/build-kryukov.py <папка_пакетов> [kryukov|ekaterina]
ekaterina — те же фразы голосом Асаль (Екатерина): audio/ekaterina/el, ekaterina-pack.js, пакеты ekat-el-*."""
import sys,os,json,struct,subprocess,concurrent.futures as cf
root=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
src=sys.argv[1];V=sys.argv[2] if len(sys.argv)>2 else 'kryukov'
PFX,GL,PACK={'kryukov':(('kry-el-','kry-v4-','kry-v4b-'),'HASANATIKI_KRY','kryukov-pack.js'),'ekaterina':(('ekat-el-',),'HASANATIKI_EKAT','ekaterina-pack.js')}[V]
out=os.path.join(root,'audio',V,'el');os.makedirs(out,exist_ok=True)
raw=os.path.join(src,'_raw_'+V);os.makedirs(raw,exist_ok=True)
for f in sorted(os.listdir(src)):  # kry-v4-*, kry-v4b-* идут после kry-el-* и заменяют записи v2
    p=os.path.join(src,f)
    if not (f.startswith(PFX) and os.path.isfile(p)):continue
    b=open(p,'rb').read();n=struct.unpack('<I',b[:4])[0];idx=json.loads(b[4:4+n]);o=4+n
    for i,l in idx:
        open(os.path.join(raw,i+'.mp3'),'wb').write(b[o:o+l]);o+=l
keys=json.load(open(os.path.join(root,'tools','el','kryukov-keys.json'),encoding='utf-8'))
if V=='kryukov':
    # v4b: Алифба / 99 имён / 30 джуз / системные — только v4. Ключи старых v2-записей переходят на новый id, v2 удаляется.
    # Записи с флагом hold (арабские имена Аллаха) не подключаются: ждут проверки Зульфатом на слух.
    qb=json.load(open(os.path.join(root,'tools','el','queue-v4b.json'),encoding='utf-8'))
    held=set()  # hold снят 07.12: в открытых уроках запасного голоса быть не должно
    for e in qb:
        i,ok=e[0],e[3]
        if i in held:continue
        inh=[]
        for j in list(keys):
            if j!=i and ok in keys[j]:
                inh+=keys[j];del keys[j]
        keys[i]=sorted(set(keys.get(i,[])+inh+[ok]))
    for j in held:
        keys.pop(j,None)
    json.dump(keys,open(os.path.join(root,'tools','el','kryukov-keys.json'),'w',encoding='utf-8'),ensure_ascii=False,separators=(',',':'))
ids=[i for i in keys if os.path.exists(os.path.join(raw,i+'.mp3'))]
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__)))
import loud
def conv(i):
    loud.process(os.path.join(raw,i+'.mp3'),os.path.join(out,i+'.mp3'),trim=True)
for f in os.listdir(out):
    if f[:-4] not in keys:os.remove(os.path.join(out,f))  # устаревшие v2
with cf.ThreadPoolExecutor(8) as ex:list(ex.map(conv,ids))
pack={}
for i in ids:
    for k in keys[i]:pack[k]=i
js='window.'+GL+'='+json.dumps(pack,ensure_ascii=False,separators=(',',':'))+';\n'
open(os.path.join(root,PACK),'w',encoding='utf-8').write(js)
op=os.path.join(root,'offline-pack.json');off=json.load(open(op,encoding='utf-8'))
ent={n:s for n,s in off['files'] if not n.startswith('audio/'+V+'/el/') and n!=PACK}
ent[PACK]=len(js.encode())
for i in sorted(ids):ent['audio/'+V+'/el/'+i+'.mp3']=os.path.getsize(os.path.join(out,i+'.mp3'))
off['files']=list(ent.items())
open(op,'w',encoding='utf-8',newline='\n').write(json.dumps(off,ensure_ascii=False,separators=(',',':'))+'\n')
print('фраз:',len(ids),'из',len(keys),'ключей:',len(pack))
