"""Apply Fridou TV to a disposable, clean checkout. Stop on any drift in critical hooks."""
import os
from pathlib import Path
import re
import shutil
import sys

HERE = Path(__file__).resolve().parent
HOST = os.environ.get('FRIDOU_HOST', '')
if not re.fullmatch(r'(?=.{1,253}$)(?:[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\.)+[a-z]{2,63}', HOST):
    sys.exit('Set FRIDOU_HOST to the relay hostname, without scheme or path.')
if HOST == 'vespertv.app' or HOST.endswith('.vespertv.app'):
    sys.exit('Refusing the official relay.')
if len(sys.argv) > 1:
    os.chdir(sys.argv[1])
if not Path('lib/main.dart').is_file() or Path('lib/services/fridou_network.dart').exists():
    sys.exit('Expected a clean checkout of VesperTV.')

services = Path('lib/services')
kt = Path('android/app/src/main/kotlin/com/nox/nox_iptv')
changes = {}


def read(path):
    path = Path(path)
    if path not in changes:
        changes[path] = path.read_text('utf8')
    return changes[path]


def edit(path, old, new, n=1):
    src = read(path)
    count = src.count(old)
    if not count or (n is not None and count != n):
        raise SystemExit(f'Upstream changed: review {path}, {old!r} ({count} matches)')
    changes[Path(path)] = src.replace(old, new)


def section(path, start, end, new):
    src = read(path)
    a = src.index(start)
    b = src.index(end, a + len(start))
    edit(path, src[a:b], new)


def network(path):
    src = read(path)
    i = src.index('import ')
    changes[Path(path)] = src[:i] + "import 'package:nox_iptv/services/fridou_network.dart';\n" + src[i:]


# One origin even for restored settings, emergency recovery and QR codes.
pair = services / 'phone_pairing_service.dart'
transfer = services / 'cloud_transfer.dart'
sync = services / 'cloud_sync.dart'
manager = services / 'cloud_sync_service.dart'
for f in (pair, transfer, sync):
    network(f)
section(pair, 'const String kPairRelayBase =', '/// Sent on every',
        'const String kPairRelayBase = relayOrigin;\n\n')
edit(pair, "import 'package:http/http.dart' as http;\n", '')
edit(pair, 'final res = await http\n', 'final res = await relayTransport\n')
edit(pair, '    final ip = await _privateIpv4();',
     '    if (!kind.isWifiOnly) return;\n    final ip = await _privateIpv4();')
edit(transfer, 'String cloudTransferBase = kPairRelayBase;', 'const String cloudTransferBase = kPairRelayBase;')
for verb in ('get', 'put', 'delete'):
    edit(transfer, f'http.{verb}(_uri(', f'relayTransport.{verb}(_uri(')
edit(sync, 'const int kSyncMaxDevices = 4;', 'const int kSyncMaxDevices = 0;')
edit(sync, '_http = client ?? http.Client(),', '_http = RelayClient(client),')
edit(sync, '    final keys = await VaultKeys.fromMaster(secret);\n    String? sealed;',
     '''    if (server != null) throw const TransferException(TransferError.invalid);
    final keys = await VaultKeys.fromMaster(secret);
    String? sealed;''')
section(sync, '  static SyncServer? fromJson(Object? json) {', '  @override',
        '  static SyncServer? fromJson(Object? json) => null;\n\n')
section(sync, '    final authFor = SyncServer.authFor;', '  Uri get _uri',
        '    return SyncClient(keys, deviceId: deviceId, label: sealed, client: client);\n  }\n\n')
edit(sync, "import 'package:package_info_plus/package_info_plus.dart';\n", '')
section(manager, '  Future<List<SyncServer>> tuliproxHomes()', '  /// Keeps the sync on',
        '''  Future<List<SyncServer>> tuliproxHomes() async => const [];

  SyncServer? dispatcharrHome() => null;

''')
edit(manager, "import 'dispatcharr.dart' show Dispatcharr;\n", '')
edit(manager, 'Future<void> moveTo(SyncServer? target) async {',
     "Future<void> moveTo(SyncServer? target) async {\n    if (target != null) throw StateError('Relay only');")

