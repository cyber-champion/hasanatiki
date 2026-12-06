"""Собирает фразы Сабура голосом Крюкова (ElevenLabs) в приложение.
Вход: папка с распакованными mp3 <id>.mp3 (из пакетов kry-el-NN.mp3, см. unpack ниже).
Выход: audio/kryukov/el/<id>.mp3 (моно 24 кГц 48 кбит/с, тишина обрезана), kryukov-pack.js, записи в offline-pack.json.
Запуск: python3 tools/el/build-kryukov.py <папка_пакетов_или_mp3>"""
import sys,os,json,struct,subprocess,concurrent.futures as cf
root=os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
src=sys.argv[1];out=os.path.join(root,'audio','kryukov','el');os.makedirs(out,exist_ok=True)
raw=os.path.join(src,'_raw');os.makedirs(raw,exist_ok=True)
for f in sorted(os.listdir(src)):
    p=os.path.join(src,f)
    if not (f.startswith('kry-el-') and os.path.isfile(p)):continue
    b=open(p,'rb').read();n=struct.unpack('<I',b[:4])[0];idx=json.loads(b[4:4+n]);o=4+n
    for i,l in idx:
        open(os.path.join(raw,i+'.mp3'),'wb').write(b[o:o+l]);o+=l
keys=json.load(open(os.path.join(root,'tools','el','kryukov-keys.json'),encoding='utf-8'))
ids=[i for i in keys if os.path.exists(os.path.join(raw,i+'.mp3'))]
def conv(i):
    dst=os.path.join(out,i+'.mp3')
    if os.path.exists(dst):return
    af='silenceremove=start_periods=1:start_threshold=-45dB,areverse,silenceremove=start_periods=1:start_threshold=-45dB,areverse,adelay=60:all=1,apad=pad_dur=0.12'
    subprocess.run(['ffmpeg','-v','error','-y','-i',os.path.join(raw,i+'.mp3'),'-af',af,'-map_metadata','-1','-ac','1','-ar','24000','-b:a','48k',dst],check=True)
with cf.ThreadPoolExecutor(8) as ex:list(ex.map(conv,ids))
pack={}
for i in ids:
    for k in keys[i]:pack[k]=i
js='window.HASANATIKI_KRY='+json.dumps(pack,ensure_ascii=False,separators=(',',':'))+';\n'
open(os.path.join(root,'kryukov-pack.js'),'w',encoding='utf-8').write(js)
op=os.path.join(root,'offline-pack.json');off=json.load(open(op,encoding='utf-8'))
ent={n:s for n,s in off['files'] if not n.startswith('audio/kryukov/el/') and n!='kryukov-pack.js'}
ent['kryukov-pack.js']=len(js.encode())
for i in sorted(ids):ent['audio/kryukov/el/'+i+'.mp3']=os.path.getsize(os.path.join(out,i+'.mp3'))
off['files']=list(ent.items())
open(op,'w',encoding='utf-8',newline='\n').write(json.dumps(off,ensure_ascii=False,separators=(',',':'))+'\n')
print('фраз:',len(ids),'из',len(keys),'ключей:',len(pack))
