# Раскладка строк мадинского мусхафа (15 строк на странице) для страниц, которые есть в приложении.
# Источник: npm-пакет quran-qcf4 (pages/NNN.json). Слова аята выравниваются по порядку со словами q30.json.
# Выход: JS-массив MSHL (в том же порядке, что MSH в index.html): строка = ["h",сура] | ["b"] | [[сура,аят,слово_от,слово_до,маркер_конца_аята],...]
import json,sys,re
QCF=sys.argv[1] if len(sys.argv)>1 else '/tmp/tj/np/x_qcf/package'
pages=[1]+list(range(562,605))
out=[]
for p in pages:
    d=json.load(open('%s/pages/%03d.json'%(QCF,p)));pl=[]
    for L in d['lines']:
        ws=L['words'];t=ws[0]['type']
        if t=='surah_header': pl.append(["h",ws[0]['sura']]);continue
        if t=='bismillah': pl.append(["b"]);continue
        segs=[]
        for w in ws:
            if w['type']=='quarter' or w['text'].startswith('#'): continue
            s,a=map(int,w['verse_key'].split(':'))
            if w['type']=='end':
                if segs and segs[-1][0]==s and segs[-1][1]==a: segs[-1][4]=1
                continue
            i=w['position']-1
            # позиции в слоях могут считать значки как слова; выравниваем по числу «настоящих» слов ниже
            if segs and segs[-1][0]==s and segs[-1][1]==a and segs[-1][3]==i-1 and not segs[-1][4]: segs[-1][3]=i
            else: segs.append([s,a,i,i,0])
        pl.append(segs)
    out.append(pl)
print(json.dumps(out,separators=(',',':')))