# Keep Play on TV on the sealed relay. Never probe nearby addresses.
for role in ('receiver', 'sender'):
    f = services / f'play_on_tv/play_on_tv_{role}.dart'
    network(f)
    edit(f, '_client = client ?? http.Client()', '_client = RelayClient(client)')
    if role == 'sender':
        edit(f, 'final RawDatagramSocket socket;', 'if (FridouNetwork.relayOnly) return [];\n    final RawDatagramSocket socket;')
        edit(f, 'if (tv.address != null && tv.port != null) {',
             'if (!FridouNetwork.relayOnly && tv.address != null && tv.port != null) {')
    else:
        edit(f, 'final gen = ++_generation;', '''final gen = ++_generation;
    if (FridouNetwork.relayOnly) {
      unawaited(_relayLoop(gen));
      return;
    }''')

# No diagnostic upload. No update check that would offer the upstream binary.
log = services / 'app_log.dart'
section(log, '    final body = utf8.encode(text);', '\n  }\n}',
        "    throw UnsupportedError('Envoi des journaux désactivé');")
edit(log, "import 'package:http/http.dart' as http;\n", '')
edit(log, "import 'phone_pairing_service.dart' show kPairRelayBase, kRelayAppHeaders;\n", '')
updates = services / 'app_update_service.dart'
network(updates)
edit(updates, 'if (kAlphaBuild) return null;', 'if (!FridouNetwork.externalServices || kAlphaBuild) return null;')
edit(updates, 'https://api.github.com/repos/NoXqc/VesperTV', 'https://disabled.invalid')
speed = services / 'speed_test.dart'
edit(speed, "this.internetBase = 'https://speed.cloudflare.com'", "this.internetBase = ''")
edit(speed, 'final ping = await _ping(onProgress);', 'if (internetBase.isEmpty) return null;\n    final ping = await _ping(onProgress);')

# Install before startup and in background isolates. Keep the platform DNS,
# including on the vendored player, without fallback to third-party DoH.
for path, entry in [('lib/main.dart', 'Future<void> _main() async {'),
                    (services / 'content_updates.dart', 'void contentUpdateBackgroundMain() {'),
                    (services / 'episode_alerts_background.dart', 'void episodeAlertsBackgroundMain() {'),
                    (services / 'sports_goal_background.dart', 'void sportsGoalBackgroundMain() {'),
                    (services / 'music/music_car.dart', 'void musicCarMain() {')]:
    network(path)
    edit(path, entry, entry + '\n  FridouNetwork.install();')
dns = services / 'playlist_dns.dart'
network(dns)
edit(dns, 'HttpOverrides.global = PlaylistDnsOverrides();', 'FridouNetwork.install();', 2)
edit(dns, 'static void installRoute(PlaylistNetRoute? route) {',
     'static void installRoute(PlaylistNetRoute? route) {\n    FridouNetwork.install();')
edit(dns, 'final order = choice == PlaylistDnsChoice.google',
     'if (!FridouNetwork.externalServices) return const [];\n    final order = choice == PlaylistDnsChoice.google')
edit('third_party/video_player_android/android/src/main/java/io/flutter/plugins/videoplayer/StreamDns.java',
     '.dns(dnsFor(kind))', '.dns(Dns.SYSTEM)')

# Embedded web views and system launchers do not use Dart HttpOverrides.
youtube = 'lib/widgets/youtube_platform_view.dart'
signin = 'lib/screens/music/music_google_sign_in.dart'
for f in (youtube, signin, services / 'playlist_wireguard.dart'):
    network(f)
edit(youtube, "if (Platform.isLinux) throw UnsupportedError('No web view on Linux');",
     "if (!FridouNetwork.externalServices || Platform.isLinux) throw UnsupportedError('Web view disabled');")
edit(signin, '!kIsWeb && (Platform.isAndroid || Platform.isWindows);',
     'FridouNetwork.externalServices && !kIsWeb && (Platform.isAndroid || Platform.isWindows);')
edit(services / 'playlist_wireguard.dart', 'debugSupported ?? (!kIsWeb && Platform.isAndroid);',
     'debugSupported ?? (FridouNetwork.externalServices && !kIsWeb && Platform.isAndroid);')
