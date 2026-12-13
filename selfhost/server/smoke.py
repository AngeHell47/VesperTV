"""Disposable fixtures only. Test a prepared local directory or a live HTTPS origin."""
import json
from pathlib import Path
import secrets
import sys
import tempfile
import threading
import urllib.error
import urllib.request

sys.path.append(str(Path(__file__).resolve().parents[2] / 'tools/pair_relay'))
from smoke_sync import smoke_play


def smoke(base):
    url = base + '/api/sync/' + secrets.token_urlsafe(24)
    token = secrets.token_urlsafe(32)
    ids = [secrets.token_urlsafe(20) for _ in range(8)]
    blob = b'\x01' + secrets.token_bytes(32767)

    def request(method, data=None, *, suffix='', **headers):
        req = urllib.request.Request(url + suffix, data=data, method=method, headers={
            'X-VesperTV-App': '1', 'X-Vault-Token': token, 'X-Sync-Device': ids[0], **headers})
        try:
            resp = urllib.request.urlopen(req, timeout=65)
        except urllib.error.HTTPError as error:
            resp = error
        with resp:
            return resp.code, resp.headers, resp.read()

    assert request('PUT', blob, **{'If-Match': '"0"'})[0] == 204
    try:
        for device in ids:
            assert request('GET', **{'X-Sync-Device': device})[2] == blob
        assert request('GET', **{'If-None-Match': '"1"'})[0] == 304
        assert request('PUT', blob, **{'If-Match': '"0"'})[0] == 412
        assert request('PUT', blob, **{'If-Match': '"1"', 'X-Sync-Device': ids[7]})[0] == 204
        assert request('GET', suffix='/devices', **{'X-Vault-Token': 'b' * 40})[0] == 403
        slots = json.loads(request('GET', suffix='/devices', **{'X-Sync-Device': ids[6]})[2])
        assert slots['max'] == 0 and len(slots['devices']) == len(ids)
        target = next(d['id'] for d in slots['devices'] if d['you'])
        assert request('DELETE', suffix='/devices/' + target)[0] == 204
        assert request('GET', **{'X-Sync-Device': ids[6]})[1]['X-Sync-Error'] == 'device-removed'
        smoke_play(request, tv=ids[0], phone=ids[1])
        assert request('PUT', blob, **{'If-Match': '"2"', 'X-Sync-Revoke': '1'})[0] == 204
        assert request('PUT', blob, **{'If-Match': '"3"'})[0] == 410
    finally:
        assert request('DELETE')[0] == 204
    assert request('GET')[0] == 404
    print('OK: 8 devices, read/write, ETags, auth, removal, Play on TV, reset, cleanup')


if __name__ == '__main__':
    target = sys.argv[1]
    if target.startswith('https://'):
        smoke(target.rstrip('/'))
    else:
        sys.path.insert(0, str(Path(target).resolve()))
        import relay
        with tempfile.TemporaryDirectory() as tmp:
            relay.VAULT_DIR = tmp
            relay.REQUIRE_DEVICE = relay.REQUIRE_APP = True
            with relay.ThreadingHTTPServer(('127.0.0.1', 0), relay.Handler) as server:
                threading.Thread(target=server.serve_forever, daemon=True).start()
                try:
                    smoke(f'http://127.0.0.1:{server.server_port}')
                finally:
                    server.shutdown()
