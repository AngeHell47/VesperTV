import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nox_iptv/l10n/l10n.dart';
import 'package:nox_iptv/models/sports.dart';
import 'package:nox_iptv/models/viewer_profile.dart';
import 'package:nox_iptv/screens/sports_league_manager_screen.dart';
import 'package:nox_iptv/screens/walkthrough/steps/profile_steps.dart';
import 'package:nox_iptv/screens/walkthrough/steps/sports_steps.dart';
import 'package:nox_iptv/screens/walkthrough/walkthrough_step.dart';
import 'package:nox_iptv/services/app_preferences.dart';
import 'package:nox_iptv/services/home_rows.dart';
import 'package:nox_iptv/services/parental_pin.dart';
import 'package:nox_iptv/services/playback_service.dart';
import 'package:nox_iptv/services/playlist_manager.dart';
import 'package:nox_iptv/services/storage_service.dart';
import 'package:nox_iptv/services/viewer_profile_service.dart';
import 'package:nox_iptv/utils/constants.dart';
import 'package:nox_iptv/widgets/mode_button.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'walkthrough_fake_host.dart';
import 'wide_guide_back_test.dart' show GuidePlaylist;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late StorageService storage;
  late AppPreferences prefs;
  late GuidePlaylist playlist;
  late PlaybackService playback;
  late ViewerProfileService viewers;
  late FakeWalkthroughHost host;

  setUp(() async {
    L10n.code = 'en';
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMessageHandler(
            'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
            (_) async => const StandardMessageCodec().encodeMessage([null]));
    SharedPreferences.setMockInitialValues({AppConstants.keyShowClock: false});
    storage = StorageService();
    await storage.init();
    prefs = AppPreferences(storage);
    await prefs.init();
    prefs.isTelevision = true;
    playlist = GuidePlaylist(storage);
    playback = PlaybackService(storage, playlist);
    viewers = ViewerProfileService(storage, playlist, playback);
    host = FakeWalkthroughHost();
  });

  tearDown(() {
    playback.dispose();
    viewers.dispose();
    playlist.dispose();
    prefs.dispose();
  });

  Future<void> pump(WidgetTester tester, WalkthroughStep step,
          {Size size = walkthroughTvSize}) =>
      pumpWalkthroughStep(tester, step, host,
          size: size,
          wrap: (app) => MultiProvider(providers: [
                Provider<StorageService>.value(value: storage),
                ChangeNotifierProvider<AppPreferences>.value(value: prefs),
                ChangeNotifierProvider<ViewerProfileService>.value(
                    value: viewers),
                Provider<ParentalPin>(create: (_) => ParentalPin(storage)),
              ], child: app));

  final steps = <WalkthroughStep>[
    const ProfileAskStep(),
    const ProfileStep(),
    const ProfileKidsStep(),
    const StartupStep(),
    const HomeRowsStep(),
    const HomeWallpaperStep(),
    const SportsLeaguesStep(),
    const SportsOpenStep(),
    const SportsTeamsStep(),
  ];

  group('every page fits', () {
    for (final size in const [walkthroughTvSize, walkthroughPhoneSize]) {
      for (final step in steps) {
        testWidgets(
            '${step.id} at ${size.width.toInt()}x${size.height.toInt()}',
            (tester) async {
          await pump(tester, step, size: size);
          expect(tester.takeException(), isNull);
          expect(find.byType(ModeButton), findsWidgets);
        });
      }
    }
  });

  group('on a TV box the focused button is on screen', () {
    for (final code in ['en', 'fr', 'es', 'it', 'el', 'de', 'pl', 'uk', 'pt']) {
      testWidgets(code, (tester) async {
        L10n.code = code;
        // Many leagues added: the longest page of the lot.
        final added = [for (final l in kSportsLeagueBank.take(30)) l.id];
        await storage.setSportsAddedLeagues(added);
        await storage.setSportsLeagues([...kDefaultSportsLeagueIds, ...added]);
        for (final step in steps) {
          await tester.pumpWidget(const SizedBox.shrink());
          await pump(tester, step);
          final focus = FocusManager.instance.primaryFocus!;
          expect(focus.rect.bottom, lessThanOrEqualTo(500),
              reason: '${step.id} in $code (room for the progress line)');
          expect(focus.rect.top, greaterThanOrEqualTo(0),
              reason: '${step.id} in $code');
        }
      });
    }
  });

  group('profile_ask', () {
    testWidgets('Yes goes on', (tester) async {
      await pump(tester, const ProfileAskStep());
      await tapWalkthroughAction(tester, 'Yes');
      expect(host.calls, ['next']);
      expect(host.answers[WalkthroughAnswers.setupProfile], true);
    });

    testWidgets('No asks, and Skip it leaves the section', (tester) async {
      await pump(tester, const ProfileAskStep());
      await tapWalkthroughAction(tester, 'No');
      await tester.pumpAndSettle();
      expect(find.text('You can do this later in Settings > Profiles.'),
          findsOneWidget);
      expect(host.calls, isEmpty);
      await tester.tap(find.text('Skip it'));
      await tester.pumpAndSettle();
      expect(host.calls, ['skipSection']);
      expect(host.answers[WalkthroughAnswers.setupProfile], false);
    });

    testWidgets('No, then Set up my profile, goes on', (tester) async {
      await pump(tester, const ProfileAskStep());
      await tapWalkthroughAction(tester, 'No');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Set up my profile'));
      await tester.pumpAndSettle();
      expect(host.calls, ['next']);
      expect(host.answers[WalkthroughAnswers.setupProfile], true);
    });
  });

  group('gates', () {
    Future<BuildContext> ctx(WidgetTester tester) async {
      await pump(tester, const ProfileAskStep());
      return tester.element(find.byType(ModeButton).first);
    }

    testWidgets('profile pages need a yes; home needs Open on Home',
        (tester) async {
      final c = await ctx(tester);
      final answers = WalkthroughAnswers();
      expect(const ProfileStep().available(c, answers), true);
      expect(const ProfileKidsStep().available(c, answers), false,
          reason: 'only after a yes');
      answers[WalkthroughAnswers.setupProfile] = true;
      expect(const ProfileKidsStep().available(c, answers), true);
      // Open on defaults to TV: no home pages.
      expect(const HomeRowsStep().available(c, answers), false);
      answers[WalkthroughAnswers.startSection] = 'home';
      expect(const HomeRowsStep().available(c, answers), true);
      expect(const HomeWallpaperStep().available(c, answers), true);
      answers[WalkthroughAnswers.setupProfile] = false;
      expect(const ProfileStep().available(c, answers), false);
      expect(const HomeRowsStep().available(c, answers), false);
    });

    testWidgets('saved Open on Home counts when nothing was answered',
        (tester) async {
      prefs.setStartSection('home');
      final c = await ctx(tester);
      expect(const HomeRowsStep().available(c, WalkthroughAnswers()), true);
    });

    testWidgets('sports: on for a regular profile, off when hidden',
        (tester) async {
      final c = await ctx(tester);
      for (final s in [
        const SportsLeaguesStep(),
        const SportsOpenStep(),
        const SportsTeamsStep()
      ]) {
        expect(s.available(c, WalkthroughAnswers()), true);
      }
      prefs.setHideSportsTrak(true);
      expect(const SportsTeamsStep().available(c, WalkthroughAnswers()), false);
    });

    testWidgets('sports: never on a kids profile', (tester) async {
      await storage.setViewerProfiles([
        ViewerProfile.main(),
        ViewerProfile(
            id: 'kid',
            name: 'Kid',
            colorIndex: 1,
            isRestricted: true,
            createdAt: DateTime(2026)),
      ]);
      await storage.setActiveViewerId('kid');
      viewers.dispose();
      viewers = ViewerProfileService(storage, playlist, playback);
      final c = await ctx(tester);
      expect(viewers.isActiveRestricted, true);
      expect(
          const SportsLeaguesStep().available(c, WalkthroughAnswers()), false);
      expect(const SportsOpenStep().available(c, WalkthroughAnswers()), false);
    });
  });

  group('profile', () {
    testWidgets('Edit my profile opens the profile editor with a coach line',
        (tester) async {
      await pump(tester, const ProfileStep());
      await tapWalkthroughAction(tester, 'Edit my profile');
      await tester.pump();
      expect(host.opened, hasLength(1));
      expect(host.coaches.single, contains('save it'));
      expect(host.calls, isEmpty, reason: 'the page stays until Next');
    });

    testWidgets('the profile editor builds as pushed from here',
        (tester) async {
      await pump(tester, const ProfileStep());
      await tapWalkthroughAction(tester, 'Edit my profile');
      await tester.pump();
      final route = host.opened.single as MaterialPageRoute<void>;
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
          ChangeNotifierProvider<ViewerProfileService>.value(value: viewers),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
        ],
        child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Builder(builder: route.builder)),
      ));
      await tester.pump();
      expect(find.text('Save name'), findsOneWidget);
    });

    testWidgets('Add another profile opens Add Profile; Next goes on',
        (tester) async {
      await pump(tester, const ProfileStep());
      await tapWalkthroughAction(tester, 'Add another profile');
      await tester.pump();
      expect(host.opened, hasLength(1));
      await tapWalkthroughAction(tester, 'Next');
      expect(host.calls, ['next']);
    });
  });

  group('profile_kids', () {
    testWidgets('Skip goes on without a profile', (tester) async {
      await pump(tester, const ProfileKidsStep());
      expect(find.text('Is there a child watching?'), findsOneWidget);
      await tapWalkthroughAction(tester, 'Skip');
      expect(host.calls, ['next']);
      expect(viewers.profiles.where((p) => p.isRestricted), isEmpty);
    });

    testWidgets('with a PIN set, Add a kids profile opens Add Profile on Kids',
        (tester) async {
      await ParentalPin(storage).setPin('1234');
      await pump(tester, const ProfileKidsStep());
      await tapWalkthroughAction(tester, 'Add a kids profile');
      await tester.pump();
      expect(host.opened, hasLength(1));
      expect(host.coaches.single, contains('create it'));
      final route = host.opened.single as MaterialPageRoute<void>;
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
          ChangeNotifierProvider<ViewerProfileService>.value(value: viewers),
          ChangeNotifierProvider<PlaylistManager>.value(value: playlist),
          Provider<ParentalPin>(create: (_) => ParentalPin(storage)),
        ],
        child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Builder(builder: route.builder)),
      ));
      await tester.pump();
      final kidsSwitch = tester.widget<Switch>(find.byType(Switch).first);
      expect(kidsSwitch.value, true);
    });

    testWidgets('with no PIN, the PIN is asked first', (tester) async {
      await pump(tester, const ProfileKidsStep());
      await tapWalkthroughAction(tester, 'Add a kids profile');
      await tester.pumpAndSettle();
      expect(host.opened, isEmpty, reason: 'the PIN pad comes first');
      expect(
          tester.state<NavigatorState>(find.byType(Navigator).first).canPop(),
          true,
          reason: 'the PIN pad is on top');
    });

    testWidgets('a kids profile already made is listed', (tester) async {
      await storage.setViewerProfiles([
        ViewerProfile.main(),
        ViewerProfile(
            id: 'kid',
            name: 'Kid',
            colorIndex: 1,
            isRestricted: true,
            createdAt: DateTime(2026)),
      ]);
      viewers.dispose();
      viewers = ViewerProfileService(storage, playlist, playback);
      await pump(tester, const ProfileKidsStep());
      expect(find.text('Kid'), findsOneWidget);
      expect(find.text('Add another kids profile'), findsOneWidget);
    });
  });

  group('startup', () {
    testWidgets('the selector switch is the Settings one', (tester) async {
      await pump(tester, const StartupStep());
      expect(prefs.launchWithProfiles, false);
      await tester.tap(find.text('Launch with profiles selector'));
      await tester.pump();
      expect(prefs.launchWithProfiles, true);
    });

    testWidgets('picking where it opens saves Open on and the answer',
        (tester) async {
      await pump(tester, const StartupStep());
      await tester.tap(find.widgetWithText(OutlinedButton, 'Home'));
      await tester.pump();
      expect(prefs.startSection, 'home');
      expect(host.answers[WalkthroughAnswers.startSection], 'home');
      await tapWalkthroughAction(tester, 'Next');
      expect(host.calls, ['next']);
      expect(host.answers[WalkthroughAnswers.startSection], 'home');
    });

    testWidgets('Next keeps the saved choice as the answer', (tester) async {
      await pump(tester, const StartupStep());
      await tapWalkthroughAction(tester, 'Next');
      expect(host.answers[WalkthroughAnswers.startSection], 'tv');
    });
  });

  group('home', () {
    testWidgets('Choose rows opens the rows page; it saves what is switched',
        (tester) async {
      await pump(tester, const HomeRowsStep());
      await tapWalkthroughAction(tester, 'Choose rows');
      await tester.pump();
      expect(host.opened, hasLength(1));
      expect(host.coaches.single, isNotEmpty);

      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
        ],
        child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: const HomeRowsPage()),
      ));
      await tester.pump();
      final before = HomeRows.editedElsewhere.value;
      await tester.tap(find.text("Today's games"));
      await tester.pump();
      // Recent recordings: off by default (2026-12-12).
      expect(HomeRows.load(storage).hidden,
          {HomeRowKind.games, HomeRowKind.recordings});
      expect(HomeRows.editedElsewhere.value, before + 1,
          reason: 'a Home underneath reads the rows again');
      await tester.tap(find.text("Today's games"));
      await tester.pump();
      expect(HomeRows.load(storage).hidden, {HomeRowKind.recordings});
    });

    testWidgets('the wallpaper page opens from a button; Next goes on',
        (tester) async {
      await pump(tester, const HomeWallpaperStep());
      await tapWalkthroughAction(tester, 'Choose a wallpaper');
      await tester.pump();
      expect(host.opened, hasLength(1));
      await tapWalkthroughAction(tester, 'Next');
      expect(host.calls, ['next']);
    });
  });

  group('sports', () {
    testWidgets('the leagues page opens the League manager', (tester) async {
      await pump(tester, const SportsLeaguesStep());
      await tapWalkthroughAction(tester, 'Choose leagues');
      await tester.pump();
      expect(host.opened, hasLength(1));
      expect(host.coaches.single, contains('hold OK'));
      expect(host.opened.single, isA<MaterialPageRoute<bool>>());
      await tapWalkthroughAction(tester, 'Next');
      await tapWalkthroughAction(tester, 'Skip this part');
      expect(host.calls, ['next', 'skipSection']);
    });

    testWidgets('Open on: a favourite league, then All leagues',
        (tester) async {
      await pump(tester, const SportsOpenStep());
      await tester.tap(find.widgetWithText(OutlinedButton, 'NHL'));
      await tester.pump();
      expect(storage.getSportsFavoriteLeague(), 'nhl');
      expect(storage.getSportsOpenFavourite(), true);
      await tester.tap(find.widgetWithText(OutlinedButton, 'All leagues'));
      await tester.pump();
      expect(storage.getSportsOpenFavourite(), false);
      expect(storage.getSportsFavoriteLeague(), 'nhl',
          reason: 'the star stays');
      await tapWalkthroughAction(tester, 'Next');
      expect(host.calls, ['next']);
    });

    testWidgets('My Teams opens from a button and can be skipped',
        (tester) async {
      await pump(tester, const SportsTeamsStep());
      await tapWalkthroughAction(tester, 'Choose my teams');
      await tester.pump();
      expect(host.opened, hasLength(1));
      expect(host.coaches.single, contains('Add a team'));
      await tapWalkthroughAction(tester, 'Next');
      expect(host.calls, ['next']);
    });

    testWidgets('the League manager route builds from here', (tester) async {
      await pump(tester, const SportsLeaguesStep());
      await tapWalkthroughAction(tester, 'Choose leagues');
      await tester.pump();
      final route = host.opened.single as MaterialPageRoute<bool>;
      await tester.pumpWidget(MultiProvider(
        providers: [
          Provider<StorageService>.value(value: storage),
          ChangeNotifierProvider<AppPreferences>.value(value: prefs),
        ],
        child: MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Builder(builder: route.builder)),
      ));
      await tester.pump();
      expect(find.byType(SportsLeagueManagerScreen), findsOneWidget);
    });
  });

  test('every page text is translated in all 8 languages', () {
    final texts = <String>{
      'Set up a profile and a home screen?',
      'Skip the profile setup?',
      'Is there a child watching?',
      'Add a kids profile',
      'Open VesperTV on',
      'Choose rows',
      'Choose a wallpaper',
      'Choose leagues',
      'Open Sports Trak on',
      'Choose my teams',
      'Skip this part',
      'Your profile',
    };
    for (final code in ['fr', 'es', 'it', 'el', 'de', 'pl', 'uk', 'pt']) {
      L10n.code = code;
      for (final t in texts) {
        expect(tr(t), isNot(t), reason: '$t in $code');
      }
    }
  });
}