defaults = services / 'device_defaults.dart'
section(defaults, '  static Future<String?> fetch() async {', '  /// `{"rules":',
        '  static Future<String?> fetch() async => null;\n\n')
edit(defaults, "import 'package:http/http.dart' as http;\n", '')
manifest = 'android/app/src/main/AndroidManifest.xml'
edit(manifest,
     '    <uses-permission android:name="android.permission.REQUEST_INSTALL_PACKAGES"/>\n', '')

# Filter settings once for the TV, mobile, desktop and settings search.
catalog = 'lib/screens/settings/settings_catalog.dart'
section(catalog, '    if (AppPreferences.musicOnly) return musicOnly(_all(prefs));',
        '  List<SettingsCategory> _all(', """    const hidden = {
      'updates', 'release_notes', 'send_log', 'discord', 'remote_assist',
      'remote_tips', 'support', 'speed_test', 'trackers', 'tmdb', 'debrid',
      'wireguard', 'remote_buttons', 'sports_helper', 'auto_trailers', 'card_trailers',
    };
    final visible = <SettingsCategory>[];
    for (final c in _all(prefs)) {
      if (c.id == 'vesper') continue;
      final sections = <SettingsSection>[];
      for (final s in c.sections) {
        final items = s.items.where((i) => !hidden.contains(i.id)).toList();
        if (items.isNotEmpty) {
          sections.add(SettingsSection(items, title: s.title, highlight: s.highlight));
        }
      }
      if (sections.isNotEmpty) {
        visible.add(SettingsCategory(id: c.id, icon: c.icon, title: c.title,
            description: c.description, sections: sections, advanced: c.advanced));
      }
    }
    return AppPreferences.musicOnly ? musicOnly(visible) : visible;
  }

""")
section(catalog, "description: _prefs.isTelevision\n            ? tr(\n                'Move your whole setup",
        '        sections: [', "description: tr('Encrypted sync on {host}. Unlimited devices.', {'host': '" + HOST + "'}),\n")
edit('lib/l10n/l10n.dart', "  args.forEach((k, v) => s = s.replaceAll(",
     "  s = s.replaceAll('VesperTV', 'Fridou TV');\n  args.forEach((k, v) => s = s.replaceAll(")

# Sync status, including a zero limit returned by the devices endpoint.
screen = 'lib/screens/settings/sync_screen.dart'
edit(screen, "tr('Keep your setup and watch progress together across devices. No account needed.')",
     "tr('Encrypted sync on {host}. Unlimited devices.', {'host': '" + HOST + "'})")
section(screen, "tr(\n                                'Kept on VesperTV", ': home.dispatcharr',
        "tr('Encrypted sync on {host}. Unlimited devices.', {'host': '" + HOST + "'})\n                            ")
edit(screen, 'Your Tuliprox server has no device limit. A device unused for 30 days drops off on its own.',
     'Unlimited devices. Inactive devices disappear after 30 days.')
edit('lib/l10n/fr.dart', 'const Map<String, String> kFr = {', '''const Map<String, String> kFr = {
  'Encrypted sync on {host}. Unlimited devices.':
      'Synchronisation chiffrée sur {host}. Nombre d’appareils illimité.',
  '{used} devices on this sync. Unlimited devices. Inactive devices disappear after 30 days.':
      '{used} appareils associés, sans limite. Les appareils inactifs disparaissent après 30 jours.', ''')
edit('lib/utils/alpha_build.dart', " : 'VesperTV';", " : 'Fridou TV';")
edit('lib/utils/constants.dart', "appName = 'VesperTV';", "appName = 'Fridou TV';")
for f in ('launcher_channels.dart', 'play_link.dart', 'music/ytm_link.dart'):
    edit(services / f, "'vespertv-alpha' : 'vespertv'", "'fridoutv-alpha' : 'fridoutv'")
edit(services / 'music/ytm_link.dart', "'com.nox.nox_iptv'", "'fr.fridou.tv'")
edit(services / 'backup_service.dart', 'VesperTV', 'Fridou TV', None)

