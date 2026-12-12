import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/models/channel.dart';
import 'package:nox_iptv/models/epg_program.dart';
import 'package:nox_iptv/models/m3u_group.dart';
import 'package:nox_iptv/screens/tv_home_screen.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/archive_service.dart';
import 'package:nox_iptv/services/catalog_database.dart';
import 'package:nox_iptv/services/epg_service.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/utils/group_colors.dart';
import 'package:nox_iptv/utils/route_observer.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// Settings > Appearance > Guide text (owner, 2026-12-11: "Color options
/// for the writing inside the guide. Same colour as the groups and a theme
/// match option"): the Timeline guide's channel names and programme titles.
const _logo = 'https://logos.test/vsport.png';
final _a = Channel(
    id: 'p::a.ca',
    rawId: 'a.ca',
    playlistId: 'p',
    name: 'V Sport UHD',
    group: 'Sports',
    url: 'http://host:80/live/u/pw/21.ts',
    logoUrl: _logo);
final _b = Channel(
    id: 'p::b.ca',
    rawId: 'b.ca',
    playlistId: 'p',
    name: 'BBC One London',
    group: 'Sports',
    url: 'http://host:80/live/u/pw/22.ts');

class _Playlist extends PlaylistManager {
  _Playlist(StorageService storage) : super(storage, CatalogDatabase());
  @override
  List<Channel> get channels => [_a, _b];
  @override
  List<M3uGroup> get tvGroups => [
        M3uGroup(title: 'Sports', playlistId: 'p', channels: [_a, _b])
      ];
  final _list = [_a, _b];
  @override
  List<Channel> visibleChannels(
          {String? playlistId, String? groupTitle, required String category}) =>
      _list;
  @override
  bool isPlaylistEnabled(String playlistId) => true;
  @override
  List<Channel> catchupLiveChannels() => const [];
}

class _Epg extends EpgService {
  _Epg(super.storage);
  @override
  List<EpgProgram> getPrograms(String channelId) => const [];
}

class _Platform extends VideoPlayerPlatform {
  @override
  Future<void> init() async {}
  @override
  Widget buildView(int id) => const SizedBox();
  @override
  Future<void> dispose(int id) async {}
}

void main() {
  setUp(() {
    final previousPlatform = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = _Platform();
    addTearDown(() => VideoPlayerPlatform.instance = previousPlatform);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
        'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
        (_) async => const StandardMessageCodec().encodeMessage([null]));
    messenger.setMockMethodCallHandler(
        const MethodChannel('vespertv/stats'), (_) async => null);
  });

  Future<AppPreferences> pumpHome(WidgetTester tester,
      {String textColor = ''}) async {
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      AppConstants.keyShowClock: false,
    });
    final storage = StorageService();
    await storage.init();
    final prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    prefs.guideViewMode = 'timeline';
    prefs.guideFullVideo = false;
    expect(prefs.guideTextColor, '', reason: 'white by default');
    if (textColor.isNotEmpty) prefs.setGuideTextColor(textColor);
    final playlist = _Playlist(storage);
    final playback = PlaybackService(storage, playlist);
    final epg = _Epg(storage);
    final viewers = ViewerProfileService(storage, playlist, playback);
    await tester.pumpWidget(MultiProvider(
        providers: [
          Provider.value(value: storage),
          ChangeNotifierProvider.value(value: prefs),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          ChangeNotifierProvider.value(value: playback),
          ChangeNotifierProvider<EpgService>.value(value: epg),
          ChangeNotifierProvider.value(value: viewers),
          ChangeNotifierProvider(create: (_) => ArchiveService(storage)),
        ],
        child: MaterialApp(
            navigatorObservers: [appRouteObserver],
            home: const TvHomeScreen())));
    await tester.pumpAndSettle();
    final tabFocus = Focus.of(tester.element(find.text('TV')));
    await tester.tap(find.text('Sports'));
    await tester.pumpAndSettle();
    tabFocus.requestFocus();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 16));
    addTearDown(() async {
      await playback.stop();
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 20));
      playback.dispose();
      viewers.dispose();
      playlist.dispose();
      prefs.dispose();
      epg.dispose();
      await tester.pump();
    });
    return prefs;
  }

  /// The channel names' colours in the Timeline guide.
  Set<Color?> nameColors(WidgetTester tester) => {
        for (final n in tester
            .widgetList<GuideChannelName>(find.byType(GuideChannelName)))
          n.style.color
      };

  /// The programme placeholders' colours ("no guide" blocks).
  Set<Color?> blockColors(WidgetTester tester) => {
        for (final t in tester.widgetList<Text>(find.byType(Text)))
          if (t.style?.fontStyle == FontStyle.italic && t.style?.fontSize == 12)
            t.style?.color
      };

  test('the colours: default white, theme match, the groups presets', () {
    const scheme = ColorScheme.dark(primary: Colors.amber);
    expect(guideTextColorOf('', scheme), isNull);
    expect(guideTextColorOf('accent', scheme), Colors.amber);
    expect(guideTextColorOf('blue', scheme), GroupColor.of('blue'));
    expect(guideTextColorOf('mauve', scheme), isNull);
  });

  testWidgets('Default keeps the guide white', (tester) async {
    await pumpHome(tester);
    expect(nameColors(tester), {Colors.white});
    expect(blockColors(tester), {Colors.white54});
  });

  testWidgets('a group colour: channel names and programmes wear it',
      (tester) async {
    await pumpHome(tester, textColor: 'red');
    final red = GroupColor.of('red')!;
    expect(nameColors(tester), {red});
    expect(blockColors(tester), {red.withValues(alpha: 0.54)},
        reason: 'placeholders dimmed like the white ones');
  });

  testWidgets("Theme match: the theme's colour", (tester) async {
    await pumpHome(tester, textColor: 'accent');
    final ctx = tester.element(find.byType(TvHomeScreen));
    final primary = Theme.of(ctx).colorScheme.primary;
    expect(nameColors(tester), {primary});
    expect(tester.takeException(), isNull);
  });
}
