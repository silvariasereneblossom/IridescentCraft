#!/usr/bin/env python3
"""Pack src/ into mek_walkable_cables-<version>.jar and put it into the three distros' mods/ folders.

    python build.py              build and deploy to the three distros (never to the live server)
    python build.py --out DIR    build into DIR only

Nothing is compiled: the mod is one coremod script. The version comes from src/META-INF/mods.toml. The jar is the same
byte for byte on every build. After a deploy: the custom-jar-release skill (manifest, markers, expected_state).
"""
import argparse, hashlib, io, os, re, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
MC = os.path.join(os.path.dirname(HERE), '.minecraft')
DISTROS = ('mods', 'server_distribution/mods', 'distribution/client/mods')
FILES = ('META-INF/mods.toml', 'META-INF/coremods.json', 'pack.mcmeta', 'mek_walkable.js')

ap = argparse.ArgumentParser()
ap.add_argument('--out')
args = ap.parse_args()

buf = io.BytesIO()
with zipfile.ZipFile(buf, 'w') as z:
    for name in FILES:
        with open(os.path.join(HERE, 'src', name), 'rb') as f:
            data = f.read().replace(b'\r\n', b'\n')
        if name.endswith('mods.toml'):
            version = re.search(rb'^version="([^"]+)"', data, re.M).group(1).decode()
        info = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
        info.create_system, info.external_attr = 3, 0o644 << 16
        z.writestr(info, data)        # stored: 3 kB, and no zlib version can change the bytes
jar = 'mek_walkable_cables-%s.jar' % version
for d in [args.out] if args.out else [os.path.join(MC, *p.split('/')) for p in DISTROS]:
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, jar), 'wb') as f:
        f.write(buf.getvalue())
    print('-> %s' % os.path.join(d, jar))
print('sha256 %s' % hashlib.sha256(buf.getvalue()).hexdigest())