# Keep the Java namespace and Flutter method channel IDs. Isolate OS data,
# signing, signature permissions and link handlers from the official install.
gradle = 'android/app/build.gradle.kts'
edit(gradle, 'tasks.named("preBuild") { dependsOn(fetchUsenetEngine) }', '')
edit(gradle, 'tasks.named("preBuild") { dependsOn(buildWireGuardEngine) }', '')
edit(gradle, 'applicationId = if (vesperAlpha) "com.nox.nox_iptv.alpha" else "com.nox.nox_iptv"',
     'applicationId = "fr.fridou.tv"')
edit(gradle, '"VesperTV Alpha" else "VesperTV"', '"Fridou TV Alpha" else "Fridou TV"', 2)
edit(gradle, '"vespertv-alpha" else "vespertv"', '"fridoutv-alpha" else "fridoutv"')
edit(gradle, '(if (vesperAlpha) "alpha.pair.vespertv.app" else "pair.vespertv.app")', f'"{HOST}"')
edit(manifest, 'com.nox.nox_iptv.permission.', 'fr.fridou.tv.permission.', 4)
edit(manifest, '<application\n', '<application\n        android:allowBackup="false"\n')
edit(kt / 'SyncLinkBridge.kt', 'pair.vespertv.app', HOST, 2)
edit(kt / 'AppLinks.kt', '"vespertv"', '"fridoutv"', 2)
edit(kt / 'AppLinks.kt', '"vespertv-alpha"', '"fridoutv-alpha"', 2)
edit(kt / 'BackupStore.kt', 'const val FOLDER = "VesperTV"', 'const val FOLDER = "Fridou TV"')
edit('windows/CMakeLists.txt', 'set(BINARY_NAME "VesperTV")', 'set(BINARY_NAME "FridouTV")')
rc = 'windows/runner/Runner.rc'
edit(rc, '"com.nox"', '"fr.fridou"')
edit(rc, '"nox_iptv"', '"FridouTV"')
edit(rc, '"VesperTV"', '"Fridou TV"', 2)
edit(rc, '"VesperTV.exe"', '"FridouTV.exe"')
for name in ('main.cpp', 'desktop_tray.h', 'desktop_tray.cpp'):
    path = Path('windows/runner') / name
    changes[path] = re.sub(r'L"([^"\n]*)VesperTV', r'L"\1Fridou TV', read(path))

# Extract the upstream's fixed HTTP origins, even when a new one is added.
hosts = set()
pattern = re.compile(r'''(?:https?://|Uri\.https?\(\s*['"])([a-zA-Z0-9.-]+\.[a-zA-Z0-9-]+)''')
for path in Path('lib').rglob('*.dart'):
    src = changes.get(path) or path.read_text('utf8')
    for host in pattern.findall(src):
        host = host.lower().strip('.')
        if host and host != HOST and not host[0].isdigit() and not host.endswith('example.com'):
            hosts.add(host)
    clean = src.replace('pair.vespertv.app', HOST).replace('https://vespertv.app', 'https://disabled.invalid')
    if src != clean:
        changes[path] = clean
template = (HERE / 'network.dart.in').read_text('utf8')
domains = sorted(h for h in hosts if f"'{h}'" not in template)
changes[services / 'fridou_network.dart'] = template.replace('@HOST@', HOST).replace(
    '@DOMAINS@', ''.join(f"'{h}',\n  " for h in domains))
changes[Path('test/fridou_test.dart')] = (HERE / 'check.dart.in').read_text('utf8')
for file, body in changes.items():
    file.write_text(body, encoding='utf8', newline='\n')
icons = HERE / 'icons'
for path in Path('android/app/src/main/res').glob('*/*.png'):
    if 'banner' in path.name:
        shutil.copyfile(icons / 'banner.png', path)
    elif 'launcher' in path.name:
        kind = 'back' if 'background' in path.name else 'front' if 'foreground' in path.name else 'icon'
        shutil.copyfile(icons / (kind + '.png'), path)
shutil.copyfile(icons / 'icon.png', 'assets/icon/icon_flat.png')
shutil.copyfile(icons / 'app.ico', 'windows/runner/resources/app_icon.ico')
print(f'Fridou TV configured. {len(hosts)} built-in hosts identified by network policy.')
