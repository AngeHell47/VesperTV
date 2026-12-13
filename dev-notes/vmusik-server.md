# V-Musik server: the box shares V-Musik, Apple plays it (2026-12-06)

Owner, 2026-12-06: "Since apple won't have vMusik ... a server ... apple users add it to media hub", then "Similar to
what AIOstream does with jellyfin", "Users wants to listen to musik in their car or at the gym", and the recap he
confirmed: "We build on android: use this box as a V-Musik server. That gives them a login? Users install tailscale on
their box and their iPhone. They log that login into media hub jellyfin server and media hub shows a new media tab for
music. Box needs a stay awake when that server toggle is on? We never mention YouTube." Then: "Build it and use android
if needed", "Finish it all". The energy warning on turning it on: owner via the android session ("It'd be good to add
these energy warning to users when they toggle it on").

Research first (deep-research agent): no maintained tool serves YouTube Music as a Jellyfin / Subsonic server; a server
the project runs is out (YouTube refuses datacenter addresses, our VPS gets the bot check; the stream links are tied to
the address that asked; legal + App Review exposure; the owner's own rule "never host a converter on the project's site
/ VPS"). So the host is the user's own box or computer, reached from away through Tailscale.

## How it works
1. **The box** (Android TV / phone, or a computer running VesperTV): V-Musik settings > **V-Musik server** > Use this
   device as a V-Musik server. VesperTV then answers on port 8097 (the next free one up to 8102; all interfaces) as a
   small Jellyfin-style server. Each VesperTV profile is a login: the profile's name + a password the box makes
   ("kq7m-2xpd": no look-alike letters); the page shows the profile in use its own, New password signs its devices out.
   Android: `MusicServerService.kt` (android session) is a foreground service holding a partial wake lock + Wi-Fi locks
   with an ongoing notification while the switch is on (`MusicServerKeepAwake`, `vespertv/music_server`); asked again
   when the app comes back on screen (Android 12+ refuses it off screen: `MusicServer.resumed`). Turning the switch on
   shows `showMusicServerStandbyWarning` when the box cuts its network in standby (Android 13+ Low Power Standby, Google
   TV's lower energy modes: a button to Energy modes; Fire TV: a softer note), and the page keeps that line under the
   switch.
2. **Away from home**: Tailscale on the box and on the iPhone (same account). The page lists the box's Wi-Fi address and,
   when it has one, its Tailscale address (100.64.0.0/10). **Two addresses** (owner, 2026-12-07: "the home address will be
   useless" away; V-Musik server only, not other media servers): `MediaServerLogin.addresses` (json `addrs`) = the
   source's other addresses. The box's `info` answers `addrs` (every home-network / Tailscale address + its port) and
   `ServerMusicCatalog._learn` keeps the new ones (`onAddresses` -> `ArchiveService.setMusicServerAddresses`); Media Hub
   sources > the server > **Second address** types one (`normalizeAddress`: `http://`, the first address's port). The
   catalog asks the address in use; no answer at all (connect timeout 6 s, `IOClient`) = the first other address whose
   `info` answers within 5 s takes over and the request goes again (`_send` / `_moveFrom`, one look at a time; song
   links reset); back on screen `recheck()` (main.dart `_musicServerLifecycle`) moves to whichever answers first.
   Send log `MusicServer: address N of M (Tailscale / home network) now (why)`, never the address.
   **The token never goes to an address before it proves to be the box** (Julius / The Spartan's review, 2026-12-07: the
   home address on a café's Wi-Fi is someone else's device): `_sameBox` sends `GET /VesperMusic/v1/prove?n=<nonce>&t=
   <MusicProof.lookup(token, nonce)>` with no token (`t` = HMAC keyed by the token over the nonce: new with every ask,
   so nothing links the phone across networks; the box tries its kept sign-ins); the box (public route, before the session check; 20 a minute per address,
   200 in all; 403 for a sign-in it doesn't keep) answers `{id, p}` with `p` = HMAC-SHA256(token, "vmusik-prove|nonce|
   id"); the iPhone checks it (and `id` = the kept `MediaServerLogin.serverId`) and only then uses the address. A box
   from before the proof (401 / 404) is taken by its public id only on a home-network / Tailscale address and only while
   none was ever seen proving (`MediaServerLogin.proves`, set from `info` v2: no downgrade). No id kept and no proof =
   no other address. `serverId` is kept at sign-in (`MediaServerApi.connect`) or backfilled from the address in use's
   public info (`_learnIdentity`, `onIdentity` -> `ArchiveService.updateMusicServer`). A POST (like, playlist) goes
   again elsewhere only when it never connected (a lost answer may have been done); no address answering = requests
   fail at once for 30 s (`_noneUntil`, cleared by `recheck` / a success). Open on V-Musik on Apple: the start route is decided after `_useMusicServer` read the
   sources on disk (`_bootstrap`), Send log `StartupRoute: Open on V-Musik, V-Musik server ready / none`. **Known gap:**
   a song playing when its
   address dies stalls (its HLS pieces name the old address); the next song resolves on the new address.
   test/vmusik_second_address_test.dart (13: right box, wrong HMAC, old box public vs home / Tailscale, no downgrade, no
   id, one address, 30 s, POST lost answer / not connected, learning, resume, typed address, json), music_server_test
   (+addrs, +prove: right, unknown sign-in, bad nonce, v2, rate limit), vmusik_server_mediahub_test (+1). Not run on a
   device (Tailscale leg untested).
3. **The iPhone / iPad / Apple TV**: Settings > Media Hub sources > Media servers > Jellyfin, Emby or Plex, the box's
   address + the login. `MediaServerApi.connect` sees `VesperMusic: 1` in `/System/Info/Public` and keeps it as a music
   server (`MediaServerLogin.music`, no catalogs; Media Hub's rows, search and streams never use it:
   `ArchiveService.enabledSources`; `ArchiveSource.isMusicServer` also knows one whose flag an older build dropped in a
   sync: a Jellyfin login, no catalogs, "V-Musik · <user>"). Android and computers refuse to add one ("This is a
   V-Musik server: V-Musik is already in this device's tabs."). main.dart `_useMusicServer` makes the one added last of
   the enabled ones for the profile `ServerMusicCatalog.active` (a box added again at a new address takes over;
   turned off / removed = the music stops); the **V-Musik** tab then shows (`AppPreferences.musicTabHidden` =
   `hideMusic || !MusicCatalog.available`, `_openMusic`), with V-Musik's own screens (Home, New, Radio, Library, Search,
   Now playing) fed by the box. Lock screen, Control Center, AirPods, the car's buttons and Apple TV's Now Playing:
   `AppleNowPlaying` (Dart) + `VesperNowPlaying` (Swift, in both AppDelegate.swift, `vespertv/now_playing`;
   MPNowPlayingInfoCenter + MPRemoteCommandCenter; Apple TV leaves out the toggle command because its Siri Remote
   Play/Pause also reaches the app as a key). A call / Siri pauses V-Musik and plays it again when iOS says so
   (AVAudioSession interruption), headphones / AirPods / the car going away pause it (route change
   `oldDeviceUnavailable`), as the Music app does; a video taking the sound clears the lock screen
   (`MusicPlayer.yieldedToVideo`). mpv on Apple plays V-Musik with `audio-exclusive=yes`: Apple TV's mpv mixes with
   other apps by default, and a mixing app never becomes Now Playing.
4. **Signed in on the box**: when the box's profile has its own YouTube Music sign-in, the iPhone's Home is that
   account's (`MusicHome` keys it per box address + login), Library lists its playlists / albums / artists
   (`YtmLibrary._ownerKey`), and likes / counted plays go to that account (`ServerMusicCatalog.wireAccount`). The
   signed-in state comes with every answer (`X-Vesper-Signed-In`) and is asked once (`info`) when a box becomes active.

## Pieces
- `lib/services/music/music_catalog.dart`: `MusicCatalog`, what V-Musik's screens and player ask (home, charts, new
  releases, moods, page, more, search, filtered search, songs, suggestions, radio, more radio, lyrics, library, like,
  playlists, history). `YtmClient implements MusicCatalog`. `MusicCatalog.current` = the box's server on Apple
  (`kAppStoreBinary || !MusicPlayer.supported` first, so the compiler leaves the YouTube Music client out of an App
  Store binary), YouTube Music elsewhere; `MusicCatalog.none` without a server. `resolveMusicAudio` /
  `forgetMusicAudio` = the engines' default song address: the box's `/Audio/<id>/main.m3u8` on Apple,
  `YouTubeStreams.resolveAudio` elsewhere. `MusicPlayer.serverOnly` = Apple (`!supported && Platform.isIOS`).
- `lib/services/music/music_wire.dart`: JSON for tracks, cards, shelves, pages, search results, radios (both sides).
  The box leaves the service's name out of what Apple shows (`MusicWire.neutral`: "Playlist • YouTube Music • 50
  songs" -> "Playlist • 50 songs"; an artist entry named after it goes); App Store builds skip it (`kAppStoreBinary`).
- `lib/services/music/music_server_catalog.dart`: `ServerMusicCatalog` (the iPhone side): Jellyfin token headers, the
  answers back into V-Musik's models, `audio()` kept until shortly before the box's links run out.
- `lib/services/music_server/music_server.dart`: `MusicServer` (the box side, `dart:io`):
  - Jellyfin's own calls, enough for Media Hub's sign-in: `/System/Info/Public`, `/System/Ping`,
    `/Users/AuthenticateByName`, `/Users/{id}`, `/Users/Me`, `/Users/{id}/Views`, `/UserViews` (one `music` view).
  - VesperTV's music calls under `/VesperMusic/v1/` (`info`, `home`, `charts`, `new`, `moods`, `page`, `more`, `search`,
    `songs`, `suggest`, `radio`, `lyrics`, `library`, POST `rate` / `playlists` / `playlists/add` / `history`, `audio`),
    answered per login's profile by its own `YtmClient` (its YouTube Music sign-in when it linked one:
    `YtmAccounts.activeFor`; kids profiles in Restricted Mode). `X-Vesper-Signed-In` tells the iPhone.
  - The sound: `/VesperMusic/v1/audio?v=` (gain, length, expiry) and `/Audio/<id>/main.m3u8` = the song's HLS audio
    playlist fetched by the box (`rewriteHlsPlaylist`, lib/utils/hls_playlist.dart), every piece pointed back at
    `/Audio/<id>/seg?u=<link>&s=<HMAC of id+link with the server's key>&api_key=`, which the box fetches and passes on
    (the links only work from the box's address). An expired link (403 / 410) forgets the song's address
    (`forgetAudio`) and answers 410; the next playlist asks again.
  - Auth: Jellyfin's `Authorization: MediaBrowser ... Token="..."`, `X-Emby-Token` / `X-MediaBrowser-Token`, or
    `api_key` / `ApiKey` in the query (the players add no headers). 10 wrong passwords from one address within 15
    minutes = that address waits (each sign-in counted before its body is read, so requests sent together can't slip
    past; a right password takes only its own back). Passwords compared in constant time. Bodies: 64 KB for a sign-in,
    256 KB for a music call, no pause over 10 s, else 413. A piece whose source stops sending gives up after 20 s.
    Each profile keeps its newest 10 sign-ins (`_keptTokens`).
  - The iPhone side waits 15 s for an answer (10 s for a song's address); a song the box couldn't give stays missed 2
    minutes even after `forgetAudio` (the player's retry would wait another timeout on a box that's off).
  - Device-only key `vesper_music_server` (switch, port, server id + key, passwords, tokens with the device names):
    `_transferSkipPrefixes` = never synced, transferred or backed up by VesperTV. Android's own Auto Backup still copies
    the app's preferences file as a whole (no `allowBackup` in the manifest), like every other setting there, playlist
    logins included: not split out (WireGuard's files are in `no_backup/` because they are whole files).
- Settings page: `lib/screens/music/music_server_settings.dart` (switch, standby line, this profile's login with the
  addresses, Signed in, New password, How to), from V-Musik settings (never in an App Store build).
- Not on Apple (behind `kAppStoreBinary` at every entry, checked with `tools/appstore/check_apple_path.sh`): the YouTube
  Music client, Google sign-in, Use your phone, Import from Spotify, Watch the video, the equalizer. Apple's texts say
  "your V-Musik server" / "your account" instead (levelling, storage, Library rows, the error notices), and
  Settings > Tabs > V-Musik + the V-Musik settings link show on Apple too (a kids profile starts with the tab hidden).
  Data saver works on Apple (the box sends the lighter sound). YouTube videos pause V-Musik like live channels do.

## Checked
- tests: music_server_test (12: Jellyfin sign-in, logins + new password, the address pause, a huge sign-in body, wrong
  passwords sent together, 10 sign-ins per profile, the service's name left out, every music call read back by the
  iPhone side, per-profile catalogs + kids, songs through the box with signed pieces, off, device-only keys),
  vmusik_server_mediahub_test (9: Media Hub adds it as a music server, wrong password, a plain Jellyfin isn't one,
  Media Hub's rows leave it out, Apple's V-Musik asks the box / nothing without one, Android refuses to add one, a
  synced one without its flag, the newest wins, Android keeps YouTube Music), music_now_playing_apple_test (5, a video
  clears the lock screen), music_server_keep_awake_test + music_server_standby_warning_test (android session).
- An audit workflow (2026-12-06) found 14 confirmed issues (sign-in race, unbounded bodies, stalled pieces, endless
  tokens, Apple texts naming the service, signed-in state, newest server, music left playing after the server went...):
  all fixed above.
- On this PC against the real service (a temporary test, not kept): Home, search, an album (13 songs), a radio (50),
  lyrics, and a song's playlist (53 pieces) with its pieces streamed through the box (~114 KB each, unchanged).
- App Store: `tools/appstore/check_apple_path.sh` = 0 words, V-Musik's Apple path in the build.

## Windows: keep running in the notification area (2026-12-09)
Owner: "Someone could chose to only use vMusik and we can add a *keep using vMusik server in background operation* that way
it stays alive on Windows and run as a small server for iPhone or TvOS users". V-Musik settings > V-Musik server > **On this
PC** (Windows only, `DesktopTray.supported`):
- **Keep running when VesperTV is closed** (`vesper_music_server_background`, this PC only: `_transferSkipExact`). With the
  server on, `AppExit.quit` (window X / Alt+F4 through window_manager's preventClose, Exit VesperTV, Back's exit) asks
  `AppExit.hideInstead` = `DesktopTray.hideInsteadOfQuit`: the navigator pops to its root and the mini player clears (videos
  stop), `windowManager.hide()`. Tray Quit = `AppExit.quit(force: true)` (players closed, destroy). The server turned off
  while hidden = the window comes back (nothing else would show it).
- **Start with Windows**: HKCU `...\CurrentVersion\Run` value `VesperTV` = `"<this exe>" --background` (only this exe's
  path counts as on; off removes it; turning Keep running off removes it too). `main.cpp` sees `--background` ->
  `FlutterWindow::SetStartHidden` (no Show on the first frame); `DesktopWindow.init` asks `startedHidden` and skips
  show (full screen waits for the first Open: a hidden window isn't made full screen). Setting off = shows as usual.
- **Awake while someone plays**: `MusicServer.lastAudioAt` (an HLS playlist or a signed piece) / `listening` (90 s);
  `DesktopTray` polls every 20 s -> `SetThreadExecutionState(ES_SYSTEM_REQUIRED)` while listening, released after.
- **The icon** (windows/runner/desktop_tray.cpp, channel `vespertv/desktop_tray`, no plugin: tray_manager would have added a
  Linux build dependency): `Shell_NotifyIcon` with the app icon, tip "VesperTV" + status (V-Musik server: on / playing),
  click = `open`, right-click = menu (status, Open VesperTV, Quit), re-added on Explorer's TaskbarCreated. While it shows,
  mutex `Local\VesperTV-tray`: a second VesperTV finds it, posts `kVesperShowMessage` to the first window (class
  FLUTTER_RUNNER_WIN32_WINDOW, title VesperTV) and ends; a second `--background` start just ends.
- Send log: `DesktopTray: ...` (started with Windows, closed to the notification area, window shown again, keep running /
  start with Windows on|off, the PC stays awake / may sleep again).
- Tests: test/desktop_tray_test.dart (6, fake runner + window_manager channels). Windows release build compiled with the
  runner (warnings as errors). **Not run on the PC yet** (the icon, the menu, a real Run-key start, sleep, the firewall
  prompt). Mac (menu bar) / Linux (tray): not done.

## Not checked / not done
- Owner, 2026-12-07: his daughter's iPhone played V-Musik from a box (SEI Robotics, profile Main) on the home Wi-Fi,
  "works flawlessly". The V-Musik tab is in the main tabs (bottom pill), not inside Media Hub: the owner looked in
  Media Hub first. Still unchecked: away from home over Tailscale, background audio with the screen locked, the
  Apple TV, the lock-screen controls, the keep-awake in standby.
- `VesperNowPlaying` (Swift, incl. the interruption / route-change handling) only compiles on the iOS / tvOS CI build:
  not run yet.
- Apple TV has no background audio (`UIBackgroundModes` audio is only in the iPhone's Info.plist): V-Musik stops when
  the Apple TV leaves the app. Owner, 2026-12-06: leave it that way.
- Plain Jellyfin music apps (Finamp...) can sign in but see no music: only VesperTV reads `/VesperMusic/`.
- A computer's own sleep settings decide whether it keeps serving.
