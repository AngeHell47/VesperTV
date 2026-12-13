"""Publish the exact artifacts of a successful Fridou TV build, without rebuilding."""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
from zipfile import ZipFile

APK = 'FridouTV.apk'
WIN = 'FridouTV-Windows-x64.zip'
CHECKSUMS = 'SHA256SUMS.txt'
REPO = os.environ['GITHUB_REPOSITORY']
BASE = f'https://github.com/{REPO}'


def api(endpoint):
    return json.loads(subprocess.check_output(['gh', 'api', f'repos/{REPO}/{endpoint}']))


def sha(path):
    with path.open('rb') as stream:
        return hashlib.file_digest(stream, 'sha256').hexdigest()


def download(artifact, dest):
    if artifact['expired']:
        raise ValueError('Archive expirée. Relancer la compilation Fridou TV.')
    url = f"repos/{REPO}/actions/artifacts/{artifact['id']}/zip"
    with dest.open('wb') as out:
        subprocess.run(['gh', 'api', url], stdout=out, check=True)
    if artifact['digest'] != 'sha256:' + sha(dest):
        raise ValueError(f'Empreinte invalide pour {dest.name}')


def publish(build_id, folder):
    if not re.fullmatch('[0-9]+', build_id):
        raise ValueError('Identifiant de compilation invalide')
    run = f'actions/runs/{build_id}'
    build = api(run)
    if not (build['event'] == 'workflow_dispatch' and build['conclusion'] == 'success'
            and build['path'] == '.github/workflows/fridou-tv.yml'
            and build['head_repository']['full_name'] == REPO and build['head_branch'] == 'main'):
        raise ValueError('Seule une compilation Fridou TV réussie sur main peut être publiée.')

    commit = build['head_sha']
    manifest = subprocess.check_output([
        'gh', 'api', f'repos/{REPO}/contents/pubspec.yaml?ref={commit}',
        '-H', 'Accept: application/vnd.github.raw+json'
    ]).decode()
    version = re.search(r'^version:\s*(\d+\.\d+\.\d+)(?:\+\d+)?\s*$', manifest, re.M)[1]
    number = build['run_number']
    tag = f'fridou-v{version}-r{number}'
    page = f'{BASE}/releases/tag/{tag}'
    releases = api('releases?per_page=100')
    if any(r['tag_name'] == tag and not r['draft'] for r in releases):
        print(f'Déjà publiée · {page}')
        return

    # An incomplete pair must never become Latest, even if an artifact is missing.
    jobs = {}
    for job in sorted(api(f'{run}/jobs?filter=all&per_page=100')['jobs'],
                      key=lambda j: j['run_attempt']):
        jobs[job['name']] = job['conclusion']
    android = jobs.get('signature') == 'success'
    windows = jobs.get('windows') == 'success'
    if (not android and not windows) or any(
            jobs.get(name) not in ('success', 'skipped') for name in ('signature', 'windows')):
        raise ValueError('Résultats de compilation incomplets')
    artifacts = {a['name']: a for a in api(f'{run}/artifacts')['artifacts']}
    assets = []
    notes = ['## Télécharger Fridou TV', '']
    link = f'{BASE}/releases/download/{tag}'
    if android:
        archive = folder / 'android.zip'
        download(artifacts['FridouTV-Android-et-AndroidTV'], archive)
        with ZipFile(archive) as z:
            if z.namelist() != [APK]:
                raise ValueError('Archive Android inattendue')
            z.extract(APK, folder)
        assets.append(folder / APK)
        notes.append(f'- **[Android et Android TV · Télécharger l’APK]({link}/{APK})**'
                     ' — Installe le même APK signé sur téléphone et téléviseur.')
    if windows:
        archive = folder / WIN
        download(artifacts['FridouTV-Windows-x64'], archive)
        with ZipFile(archive) as z:
            if not {'FridouTV.exe', 'flutter_windows.dll', 'data/app.so'} <= set(z.namelist()):
                raise ValueError('Archive Windows incomplète')
        assets.append(archive)
        notes.append(f'- **[Windows x64 · Télécharger le ZIP]({link}/{WIN})**'
                     ' — Extrais tout le dossier puis lance FridouTV.exe. Exécutable non signé.')
    sums = folder / CHECKSUMS
    sums.write_text(''.join(f'{sha(p)}  {p.name}\n' for p in assets), encoding='utf-8')
    notes += ['', 'Édition non officielle de VesperTV avec synchronisation chiffrée auto-hébergée.',
              '', f'[Guide d’installation]({BASE}#télécharger-et-installer) · '
              f'[Compilation n°{number}]({BASE}/actions/runs/{build_id}) · '
              f'[Empreintes SHA-256]({link}/{CHECKSUMS})']
    title = f'Fridou TV {version} · n°{number}'
    if android and windows:
        newer = any(not r['draft'] and not r['prerelease'] and int(m[1]) > number
                    for r in releases if (m := re.fullmatch(r'fridou-v[\d.]+-r(\d+)', r['tag_name'])))
        flags = ['--latest=false' if newer else '--latest']
    else:
        title += ' · Android et Android TV' if android else ' · Windows'
        flags = ['--prerelease', '--latest=false']
    subprocess.run(['gh', 'release', 'create', tag, '--repo', REPO, '--target', commit,
                    '--title', title, '--notes-file', '-', *flags, *assets, sums],
                   input='\n'.join(notes).encode(), check=True)
    if 'GITHUB_STEP_SUMMARY' in os.environ:
        with open(os.environ['GITHUB_STEP_SUMMARY'], 'a', encoding='utf-8') as summary:
            print(f'[{title}]({page})\n\n' + '\n'.join(notes), file=summary)


if __name__ == '__main__':
    with tempfile.TemporaryDirectory() as work:
        publish(os.environ['BUILD_ID'], Path(work))
