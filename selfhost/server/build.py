"""Assemble a small relay from a clean upstream checkout. Never edit upstream."""
from pathlib import Path
import os
import re
import shutil
import sys

ROOT = Path(__file__).resolve().parents[2]
UP = ROOT / 'tools/pair_relay'
FINGERPRINT = '7E:8F:22:DA:E6:EB:81:12:C6:99:63:C8:30:72:CD:0A:77:80:1D:8F:0F:B0:99:DA:1A:7B:5B:7E:24:2A:BF:FB'


def build(out):
    host = os.environ['FRIDOU_HOST']
    directory = os.environ.get('FRIDOU_DIRECTORY', host)
    if not all(re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9.-]+[A-Za-z]', value)
               for value in (host, directory)):
        raise ValueError('Expected bare host and directory names')
    out.mkdir(parents=True, exist_ok=True)
    for name in ('ai_link.py', 'assist_link.py', 'play_link.py'):
        shutil.copyfile(UP / name, out / name)

    relay = (UP / 'relay.py').read_text('utf8')
    for old, new in [
        ('SYNC_MAX_DEVICES = 4 ', 'SYNC_MAX_DEVICES = 0 '),
        ('if h not in live and len(live) >= SYNC_MAX_DEVICES:',
         'if SYNC_MAX_DEVICES > 0 and h not in live and len(live) >= SYNC_MAX_DEVICES:'),
        ('VAULT_MAX_TOTAL = 2 * 1024 * 1024 * 1024', 'VAULT_MAX_TOTAL = 128 * 1024 * 1024'),
        ('"package_name": "com.nox.nox_iptv"', '"package_name": "fr.fridou.tv"'),
        ('"C9:2A:34:6A:C5:B6:19:1A:37:3B:35:72:FA:0F:BD:72:"\n'
         '            "AB:DD:5F:64:DB:49:7B:D3:21:61:7B:8C:C4:56:24:31"', f'"{FINGERPRINT}"'),
    ]:
        if relay.count(old) != 1:
            raise RuntimeError(f'Review the upstream relay before deploying: {old}')
        relay = relay.replace(old, new)
    (out / 'relay.py').write_text(relay, encoding='utf8', newline='\n')
    for src in (UP / 'sync.html', ROOT / 'assets/pair/pair.html'):
        page = src.read_text('utf8').replace('VesperTV', 'Fridou TV')
        page = page.replace('scheme=vespertv;package=com.nox.nox_iptv', 'scheme=fridoutv;package=fr.fridou.tv')
        page = page.replace('vespertv.app', host)
        if src.name == 'sync.html':
            start = page.index('No Fridou TV')
            end = page.index('It works', start)
            page = page[:start] + 'Keep this code private. ' + page[end:]
        # The app header and URL paths are wire protocol, not branding.
        page = page.replace('X-Fridou TV-App', 'X-VesperTV-App')
        (out / src.name).write_text(page, encoding='utf8', newline='\n')
    for config in ('http.conf', 'https.conf', 'fridoutv.service'):
        (out / config).write_text(Path(__file__).with_name(config).read_text('utf8').replace(
            '@HOST@', host).replace('@DIRECTORY@', directory),
                                   encoding='utf8', newline='\n')


if __name__ == '__main__':
    build(Path(sys.argv[1]))
