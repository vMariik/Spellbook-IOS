#!/usr/bin/env python3
"""E-Hentai packs, split by kind so each can be picked on its own."""
import datetime, json, os, sys
sys.path.insert(0, os.path.dirname(__file__))
from publish_pack import subset, pack, PACKS, OUT

src = f'{PACKS}/ehentai.db'
typ = "(SELECT name FROM src.tags t WHERE t.url = a.url AND t.ns = 'type' LIMIT 1)"
groups = [
    ('ehentai-western', 'Western comics', True, f"{typ} = 'western'"),
    ('ehentai-cg', 'Artist & game CG sets', False, f"{typ} IN ('artistcg', 'gamecg')"),
    ('ehentai-doujin', 'Doujinshi & manga not on other sites', True, f"{typ} IN ('doujinshi', 'manga')"),
]
created = datetime.datetime.now(datetime.timezone.utc).isoformat()
for f in os.listdir(OUT):
    if f.startswith('ehentai'):
        os.remove(f'{OUT}/{f}')
entries = []
for pid, label, rec, where in groups:
    tmp = f'{PACKS}/{pid}.subset.db'
    n = subset(src, tmp, where)
    parts, size = pack(tmp, pid)
    os.remove(tmp)
    entries.append(dict(id=pid, host='e-hentai.org', label=label, parts=parts, bytes=size,
                        comics=n, created=created, recommended=rec))
    print(f'{pid}: {n} comics, {size / 1e6:.1f} MB in {len(parts)} part(s)', flush=True)
man_path = f'{OUT}/packs.json'
man = json.load(open(man_path))
man['packs'] = [p for p in man['packs'] if p['host'] != 'e-hentai.org'] + entries
json.dump(man, open(man_path, 'w'), indent=1)
