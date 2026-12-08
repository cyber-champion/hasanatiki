#!/usr/bin/env python3
"""Распаковка пакета озвучки из zip-download.js в репозиторий.

python3 -I tools/el/unpack.py <batch.zip> [--no-trim]

Имя файла внутри архива = путь назначения в репозитории (например audio/kryukov/ru/60.mp3,
audio/arabic/dua/namaz-x.mp3). Каждый клип нормализуется (tools/el/loud.py, −19 LUFS), записывается
по этому пути, размер заносится в offline-pack.json. Ключи (KRY_RU, arabic-pack.js) добавляются отдельно.
"""
import json, os, re, sys, tempfile, zipfile
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from loud import process

ROOT = os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', '..'))
OK = re.compile(r'^audio/[\w\-./]+\.mp3$')

def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    trim = '--no-trim' not in sys.argv
    z = zipfile.ZipFile(args[0])
    op_path = os.path.join(ROOT, 'offline-pack.json')
    op = json.load(open(op_path, encoding='utf-8'))
    idx = {f[0]: i for i, f in enumerate(op['files'])}
    tmp = tempfile.mkdtemp()
    for n in z.namelist():
        if not OK.match(n) or '..' in n:
            print('пропуск (недопустимое имя):', n); continue
        src = os.path.join(tmp, os.path.basename(n))
        open(src, 'wb').write(z.read(n))
        dst = os.path.join(ROOT, n)
        os.makedirs(os.path.dirname(dst), exist_ok=True)
        process(src, dst, trim)
        size = os.path.getsize(dst)
        if n in idx: op['files'][idx[n]][1] = size
        else: op['files'].append([n, size]); idx[n] = len(op['files']) - 1
        print('ok', n, size)
    json.dump(op, open(op_path, 'w', encoding='utf-8'), ensure_ascii=False, separators=(',', ':'))

main()
