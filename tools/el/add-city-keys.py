# Добавляет в паки ключи фраз города (tools/el/city-phrases.json — оба голоса) и слов для сборки чисел
# (tools/el/city-words.json — только Сабур/Крюков), у которых уже лежит mp3.
# python3 -I tools/el/add-city-keys.py
import json, os, re
root = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
ph = json.load(open(os.path.join(root, 'tools/el/city-phrases.json'), encoding='utf-8'))
wd = json.load(open(os.path.join(root, 'tools/el/city-words.json'), encoding='utf-8'))
for voice, js, var in (('kryukov', 'kryukov-pack.js', 'HASANATIKI_KRY'), ('ekaterina', 'ekaterina-pack.js', 'HASANATIKI_EKAT')):
    p = os.path.join(root, js)
    s = open(p, encoding='utf-8').read()
    m = re.match(r'^(\s*window\.' + var + r'=)(\{.*\})(;?\s*)$', s, re.S)
    d = json.loads(m.group(2))
    add = 0
    for x in ph + (wd if voice == 'kryukov' else []):
        if not os.path.exists(os.path.join(root, 'audio', voice, 'el', x['id'] + '.mp3')):
            continue
        for k in x['keys']:
            if d.get(k) != x['id']:
                d[k] = x['id']; add += 1
    open(p, 'w', encoding='utf-8').write(m.group(1) + json.dumps(d, ensure_ascii=False, separators=(',', ':')) + m.group(3))
    print(voice, 'добавлено ключей:', add)
# размеры изменённых файлов — в offline-pack.json
op_path = os.path.join(root, 'offline-pack.json')
op = json.load(open(op_path, encoding='utf-8'))
for f in op['files']:
    if f[0] in ('kryukov-pack.js', 'ekaterina-pack.js', 'index.html'):
        f[1] = os.path.getsize(os.path.join(root, f[0]))
json.dump(op, open(op_path, 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))
