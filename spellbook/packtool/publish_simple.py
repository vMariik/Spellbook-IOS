#!/usr/bin/env python3
"""Packs a crawled site from its pack db: publish_simple.py <id> <host> <label> <comics db>"""
import datetime, json, os, sys
sys.path.insert(0, os.path.dirname(__file__))
from publish_pack import pack, OUT

pid, host, label, src = sys.argv[1:5]
import sqlite3
n = sqlite3.connect(src).execute('SELECT COUNT(*) FROM articles').fetchone()[0]
for f in os.listdir(OUT):
    if f.startswith(pid + '.db.gz'):
        os.remove(f'{OUT}/{f}')
parts, size = pack(src, pid)
man_path = f'{OUT}/packs.json'
man = json.load(open(man_path))
man['packs'] = [p for p in man['packs'] if p['id'] != pid] + [dict(
    id=pid, host=host, label=label, parts=parts, bytes=size, comics=n,
    created=datetime.datetime.now(datetime.timezone.utc).isoformat(), recommended=True)]
json.dump(man, open(man_path, 'w'), indent=1)
print(f'{pid}: {n} comics, {size / 1e6:.1f} MB in {len(parts)} part(s)')
