#!/usr/bin/env python3
"""Turn a crawled site database into downloadable pack parts + packs.json.

usage: publish_pack.py SITE   (SITE: 8muses | nhentai | multporn | hentaifox | ehentai)
Outputs go to /home/claude/packs/out; push them with push_packs.sh.
"""
import datetime, gzip, json, os, shutil, sqlite3, sys

PACKS = '/home/claude/packs'
OUT = f'{PACKS}/out'
PART = 45 * 1024 * 1024

SITES = {
    '8muses': dict(host='8muses.com', split=False),
    'nhentai': dict(host='nhentai.net', split=True),
    'multporn': dict(host='multporn.net', split=False),
    'hentaifox': dict(host='hentaifox.com', split=True),
    'ehentai': dict(host='e-hentai.org', split=True),
    'hitomi': dict(host='hitomi.la', split=True, langs=['english', 'japanese', 'chinese', 'korean']),
}
LANGS = [('english', 'English', True), ('japanese', 'Japanese', False),
         ('chinese', 'Chinese', False), (None, 'Other languages', False)]


def subset(src, dst, where):
    if os.path.exists(dst):
        os.remove(dst)
    con = sqlite3.connect(dst)
    con.executescript('''
      CREATE TABLE articles(url TEXT PRIMARY KEY, title TEXT NOT NULL, title_lc TEXT NOT NULL,
        cover TEXT NOT NULL, detail INTEGER NOT NULL, ord INTEGER NOT NULL, dup TEXT NOT NULL);
      CREATE TABLE tags(url TEXT NOT NULL, ns TEXT NOT NULL, name TEXT NOT NULL, PRIMARY KEY(url, ns, name));
      CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT);''')
    con.execute('ATTACH DATABASE ? AS src', (src,))
    con.execute(f'INSERT INTO articles SELECT * FROM src.articles a WHERE {where}')
    con.execute('INSERT INTO tags SELECT t.* FROM src.tags t JOIN articles a ON a.url = t.url')
    n = con.execute('SELECT COUNT(*) FROM articles').fetchone()[0]
    con.commit()
    con.execute('DETACH DATABASE src')
    con.execute('VACUUM')
    con.close()
    return n


def pack(dbfile, pid):
    gz = f'{OUT}/{pid}.db.gz'
    with open(dbfile, 'rb') as f, gzip.open(gz, 'wb', compresslevel=7) as g:
        shutil.copyfileobj(f, g, 1 << 20)
    size = os.path.getsize(gz)
    parts = []
    with open(gz, 'rb') as f:
        i = 0
        while True:
            chunk = f.read(PART)
            if not chunk:
                break
            name = f'{pid}.db.gz.{i:03d}'
            with open(f'{OUT}/{name}', 'wb') as o:
                o.write(chunk)
            parts.append(name)
            i += 1
    os.remove(gz)
    return parts, size


def main(site):
    cfg = SITES[site]
    src = f'{PACKS}/{site}.db'
    os.makedirs(OUT, exist_ok=True)
    for f in os.listdir(OUT):
        if f.startswith(f'{site}-') or f.startswith(f'{site}.'):
            os.remove(f'{OUT}/{f}')
    created = datetime.datetime.now(datetime.timezone.utc).isoformat()
    lang_of = "(SELECT name FROM src.tags t WHERE t.url = a.url AND t.ns = 'language' AND name NOT IN ('translated','rewrite') LIMIT 1)"
    groups = []
    if cfg['split']:
        langs = LANGS
        if 'langs' in cfg:
            langs = [(l, l.capitalize(), l == 'english') for l in cfg['langs']] + [(None, 'Other languages', False)]
        named = [l for l, _, _ in langs if l]
        for lang, label, rec in langs:
            where = f"{lang_of} = '{lang}'" if lang else \
                f"COALESCE({lang_of}, '') NOT IN ({','.join(repr(x) for x in named)})"
            groups.append((f'{site}-{lang or "other"}', label, rec, where))
    else:
        groups.append((site, '', True, '1'))
    entries = []
    for pid, label, rec, where in groups:
        tmp = f'{PACKS}/{pid}.subset.db'
        n = subset(src, tmp, where)
        if n == 0:
            os.remove(tmp)
            continue
        parts, size = pack(tmp, pid)
        os.remove(tmp)
        entries.append(dict(id=pid, host=cfg['host'], label=label, parts=parts, bytes=size,
                            comics=n, created=created, recommended=rec))
        print(f'{pid}: {n} comics, {size / 1e6:.1f} MB in {len(parts)} part(s)')
    man_path = f'{OUT}/packs.json'
    man = json.load(open(man_path)) if os.path.exists(man_path) else {'version': 1, 'packs': []}
    man['packs'] = [p for p in man['packs'] if p['host'] != cfg['host']] + entries
    json.dump(man, open(man_path, 'w'), indent=1)


if __name__ == '__main__':
    main(sys.argv[1])
