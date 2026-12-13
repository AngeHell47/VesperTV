# V-Musik (music from YouTube Music)

Owner, 2026-12-04: "the music section ... I do like the Square app that uses both YouTube Music and Spotify ...
adapt it to V-Musik", then the choices: **Spotify import only** (no Spotify account or playback), **no Google
sign-in** (signed-out YouTube Music), **music stops the live channel**, **its own tab**, **not in the App Store
builds**, "Keep it organic with quick picks (based on history) and all the rest a music app offers". Layout from
the owner's Square screenshots (mood chips, song grids four rows deep, big square cards, a floating mini player over
the tab pill, Now playing with the title pill, round controls and Now playing / Lyrics / Up next / Sound / Info).
Written fresh in Dart + Kotlin: no code from Square.

Branch `claude/v-musik` (worktree `VesperTV-claude-vmusik`, from main 340a4c17). Platforms: Android (phones and TV
boxes) and computers. Never iPhone / Apple TV (`MusicPlayer.supported` = not `appStoreBuild`).

## Where the music comes from

- **Catalogue**: YouTube Music's own web client, InnerTube `WEB_REMIX` (`services/music/ytm_client.dart`):
  `music.youtube.com/youtubei/v1/search | browse | next | music/get_search_suggestions`, no key, signed out, in the
  app's language (`hl` = `L10n.code`) for the device's country (`gl`). The first answer's `visitorData` is sent
  back (`x-goog-visitor-id`). Readers in `ytm_parser.dart` are lenient: an item they can't read is left out.
  - Mixed search (2025+ layout): a top-result card (`musicCardShelfRenderer`) + rows in `itemSectionRenderer`s
    whose byline starts with the row's kind in the viewer's language ("Song", "Titre"...): `searchRow: true` skips
    it. A filtered search (Songs chip, params `EgWKAQIIAWoQEAMQBBAJEAoQBRAREBAQFQ==`) has `musicShelfRenderer` rows
    without it.
  - Pages: `musicResponsiveHeaderRenderer` (album / playlist; artist in `straplineTextOne`, "13 songs • 1 hour" in
    `secondSubtitle`), `musicImmersiveHeaderRenderer` (artist; its Mix = `startRadioButton` watchEndpoint
    `RDEM...` + params `wAEB`), `musicHeaderRenderer` (moods). Album rows have no picture / album / artist: the
    page's are used (`trackFromListItem(page:)`).
  - **Long playlists**: the song shelf's LAST row is a `continuationItemRenderer` (continuationCommand token):
    `browse {continuation: token}` gives 100 more (`onResponseReceivedActions`). The section list's own
    `nextContinuationData` is "Related playlists", never songs.
  - Radio: `next` with `playlistId: RDAMVM<videoId>` (50 songs) + `nextRadioContinuationData` for 49 more each.
  - Signed-out Home (`FEmusic_home`) gives 2-10 shelves and doesn't page (its token answers nothing); Charts
    (`FEmusic_charts`), New releases (`FEmusic_new_releases`), Moods & genres (`FEmusic_moods_and_genres` + each
    button's `params`) work signed out.
  - Lyrics: YouTube Music's own (plain, LyricFind) from `next` -> tab `MPLYt...` -> browse; timed ones from LRCLIB
    first (`music_lyrics.dart`, `lrclib.net/api/get` then `/api/search`, UA names VesperTV as they ask).
- **The sound** (`YouTubeStreams.resolveAudio`, youtube_streams.dart): the **Vision Pro client's HLS** master
  (same as trailers, visitor id from `sw.js_data`), its audio-only rendition **GROUP-ID 234** (AAC-LC ~128 kbit/s,
  7 s MPEG-TS pieces; 233 = HE-AAC 48k). Measured 2026-12-04: every piece answers 200 to the last one; links last
  6 h (`expiresInSeconds` ~21540; kept until 15 min before). **Not** the single audio files (itag 140 / 251) the
  Android / iPhone clients list: without the token YouTube's own apps make, googlevideo serves bytes up to ~1 MB
  (206 at 1,000,000; 403 at 2,000,000 and for a whole-file GET), a minute of a song.
- **Loudness levelling**: the player answer's `playerConfig.audioConfig` (`perceptualLoudnessDb`,
  `loudnessTargetLkfs` -14): gain = min(0, target - loudness) (YouTube Music turns loud songs down, never up), else
  the rendition's `YT-EXT-ABSOLUTE-LOUDNESS`. Sound > Same loudness for every song (on).
- Bot check: a VPN / data-centre address gets "Sign in to confirm you're not a bot" from the player API (trailers'
  `botCheck`, shared): V-Musik pauses and says so.
- **Signing in does not get past it** (probed 2026-12-08, an office network flagged, LOG-4FAEAK), so the song lookup
  never sends the account. Vision Pro (the one client with a plain audio-only link) answers made-up cookies like no
  cookies: it doesn't read a web sign-in. The clients that do (web, Safari, mobile web, web music) give SABR or
  ciphered links, or HLS whose pieces answer 403 until the `n` value in the address is solved by running YouTube's
  player script (and no audio-only list). TV clients refused signed out; signed in they are ciphered too (yt-dlp).
  Not tried with a real account. Running that script is the only way left, and yt-dlp warns an account used this way
  can be banned.

## Playing

- `MusicPlayer` (services/music/music_player.dart, one for the app) owns the queue, shuffle (the playing song first,
  the rest shuffled; off = the old order + songs added since), repeat, the radio that keeps going (3 songs before
  the end: the radio's next songs, or a radio of an album's / playlist's last song when Autoplay is on), the sleep
  timer (N minutes, or End of this song = the engine pauses at the song's end), plays counted for history (30 s or
  half a short song, once per start) and the queue kept per profile (`vesper_music_queue`, device-only: V-Musik
  opens on it paused). Engine events are matched to the queue **by song id**, not only by place: an event sent
  before a reorder / a new queue reached the engine still names its song.
- **Android: `MusicService.kt`** (app module, media3 1.9.2 = the vendored video player's) - a `MediaSessionService`
  with its own ExoPlayer: the phone's notification, lock screen, headset / Bluetooth buttons, audio focus (a call
  pauses it), becoming-noisy pause, wake lock (network). Queue items are `vmusik://<videoId>` with the HLS type; a
  `ResolvingDataSource` asks Dart for the address when the player opens a song (`MusicLink.resolve`: the loading
  thread waits up to 25 s while the main thread asks Dart), so a 50-song radio costs nothing until each song comes
  up (ExoPlayer prepares the next one ahead). `MusicLink.kt` = MethodChannel `vespertv/music` (setQueue, insert,
  remove, move, skipTo, play, pause, seek, retry, repeat, levelling, pauseAtEnd, state, stop; events song / playing /
  state / tick 1 s / error / stopped / open). The service doesn't restart after its process died
  (`START_NOT_STICKY`) and stops when the app is swiped away (`onTaskRemoved`) or fully exited
  (`cleanUpFlutterEngine` -> `MusicLink.disconnect`): Dart finds the songs, so it goes with the engine. A warm exit
  (Back at the root = moveTaskToBack) keeps the music playing.
- Computers: `MpvMusicEngine` (media_kit, one Player apart from the video players), opens the next song when one
  ends, looks the next one up while a song plays.
- **Music and video never together** (owner): `MusicPlayer.stopVideo` (main.dart: PlaybackService.stop on Android,
  DesktopMiniPlayer.clear on computers) when music starts; `PlaybackService.play` and `openDesktopStream` call
  `pauseForVideo`. Opening V-Musik parks the live channel like Media Hub; back on the guide it plays again only if
  no music plays (`_resumeParkedLive` / `_resumeParkedDesktop`), else it waits behind "Hold > to resume".
- A song that fails: asked again once (`forgetAudio` + `retry`), then skipped with "Couldn't play {title}".

## Library and Home (per profile)

- `MusicLibrary` (music_library.dart): liked songs, the viewer's playlists, saved albums / playlists / artists
  (`vesper_music_library`, synced like favourites) and plays (`vesper_music_history`, device-only: rewritten every
  song, 1500 plays). Read from storage on use (cached by the stored text): a sync or profile switch shows at once.
- Home (music_home.dart, owner: "organic"): **Quick picks** = radios of the 3 songs played most lately (two-week
  half-life weights) + one more from ranks 4-15, taken in turns, without the seeds and songs heard in the last 2
  days (20); **Listen again** (most played in 30 days); **Your stations** (artists played most: their Mix from the
  artist page, else a radio of their song played most); **Forgotten favourites** (3+ plays, none in 3 weeks); then
  YouTube Music's signed-out shelves. Mood chips on top. New = new releases + charts. Radio = stations, song
  radios, moods. Library = Liked songs, History, New playlist, Import from Spotify, your playlists, saved pages.

## Spotify import (spotify_import.dart)

Library > Import from Spotify: a public playlist / album link (typed / pasted; on a TV also from the phone through
the QR page, `PhoneLinkScreen` kind link). Spotify's **embed page** (`open.spotify.com/embed/<kind>/<id>`,
`__NEXT_DATA__` -> `props.pageProps.state.data.entity` name + trackList: title, subtitle = artists joined with
", ", duration ms) - no account, no key. Each song is looked up with YouTube Music's Songs search (4 at a
time) and matched (`bestMatch`): same cleaned title (feat. / Remastered / Radio Edit left out) + one of its artists
(dominant), length within 3 s helps, 20 s off hurts; another artist's same-title song only as the first answer
within 2 s. Saved as the viewer's playlist (source = the link); "N of M songs found".

## Screens (lib/screens/music)

`music_screen.dart` (tabs: TV/computers a top pill like the TV home's, phones the bottom pill + the floating mini
player; Back on a TV: content -> pill -> leave), `music_tabs.dart`, `music_search.dart` (suggestions while typing,
results by kind; the field is `TvTextFieldGate`d), `music_page_screen.dart` (album / playlist / artist / mood and
the viewer's lists), `music_now_playing.dart`, `music_menus.dart` (hold OK / long press on a song: Play next, Add
to queue, Start radio, Like, Add to playlist..., Go to album / artist, Remove from queue / playlist / history),
`music_widgets.dart` (`MusicRows`: Up / Down row to row to the card each row was last on; `SongGridShelf` handles
Up / Down inside its columns first). No live blur anywhere (Now playing's backdrop = the artwork decoded 24 px
wide, stretched). Settings > General > Tabs > V-Musik; Minimalist hides it like Media Hub.

## Square's look, second round (owner's screenshots, 2026-12-04 evening)

- Artist page: the wide photo (`MusicPage.banner`, 1080 px from `musicImmersiveHeaderRenderer`) across the top, faded
  into the page, the name on it in a serif face; Mix · Play (big, white) · Follow (star = saved artist); chips
  "7.23M subscribers" / "67.1M monthly audience" (`subscribers`, `audience`); About (3 lines, MORE / LESS);
  "Top songs ›" opens the artist's whole song list.
- Search: YouTube Music's own filter chips (`MusicSearchResults.filters`: label + params from
  `chipCloudChipRenderer`, already in the viewer's language) after Everything; a chip = one list of that kind
  (`YtmClient.searchFiltered`).
- Song rows: a ⋯ button for touch / mouse (a remote holds OK; no extra stop per row).
- Library: chips Everything / Playlists / Artists / Albums, Search your library (phones, computers), Artists you
  follow (saved artists, round), then the tiles, your playlists, saved playlists and albums.
- Radio: "For you" sections first: the songs of the stations of the three artists played most
  (`MusicHome.radioFor`, kept 3 h).

## Alpha build

The tester build installs beside VesperTV (`com.nox.nox_iptv.alpha`, "VesperTV Alpha"): dev-notes/release.md 0.6.

## Review fixes (alpha 1195 review by the android session, made by the apple session, 2026-12-04)

- **App Store binary (A1, merge blocker):** V-Musik was gated only by `MusicPlayer.supported` (a getter), so an App
  Store build kept the music code and, through `resolveAudio`, YouTubeStreams' player call: `check_binary.py` found
  `/youtubei/v1/` and `/youtubei/v1/player`. Every way in now tests the const `kAppStoreBinary` (`supported`, main.dart,
  settings_catalog, app_preferences `musicTabHidden`, desktop_stream_setup, playback_service, tv_home_screen's parked-live
  checks + `_openMusic`, vesper_host) + early-outs in `YouTubeStreams.resolveAudio` and `YtmClient._call`. Proof (flutter
  assemble with VESPER_APPSTORE + check_binary.py): 0 words on this worktree and on the merged alpha 1196; without the
  define both strings are still there (Android keeps V-Musik).
- **Profile switch (V3):** `switchViewer` cancels the pending 2 s save (it wrote the emptied queue under the new
  profile's key); `saveNow` never erases a queue before `restore()` read that profile's (`_restored`).
- **Commands while the service starts (V1, MusicLink.kt):** commands sent while a start is pending wait in `waiting`, in
  order (the repeat mode after the first queue was always lost). Compile-checked only.
- **Engine settings after a queue (V2):** `_sendEngineSettings` = repeat + Loudness levelling + End of this song after
  every `setQueue` (`_start`, `play()`): levelling Off was never applied after a restart.
- **Lyrics (V4):** an answer for another song is dropped (quick skips).
- **Failures in a row (V5):** the third song in a row that can't play pauses the music with one notice; Play retries it
  (`maxSkipsInRow`, reset when a song plays or a new queue starts). 1 string x 8.
- **Alpha's Transfer / Restore close text (V6):** `{app} will close now...` with `kAppDisplayName` (key renamed in all 8
  languages).
- Tests: music_player_test (+4: V3, V2, V5 x2; tearDown calls `debugReset`, which cancels the save timer).
- **Second round (part 2 of the review):** **unreadable answers (V8):** `YtmClient._read` = `_call` + the parser; a
  parser error (a cast's TypeError when a field changes type) becomes `MusicUnavailable('unreadable')`, so every
  caller's Retry shows (it was a spinner for good); Home's `refresh()` catches anything and shows Retry (a failed
  refresh keeps what Home showed). **Spotify import dialog (V12):** a `DialogRoute` with showGlassMenu's look
  (`GlassFrost`), closed by reference in a `finally` (pop when on top, else `removeRoute`), like
  `runBehindProgressPage`; other errors say YouTube Music's message or "Something went wrong: {p}". **Lyrics (V7):**
  "no lyrics" is kept for the run only when both lookups answered (offline, a timeout or LRCLIB's search error page =
  asked again next time). **Shelf keys (V9):** `'$prefix-$i-$title'` / `'shelf-$i-$title'` (two shelves with one title
  shared a widget key and a remote row). **Song counts (V10):** `trPlural(n, '{n} song', '{n} songs')` (+ `#few` pl /
  uk, `#one` uk), the `{count} songs` key gone from the 8 languages. **Search (V11):** one counter each for
  suggestions, the search and a filter; a new search outdates all three, picking Everything outdates a filter still
  loading. **Other players (V13):** Android Multiview's `_assign` and `TrailerVideo` (title page + card trailers, both
  players) call `pauseForVideo` (gated like the rest, nothing when no music plays). Card trailers start on a card's
  focus: browsing Media Hub with music on now pauses it when a trailer starts (the owner's "never both"; ask him).
  Tests: music_lyrics_test (2, new), ytm_parser_test (+1, V8), music_screen_test (+1, V11).

## YouTube Music account: optional sign-in (android session, 2026-12-05)

Owner: "Anyway to *link* my YouTube/Gmail account to V musik- to get my quick picks and all that?", then "Do option one.
It's optional and doesn't break our no data collection since we don't keep anything on our server and logging from phone as
we usually do", and on the TV route: "VesperTV on the phone" (a phone's browser can't hand a Google sign-in to another
device). Done the way Metrolist / InnerTune / SimpMusic do it: Google's own sign-in page in a web view, then
music.youtube.com's cookies. Google's device-code sign-in (google.com/device) was the other option, refused: it needs a
Google Cloud app in the owner's name, shows "unverified app" to users and is capped at 100 of them.

- **Sign-in page** (`screens/music/music_google_sign_in.dart`): flutter_inappwebview, Android in texture mode (as the
  trailers' web view), Windows in its own WebView2 folder (`ytm_sign_in`, deleted after); Linux has no web view (Use your
  phone). Starts at YouTube Music's own Sign in link (ServiceLogin ... next=music.youtube.com); done = on
  music.youtube.com with SAPISID + a SID cookie (`YtmSignIn.signedIn`). The web view is wiped right away (all cookies =
  the whole Google session, web storage) and again when the page closes; only music.youtube.com's cookies are kept.
  Android's user agent loses "; wv" and "Version/4.0" (Google turns away sign-ins in app web views by that mark).
  **The remote on that page** (apple session, alpha 1198 on the TV emulator: the D-pad only reached the app bar's back
  arrow, the web view never had Android's focus): on Android the page sits in a `Focus` whose `onKeyEvent` returns
  `KeyEventResult.skipRemainingHandlers` (FlutterView then hands each key to the focused Android view), and once the page
  loads `WebViewFocus.kt` (channel `vespertv/webview_focus`) gives the shown web view on top Android's focus, so its own
  D-pad navigation and keyboard work as in a TV browser. Back still closes through PopScope.
- **Requests** (`YtmClient`): signed in = `cookie` + `authorization: SAPISIDHASH <time>_<sha1("time SAPISID
  https://music.youtube.com")>` + `x-goog-authuser: 0` + `x-origin`, and no anonymous `visitorData`. Set-Cookie answers
  renew the stored cookies (`YtmAccounts.renewed`, saved 5 s later). HTTP 401 = the sign-in is marked expired and the page
  is asked again signed out; an answer whose tracking params say `logged_in` 0 = expired too. Expired: V-Musik is signed
  out, Home and V-Musik settings say "YouTube Music signed this device out" with Sign in again.
- **Storage** (`services/music/ytm_account.dart`): `YtmAccounts`, one `YtmSignIn` per profile, in its own file, never in
  the settings store, so Transfer, backups, sync, Send log and the AI tools never see it. Android:
  `no_backup/ytm_accounts.json` (Android's own backup and its copy to a new phone leave that folder out), sealed with an
  AndroidKeyStore AES-GCM key (`SecretBox.kt`, alias `vespertv_secret_box`, not exportable: a copied file opens nowhere
  else); a box whose Keystore fails keeps it unsealed in the same folder. Computers: the app's support folder. A deleted
  profile's sign-in is forgotten (`ViewerProfileService.deleteProfile`).
- **Use your phone** (`services/music/ytm_link.dart`): the TV serves a page on port 8934 (else any) at
  `/y/<token>`; the QR is `http://<lan-ip>:<port>/y/<token>#<key>` (the key after the `#`, which browsers never send). The
  page's button is `intent://ytm?h=&t=&k=&n=#Intent;scheme=vespertv(-alpha);package=<this build's app>;S.browser_fallback_url=...#noapp;end`
  (without the app: "VesperTV isn't on this phone"). The phone (`YtmLinkBridge.kt` -> `YtmLinks` -> `MusicLinkForTvScreen`)
  signs in to Google there, seals the cookies with AES-GCM (the QR's key, AAD `vesper-ytm|<token>`) and POSTs them to
  `/y/<token>/in`; the TV checks them with YouTube Music's account menu and keeps them for the profile that asked. The
  phone only ever sends to a home-network address (10/8, 172.16/12, 192.168/16) and keeps nothing. The TV's server stops
  after one sign-in, 5 bad tries or 10 minutes. Nothing goes through pair.vespertv.app.
- **Signed in**: Home = the account's own `FEmusic_home` (its Quick picks, Listen again, mixes; `MusicHomeData.signedIn`,
  kept 15 minutes per sign-in); the rows made from this device's plays only when that Home doesn't come. Library
  (`YtmLibrary`): Your YouTube Music playlists (`FEmusic_liked_playlists`, Liked Music = `VLLM` among them, Episodes for
  later `VLSE` left out), albums (`FEmusic_liked_albums`), artists you follow (`FEmusic_library_corpus_artists`), up to 3
  more pages each, kept 10 minutes. A like in V-Musik = `like/like` / `like/removelike` on the account
  (`MusicLibrary.onLiked`). A counted play (30 s) = the account's history (`MusicPlayer.onPlayCounted` ->
  `YtmClient.addToHistory`: WEB_REMIX `player` signed in, then its `playbackTracking.videostatsPlaybackUrl` on
  music.youtube.com with `ver=2&c=WEB_REMIX&cpn=<16>`), switch "Add songs played here to my YouTube history" (on).
- **Where**: V-Musik settings (`screens/music/music_settings_screen.dart`): the Settings slot at the end of the tabs pill
  (TV boxes, computers), the round button at the top of Home (phones), Library > Your music > YouTube Music, and Settings >
  General > Tabs > V-Musik settings. Owner, same day: "I also don't see the settings for Musik".
- **Not checked**: a real sign-in (Claude never signs in with the owner's account), the D-pad inside the sign-in page on a
  TV box, whether Google ever refuses the page in the web view, brand accounts (always `x-goog-authuser: 0`, no account
  picker), the history ping actually landing in YouTube history. Tests: test/ytm_account_test.dart (18).

## Merge the bars when scrolling (phones, 2026-12-05)

Owner (Square screenshots): "at the top of the page it's two rows exactly like us. When scrolling down it merged into one
... Hitting the home hides the player bar and show the main row as a whole. Scrolling again merge them once more until you
hit home or scroll all the way to the top of the page". V-Musik settings > Look (phones only), off, per profile
(`MusicPlayer.mergeBars`, `mergeBars` in the music settings JSON). `MusicScreen._onScroll` reads the page's own vertical
list (depth 0): scrolled down = one bar (`_MergedBar`: round Home, the compact mini player with Play / Pause, round
Search); its Home = the whole tab row without the player (`_tabsShown`) until the next drag; the top of the page or another
tab = both bars. Only while a song is loaded and the keyboard is down. Not run on a phone yet.

## Import from Spotify: the whole library + through YouTube Music (2026-12-05)

Owner: "Build option 1 and 2 these settings should all be within V musik as eventually I might make it that a user can
turn off everything else and only use vesper for V-Musik if they choose to ... Almost as if V-Musik is a standalone app
within vesper". Library > Import from Spotify and V-Musik settings > Import open `SpotifyImportScreen`
(`screens/music/spotify_import_screen.dart`): Your whole Spotify library / One playlist or album (the link import as
before) / Through your YouTube Music account (a guide: a transfer service such as TuneMyMusic or Soundiiz, then the
sign-in; QR codes on a TV, links elsewhere). V-Musik settings also gained **Startup > Open VesperTV on V-Musik** (the same
device-only `vesper_start_section` as Settings > Profiles & startup > Open on).

- **The file** (`services/music/spotify_export.dart`): Spotify > Account > Privacy > Download your data > Account data, a
  ZIP (`my_spotify_data.zip`, a "Spotify Account Data" folder) or its JSON files. Read: `YourLibrary.json` (`tracks` =
  Liked Songs: track / artist / album; `albums`; `artists`), `Playlist1.json`... (`playlists[].items[].track`:
  trackName / artistName; episodes and local files skipped), `StreamingHistory_music_*.json` (endTime UTC / artistName /
  trackName / msPlayed) or Extended history's `Streaming_History_Audio_*.json` (ts / master_metadata_* / ms_played).
  Quick picks seed = the 40 songs played most (30 s or more) in the 90 days before the file's newest play, up to 10 play
  times each. Formats from Spotify's "Understanding your data" page and the fields people read from real downloads; the
  reader is lenient (an unknown file or field is skipped). Not yet run on a real download.
- **Getting it here**: phones and computers = the system file picker (file_selector: zip / json); TV boxes (and Linux) =
  `SpotifyFileServer` (`services/music/spotify_file_server.dart`): a page on port 8935 (else any) at `/s/<token>` that any
  phone's browser opens from the QR (iPhone too, no app): pick the ZIP, it POSTs to `/s/<token>/file?name=`, then
  `/s/<token>/done` reads it (on an isolate: `readSpotifyUpload`) and the TV moves on; 64 MB a file, 160 MB in all, 15 min,
  never through pair.vespertv.app.
- **The import** (`SpotifyLibraryImport`, `services/music/spotify_library_import.dart`): each song once whatever lists
  hold it (`SpotifyExport.keyOf`), looked up with `searchSongs` + `bestMatch` (the link import's matcher: the download has
  no song lengths, so only a same-artist match counts), 2 at a time with 350 ms between (thousands of searches at once
  could make YouTube ask this connection to prove it isn't a bot, which stops the music too); 8 lookups in a row without
  an answer = stop, what was found is kept (`stopped`: "import the same file again later"). Albums / artists: one
  `search` each (`pickAlbum`: title + artist in the card's line; `pickArtist`: the same name). Then ONE library save
  (`MusicLibrary.importLibrary`: no `onLiked`, Liked Songs on top in their order, a playlist an earlier import made
  (`source: spotify:export`) is replaced by name, saved items added once) and `importPlays` for the Quick picks. Stop =
  nothing added. It runs whatever screen is open; Library shows "Importing from Spotify: n of N".
- **The YouTube Music account too** (a switch, only signed in, off): each liked song `like/like`, each playlist a PRIVATE
  `playlist/create` (100 songs, then `browse/edit_playlist` ACTION_ADD_VIDEO 100 at a time). Albums / artists stay in
  V-Musik's library. Not run against a real account.
- Tests: test/spotify_library_import_test.dart (8: the files, the ZIP, extended history, each song once + one save + the
  account untouched + a second import, YouTube Music not answering, Stop, album / artist picks, the TV's upload page).

## Open on V-Musik (2026-12-05)

Owner: "Profiles and startup - launch on - V musik for me that's the most important part as I'd use my vesperTv app on
my.phone for the music 90% of the time. And keep that setting out of the sync". Settings > Profiles & startup > Startup >
Open on gains V-Musik (`AppPreferences.startSections` 'music', offered by `availableStartSections` only where
`AppPreferences.musicSupported` (set in main.dart's V-Musik block) and V-Musik isn't hidden; `effectiveStartSection`
falls back otherwise). main.dart's startup destinations open `MusicScreen` over the root, with the start section's crash
guard. No live channel resumes at start with it (`_autoResumeLastChannel`: "Open on V-Musik"; the early resume already
needs TV). The key `vesper_start_section` was already device-only for sync (`_syncSkipExact`); a Transfer or backup
still takes it to the new device (owner, 2026-11-12). test/startup_options_test.dart (+1).

Same change: `MusicPlayer.restore` resets autoplay / levelling / merged bars to their defaults before reading the profile's
own settings (a profile without saved settings kept the previous profile's switches).

## Remote, search and kids round (android session, 2026-12-05 evening)

Owner's screenshot (search "old number sev": racy music videos by Alex Angel / Kochief in Videos) + three remote reports:

- **Videos that share the words typed** (`services/music/music_search_filter.dart`, `MusicSearchFilter`): for a
  half-typed or vague search YouTube Music pads Videos with popular music videos; Restricted Mode doesn't drop them
  (not age-restricted: the same query with `enableSafetyMode` still returned two of them, checked against the API).
  A video stays when its title / artists / album share at least half of the words typed (one for one or two
  words; words like "the", "de", "feat" not counted), each matching the start of a word ("sev" = "seven"). Applied
  to the mixed search's Videos row and to the suggestions' quick results; the Videos chip (an explicit choice)
  is left as YouTube answers. `MusicTrack.isVideo` (OMV / UGC, set by every parser from `videoTypeOf`, not saved).
- **Kids profiles** (`YtmClient.kidsProfile`, set by main.dart from `ViewerProfileService.isActiveRestricted`):
  every request carries `context.user.enableSafetyMode = true`, and no music video is listed anywhere
  (`MusicKids`: search's Videos row, Videos chip (params `EgWKAQIQAW...`, the same in every language), a video as
  the top result or in the quick results; Home / New / charts shelves and page shelves lose their videos, an
  emptied shelf goes). Radio / queues are left as they are (Restricted Mode applies there).
- **Rows stop at their ends** (owner: "when you scroll to their end they wrap to another row ... brings you to what
  feels like a random spot on that list"): Left / Right went to Flutter's own direction search, which at a row's
  end took the nearest card of another row (the Songs grid: Right past Albums landed on `music-songs-7` and moved
  the grid's place). `MusicRowsKeys` now moves Left / Right through the focused row (`MusicRows.side`,
  `MusicRowHandle.step`; lazy rows give their `count`), the ends keep the remote; the Songs grid keeps its own 2-D
  keys. `MusicRowHandle` checks a node is mounted (Flutter never clears a node's context: CLAUDE.md §10), jumps to a
  card not built yet and falls back to the nearest built one (never a deferred focus that jumps later).
- **A TV's mini player is a small pill** (`MusicTvMiniBar`, 400 px at the bottom centre over the page; the page's
  bottom padding grows through `PhonePillInset`): with the remote on it, it opens into the whole bar (860 px:
  Previous / Play / Next), Up = back where the remote was. **Hold Down 2 s** anywhere = the bar, **hold Up 2 s** =
  the tabs pill (`MusicHoldKeys`: a listening HardwareKeyboard handler; the press moves as usual until then, the rest
  of the press is swallowed with `HeldKeySwallow`). Album / artist pages too (hold Up = the page's first row).
  **Fire Stick (owner, 2026-12-05: "Hold up or hold down didn't jump ... It simply rapids fire"):** a remote can send a
  held arrow as Android repeats, as new presses (Android gets a press with no release between; Flutter's embedding then
  makes a release up before each one, `KeyUpEvent.synthesized`, KeyEmbedderResponder) or as press, release, press...
  Each release cancelled the two seconds, so the list raced on. A hold now lasts while the key keeps coming: repeats, a
  made-up release, or a press within `HeldKeySwallow.repeatGap` (90 ms) of a release; the two seconds ending between a
  release and the next press = that press acts. `HeldKeySwallow` keeps swallowing through those releases too (shared
  with the player's arrow holds and the Sources drawer's Back). Send log: `MusicHold: Down held 2.0 s (repeats N,
  made-up releases N, quick re-presses N): moved` for every hold of 1 s or more = which way this remote sends a hold.
  The player's arrow holds (`PlayerScreen._onArrowHoldKey`) still end on any release: on such a remote a hold there
  acts as repeated presses (not changed; the `MusicHold:` line says whether the Fire Stick is one).
  Computers keep the full-width bar.
- **Typing in search: Down to the suggestions** (onn box user: "once you see your result, but haven't finished
  typing, you cannot go down to those results"): Google TV's Gboard floats (no inset) and Back closes it without
  telling the app, so the field stayed "typing" and Down moved the cursor. Reproduced on the Android TV emulator
  (alpha 1198). `TvTextFieldGate` now asks Android when an arrow reaches a typing field with no inset
  (`com.nox.nox_iptv/device_type` `keyboardShown` = `rootWindowInsets.isVisible(ime())`, Android 11+; the emulator's
  window dump shows the IME source visible=true / false around Back): hidden = typing ends and the arrow moves focus.
  Fire OS keeps its own path; before Android 11 = as before.
- The Songs grid gave its rows 64 px; a row is 69 (picture 52 + padding 12 + focus ring 5): the 4th row spilled 12 px
  into the next shelf (`SongRow.extent`).

Tests: music_search_filter_test (9), music_tv_remote_test (2: fails on the old code with `music-songs-7`),
tv_text_field_gate_floating_test (5).

## Vesper AI and AI apps: the music tool (android session, 2026-12-05 night)

Owner: "Does the AI MCP connector has any skill on the musik" (it had `open` section music and the Hide V-Musik / Open on
settings only) -> "Yes and also create a XYZ playlist with # songs. And someone could even add artists names as references
or specifications". Tool `music` (`lib/services/vesper_ai/music_tool.dart`, part of vesper_tools.dart; Vesper in the app and
both connectors, TV and phone): actions search (refs: `t` songs, `c` albums / artists / YouTube Music playlists, `p` V-Musik
playlists, in `VesperToolbox.refFor`), play (a song = `playSong`: it + its radio; an artist = its Mix through `playRadio`,
shuffle = top songs; an album / playlist = `page().tracks` -> `playList`; a `p` ref or "liked"; show = `openNowPlaying`),
pause / resume / next / previous, now_playing (song, state, position, next 10), queue (refs / songs / query, next = after
this song), like, playlists, **create_playlist** and **add_to_playlist**: the AI's own picks ("Artist - Title", looked up with
`searchSongs` + the Spotify import's `bestMatch`, tried both ways round, 4 at a time) go first in its order, then each
reference artist's pool taken in turn up to count (1-100, default 25): their top 2 songs, YouTube Music's radio of their Mix
(or of their first song), then the rest of their top songs; `only_artists` = their top songs + their whole song list
(`allSongs`). A song already in (same video, or the same title after `cleanSongTitle` + same first artist: remasters, radio
edits, feat.) is left out; add_to_playlist also skips what the playlist has. Kids profiles: `MusicKids` (no videos) on
every list. Remote apps: `_confirmRemote` (Ask on the TV first) before music starts and before a playlist is made / added
to (2 new strings x 8). Run starts with `if (kAppStoreBinary || !MusicPlayer.supported)`: App Store builds drop the rest.
Manual: vesper_help topic "music" (+ an overview line). Local V-Musik playlists only (not the signed-in account's own
playlists). test/vesper_music_tool_test.dart (8, fake YtmClient through `debugMusicToolYtm`). AI apps must reconnect their
connector to see the tool.

## Settings in sections, Look, Storage, Sound (android session + a sound worker, 2026-12-05 night)

Owner, with a music app's settings screenshots (Playback: Sound / Listening / Lyrics / Covers cards; an equalizer; Glass;
Downloads and storage; App): "Just some more settings we can add. Also have dedicated sections for settings instead of a
plain list we have now"; he picked Sound, Storage & clean-up and Glass look (not crossfade / lyrics).

- **Sections** (`music_settings_screen.dart`, widgets in `music_settings_parts.dart`): the first page is
  `MusicSettingsSection` rows (account (its picture once signed in), Playback, Look, Import from Spotify, Storage, App); each
  opens a `MusicSettingsPage` of `MusicSettingsCard`s that open in place (chevron; open state kept per card id while the app
  runs, `debugReset` for tests). Rows: `MusicSettingSwitch`, `MusicSettingLink`, `MusicSettingChoice` (chips),
  `MusicSettingSlider`, `MusicSettingColours`. Cards and sections are a `Material` (ListTile ink asserts on a coloured
  DecoratedBox). The account moved to `MusicAccountScreen` (`openMusicAccount`: Home's "Sign in again", Library's account
  tile and the Spotify guide's button go straight there). TV: the first row / card has the remote (autofocus).
- **Look** (`music_glass_screen.dart`, `MusicLook` in services/music/music_look.dart, key `vesper_music_look` per profile,
  synced): phones get a live preview + Glass card (Frost on/off, Frost amount 4-40, Colour 20-100 %, Tint (none + 9 dots),
  Light along the edge, Back to the first look) + Bars (Merge the bars); every device: Now playing background (the cover's
  colours / Lighter / Black / **Album art**: `_Backdrop` in music_now_playing.dart; Album art (2026-12-10, owner's Homatics
  photo: "can the album fills the screen as a backdrop") = the cover asked at 1280 px (`thumbnailAt`), decoded at the screen's
  width in device pixels (<= 1920), `BoxFit.cover`, a still image under fixed shades (no live blur), crossfading on a new song;
  a left-to-right shade (darker under the controls) on the wide page, top-to-bottom on the tall one, +a side dim while a panel
  (lyrics / queue) is open. On a TV the square cover on the left is left out in that mode (the controls keep their place); phones
  and landscape off a TV keep it. `MusicBackdrop.art`: an older build reading the unknown name keeps the cover's colours.
  test/music_art_backdrop_test.dart). The glass is `PillGlass` on `PhonePillShell` /
  `PhonePillBar` (null = the app's look: the TV home's and Media Hub's pills are unchanged); V-Musik's phone tabs, the
  merged bar's round buttons and the phone mini player (now a `PhonePillShell`) use `MusicLook.instance.glass` and rebuild
  on it. TV pill / computer bar unchanged.
- **Storage** (`music_storage_screen.dart`): total + bar + Covers (their cache folder), Library ("{liked} liked songs,
  {playlists} playlists": the saved JSON's size), Listening history, Queue; Cleaning up: Clear covers, Clear listening
  history (asks; `MusicLibrary.clearHistory`, the library stays). Covers now have their own cache (`MusicCovers`:
  `persistentCacheManager('vmusik_covers', 2000 files, 60 days)` beside the posters' `noxplayer_posters`, measured with
  `persistentCacheBytes`): they shared the posters' 1500 files and pushed each other out. `_PersistentFileSystem` ignores
  its folder future's error until asked (no path plugin in tests = no unhandled error).
- **App**: Startup (Open VesperTV on V-Musik) + Language (says V-Musik speaks VesperTV's language; no picker: a language
  change remounts the home screen).
- **Playback > Sound**: Equalizer (`openMusicEqualizer`, value `eqSummary`), Output (`showMusicOutputPicker`,
  `outputSummary`), Sound quality chips (High / Data saver, `qualityDetail` under the title), Same loudness; Listening: Keep
  playing similar songs. `MusicSound.instance` is swappable for tests (a page that listens starts following the outputs:
  on a test machine that would open a real mpv player).
- Tests: test/music_settings_sections_test.dart (7: sections + cards, TV walk, Look persists + preview blur, Storage asks
  + clears, sizes, `PillGlass`). Strings: 43 + 1 x 8 by a Sonnet translator, the sound worker's 46 x 8, all in the main maps
  (`kFr`...), never the `k..Streams` maps (the music tool's 2 strings had landed there: moved).

### Sound: equalizer, output device, Data saver (the sound worker's notes)

Owner, from a music app's "Sound: source, quality and effects" screenshots: a 10-band equalizer (31 62 125 250 500 1k 2k 4k 8k 16k, "Touch and drag the bands"), Preamp, Reset to flat, the 15 presets + Save as preset, and DEVICES ("Phone speaker · In use now ✓"). Built on branch claude/v-musik (uncommitted). The settings pages that link to these (V-Musik settings > Sound) are the lead's.

### Dart API (lib/services/music/music_sound.dart)

`MusicSound extends ChangeNotifier`, `MusicSound.instance`.
- Equalizer: `eqOn`, `bands` (10 x dB, `musicEqBands` = [31 ... 16000]), `preamp` (dB), `presets` (15 built-ins `MusicEqPreset.builtIns` + `savedPresets`), `matchingPreset` (the preset whose curve the bands are on, ±0.25 dB; the one picked/saved last wins a tie; null = Custom), `isFlat`, `eqSummary` ("Turned off" / preset name / "Custom"). Methods: `setEqOn`, `setBand(i, db)`, `nudgeBand(i, steps)`, `setPreamp`, `nudgePreamp`, `applyPreset`, `resetToFlat` (bands + preamp to 0), `savePreset(name)` (same name = replaced; empty = null), `deletePreset` (the viewer's only). ±12 dB, half dB steps. Moving a band or picking a preset turns the equalizer on. Presets are band curves; the preamp is separate.
- `MusicEqPreset`: `id`, `name` (built-ins: English, translated by `label`), `bands`, `builtIn`, `label`.
- Output: `outputsSupported`, `outputs` (List<MusicOutput>: `id`, `kind`, `name`, `inUse`, `label`, `detail`), `outputId` (null = Automatic), `chosenOutput`, `outputConnected`, `outputInUse`, `setOutput(MusicOutput?)`, `refreshOutputs()`, `outputSummary` ("Automatic · Phone speaker" / "WH-1000XM5" / "WH-1000XM5 · Not connected"). While anything listens to MusicSound, the list follows devices coming and going (addListener/removeListener start/stop the player's device watch).
- Quality: `qualitySupported`, `quality` (`MusicQuality.high` / `.saver`), `dataSaver`, `setQuality`, `qualitySummary`, static `qualityLabel(q)` ("High" / "Data saver"), `qualityDetail(q)` ("AAC, about 130 kbit/s" / "HE-AAC, about 50 kbit/s: less than half the data"). A change applies from the next song.
- Helpers: `musicEqBandLabel(hz)` ("1k"), `musicDbLabel(db)` ("+3.5 dB"), `MusicSound.responseDb(bands, hz, {preamp})` (the filters' real curve), `MusicSound.peakDb(bands)`.
- Lifecycle: `load()` (main.dart's V-Musik block, right after `MusicPlayer.storageHook`; getters also load on first use), `applyTo(target)` (MusicPlayer._sendEngineSettings after every queue), `saveNow()` (saves are debounced 400 ms).

Pages:
- `lib/screens/music/music_equalizer_screen.dart`: `MusicEqualizerScreen()` / `openMusicEqualizer(context)`.
- `lib/screens/music/music_output_picker.dart`: `showMusicOutputPicker(context)` (a glass menu: Automatic + outputs, "In use now", check on the picked one, a picked-but-away row "Not connected: the system's choice plays until it's back").

### Storage

One key for the device (every profile): `AppConstants.keyMusicSound` = `vesper_music_sound` (JSON: on, bands, preamp, presets, preset, output {id, name, kind}, quality), `StorageService.getMusicSound / setMusicSound`. In `_transferOnlySkipPrefixes` (like V-Musik's history and queue): never synced, never transferred; a backup keeps it (it goes back onto the same device). Tested (exportForTransfer / exportForSync without it, exportForBackup with it).

### Android

- `MusicEqualizer.kt`: `MusicEqSettings` (on, 10 gains, preamp; clamped ±15), `MusicEq.settings` (volatile, written by MusicLink, read on the audio thread), `MusicEqCore` (the maths, no Android/media3: JVM-testable), `MusicEqualizerProcessor : BaseAudioProcessor`.
  - Per channel, ten RBJ-cookbook peaking biquads (Q 1.41 = one octave), transposed direct form II in double; preamp; a peak limiter (ceiling 0.966 = -0.3 dBFS, instant attack, 150 ms release, channels linked) so boosts never clip 16-bit samples.
  - Changes while playing glide: gains and preamp move to the new values with a ~30 ms time constant, filters redesigned every 32 frames, the preamp ramped per sample: no clicks (tested: the largest step between samples never exceeds a clean sine's).
  - A band back at 0 dB is skipped (exact pass-through); off or flat with the limiter at rest = the song's samples copied untouched.
  - 16-bit and float PCM; other formats = the processor stays inactive (never fails a song). A broken (NaN) sample resets the filters. Flush (seek, new stream) = clean filters on the current settings.
  - media3 1.9.2 runs custom processors only on its 16-bit path (`toInt16PcmAudioProcessor` + the chain; float output is off by default), so in practice it's 16-bit. Emulator: the AudioTrack is 16-bit stereo 44.1 kHz.
- `MusicService.kt`: `ExoPlayer.Builder(this, MusicRenderers(...))`, `MusicRenderers : DefaultRenderersFactory` overriding `buildAudioSink` (the same DefaultAudioSink as media3 builds, + `setAudioProcessors(equalizer)`). Only V-Musik's player: live TV / movies (vendored video player) untouched.
- Output: `MusicOutputs.kt` lists AudioManager outputs worth offering (speaker, wired, USB, Bluetooth A2DP + LE, hearing aid, HDMI, HDMI ARC/eARC, line, optical, dock; not earpiece, SCO, telephony, remote submix, echo reference, bus, the safe speaker), each once, by a key `kind|address` (else `kind|name`), never Android's device id (it changes on reconnect). In use: the picked one when connected; else `AudioManager.getAudioDevicesForAttributes(music)` on Android 13+, a guess in Android's media order before (hearing aid > Bluetooth > USB > wired > dock > line > HDMI ARC > HDMI > optical > speaker). `MusicLink.outputKey` keeps the choice; `MusicService.applyOutput()` = `player.setPreferredAudioDevice(find(key))` at start and on every device change (an AudioDeviceCallback in the service: a device that comes back has a new id). Not connected = null = the system's choice.
- `MusicLink.kt`: methods `equalizer` {on, bands, preamp}, `outputs`, `watchOutputs` {on} (an AudioDeviceCallback that sends `outputs` to Dart), `output` {id}. None starts the service. Device events go to Dart as their own method (`outputs`), never as queue `event`s.
- Data saver: `AndroidMusicEngine` answers the service's `resolve` with `audio.playlistFor(saver: MusicSound.instance.dataSaver)`.

### Computers (mpv)

- Equalizer = mpv `af` `lavfi=[equalizer=f=31:t=q:w=1.41:g=5.5,...]` (FFmpeg's peaking `equalizer`, same filters as Android), only bands that aren't flat; '' when off or flat. Applied at most every 150 ms while a band is dragged (each `af` change rebuilds mpv's filters).
- media_kit's Windows libmpv (mpv 0.36 / FFmpeg 6.0) was checked: it has FFmpeg's `equalizer` (its options are in the DLL) but no `volume`, `alimiter`, `acompressor`, `dynaudnorm`, `firequalizer`. So the preamp goes into mpv's volume, lowered by the curve's highest boost (`peakDb`): the equalizer alone never pushes a song past full scale (headroom instead of Android's limiter). A positive preamp is the viewer's own boost. `volume-max` 200 on V-Musik's player.
- mpv cubes its volume (gain = (volume/100)³). The engine set 100 x linear gain for levelling, so a -3 dB levelling became about -9 dB on computers. Now 100 x cube root of (levelling x equalizer gain). This is a fix to the existing levelling on computers.
- Output = mpv `audio-device` from `audio-device-list` (media_kit `state.audioDevices`, `setAudioDevice`): only the system driver's devices (pipewire > pulse > wasapi > coreaudio > alsa; mpv lists each device once per driver), "auto" = Automatic. A picked device is used only while it's in mpv's list (a missing device leaves mpv silent); re-applied when the list changes. No "in use" for Automatic (mpv doesn't say which device auto picked).
- The mpv player isn't started at app start for any of this; the device list is read when something shows it.

### Audio quality (Data saver)

Probed 2026-12-05 against the real API (3 songs): the Vision Pro HLS master lists exactly two audio renditions, GROUP-ID 233 and 234, same loudness tag. 234 = `mp4a.40.2` AAC-LC (~131 kbit/s: first piece 86 KB / 5.24 s), 233 = `mp4a.40.5` HE-AAC (~50 kbit/s: 33 KB, 38 % of 234's). `audioSaverRenditionOf(master, base)` reads 233; `YouTubeAudioStream.saverPlaylist` keeps it beside `playlist`; `playlistFor(saver:)` picks when a song opens (a kept lookup serves both, no new player call). No 233 listed = the song plays 234. High stays the default.

### Checked

- JVM (android/app/src/test): MusicEqualizerTest (10: each band's gain at its centre, 0 dB pass-through, off/flat idle, +6 dB tone, limiter ceiling with +12 dB bass + 6 dB preamp, glide without clicks mid-stream, NaN, the real media3 processor 16-bit off/on/clamped, float, other formats inactive), MusicOutputsTest (4). `:app:compileReleaseKotlin` OK.
- Dart: test/music_sound_test.dart (20), test/music_equalizer_screen_test.dart (4: TV remote walk through bands / preamp / side column / presets / Reset / Back; hold OK deletes a saved preset; touch drag + Save as preset + ✕; Output picker incl. a device plugged in while open). Also music_player_test, youtube_audio_test, backup_test, cloud_sync_test, music_tv_remote_test, tv_text_field_gate_guard_test pass. `flutter analyze` 16 (baseline).
- Android TV emulator (API 36), alpha 1.0.75-alpha.9102: V-Musik plays through the new renderers factory with the processor in the sink (equalizer off = pass-through path), no errors; AudioTrack 16-bit stereo 44.1 kHz, levelling -4.6 dB. (That APK predates two text-only fixes: "Turned off" and a TV's speaker named "Built-in speaker", via DeviceTypeService.television.) The emulator now has versionCode 9102: a lower alpha build needs `adb install -r -d`.

### Not checked

- The equalizer's active path on a device (the emulator image has no root to seed the setting, and the pages aren't linked yet): its sound, CPU on a weak box (estimate: 10 biquads x 2 channels at 44.1 kHz in double, about 1 M biquad steps a second, bypassed bands skipped).
- Output switching on real hardware (Bluetooth / USB / HDMI ARC), `getAudioDevicesForAttributes` answers, the < Android 13 guess, Fire OS.
- Data saver at runtime (unit-tested: the rendition picked and handed to the players).
- Computers: the `af` chain and output picking with real mpv (only the strings / filtering are unit-tested), macOS/Linux libmpv filters, the cubic volume fix by ear.
- The pages' look on a phone and TV screen (widget-tested only).

## Watch the song's video (a video worker, 2026-12-05 night)

Owner: "I'd like to be able to watch the songs video if there is one." Now playing gets a **Video** pill (top bar, left of
the ⋯ button) when the song playing has a music video, and the song hold menu gets **Watch the video** for a track whose
video is already known. The video plays full screen with picture and sound; the music pauses meanwhile and carries on after.
Android + computers only, never kids profiles, never Apple builds.

### How a song's video is found (`services/music/music_video.dart`, `MusicVideos`)

- **A music video is its own**: `MusicTrack.isVideo` (OMV / UGC) -> `watchVideoId` = its own id.
- **Signed in: YouTube Music's own Song / Video pair** in the `next` answer (what `YtmClient.radio` asks). A paired row is
  ```
  playlistPanelVideoWrapperRenderer: {
    primaryRenderer: { playlistPanelVideoRenderer: <the song, ATV> },
    counterpart: [ { counterpartRenderer: { playlistPanelVideoRenderer: <its video, OMV> } } ]
  }
  ```
  (the shape ytmusicapi reads: `parsers/watch.py`, `result[PPVWR]["counterpart"][0]["counterpartRenderer"][PPVR]`,
  then `result[PPVWR]["primaryRenderer"]`). `parseQueue` puts the video on the song (`MusicTrack.musicVideoId`) and no
  longer lists the counterpart as a queue entry of its own; a video's pair (its song) is never taken as "its video";
  `MusicRadio.paired` = the answer had pairs (then a song without one has none: no search).
  **Before this change a signed-in radio with pairs would have listed every song's video right after the song**
  (`findAll(json, 'playlistPanelVideoRenderer')` also walks into the counterpart). Not seen live: signed-in answers
  couldn't be recorded (Claude never signs in with the owner's account).
- **Signed out, YouTube Music never pairs** (probed 2026-12-05 with throwaway scripts, deleted): `next` with
  `playlistId: RDAMVM<id>` for Blinding Lights, Shape of You, Never Gonna Give You Up, Bohemian Rhapsody, Levitating, Get
  Lucky, Motherboard, from WEB_REMIX 1.20251201 and 1.20261204, ANDROID_MUSIC 7.27.52, IOS_MUSIC 7.27.0, `isAudioOnly`
  true and false, with `watchEndpointMusicSupportedConfigs` (ATV), with the visitor id sent back: 0 wrappers, 0
  "counterpart", 0 OMV anywhere in the answers (only `playlistPanelVideoRenderer` rows, all ATV).
- So, signed out (or a signed-in answer without pairs), the video is looked for the way a viewer would:
  1. **YouTube Music's Videos-chip search** for `"<cleanSongTitle(title)> <first artist>"` (params
     `EgWKAQIQAWoSEAUQCRAOEAMQBBAQEAoQFRAR`, read from a search's chips; `YtmClient.searchFiltered`).
  2. Missed: **the artist page's first row of videos** (its "Videos" row, before "Live performances"; `YtmClient.page`).
  The search's answers **vary between requests**: Blinding Lights' official video (4NRXx6U8ABQ) was missing from the first
  five in one run and first in another; the artist page had it both times.
- **Matching** (`bestMusicVideo`, `musicTitleKey`): a video (OMV / UGC) by one of the song's artists (artist id or folded
  name; on the artist page any card), with the **same title** after leaving out the video's own notes ("(Official Music
  Video)", "[4K]", "(Digital Remaster)", "(Lyric Video)", "(Official Audio)", feat., radio edit) and a leading "Artist - ";
  a note naming another recording stays in the title ("(Live From Mexico)", "(Official Live Video)", "(Acoustic)",
  "(Remix)", "(Taylor's Version)"), so live / acoustic / remixed versions, covers by other artists and lyric uploads by
  other channels are never taken; nor a video 3+ min longer than the song (a concert). Letters and digits of any script
  (Greek / Ukrainian titles work). "Official Audio" uploads (a still picture, OMV) count as the video, as YouTube Music
  pairs them too.
- **When**: once per song per run (`_found` cache, one request at a time per song), only for the song Now playing shows
  (`MusicVideoButton`); "YouTube Music didn't answer" isn't cached (asked again next time). Signed in it asks the song's
  radio (one `next`), signed out one search (+ the artist page when the search misses). The song menu never waits: it shows
  "Watch the video" only for a video already known. When a song starts alone (`playSong`), `MusicPlayer._addRadio` already
  gets its radio: its first song is the seed itself, so a signed-in pair lands on the seed for free.
- **Kept**: `MusicPlayer.noteMusicVideo(songId, videoId)` puts it on the queue's copies (and the unshuffled order), then
  the usual 2 s save; `MusicTrack.toJson` saves `'mv'` (= `watchVideoId`, so a music video in a restored queue stays
  watchable). Older saves read as before. Library entries (liked songs, playlists) carry it too when known at that time.

### How it plays (`screens/music/music_video_screen.dart`)

- `watchMusicVideo(context, song)`: pauses the music (`pauseForVideo`), opens `MusicVideoScreen` (fade route
  `music-video`), and on its result brings the music back (below).
- `MusicVideoScreen` = **the trailers' path**: `YouTubeStreams.resolve(videoId).large` (the Vision Pro client's HLS, up to
  1080p, picture + sound, as title pages' trailers and the What's New slideshow) played by **`TrailerVideo`** with
  `fit: BoxFit.contain`: Android = `VideoPlayerHdrController` (texture view, HLS hint, `mixWithOthers`), computers = mpv
  (`newDesktopPlayer` + `desktopVideoController`). No file, or it doesn't start (20 s): **YouTube's web player** once
  (TrailerVideo given the watch link -> `YouTubePlatformView`, YouTube's controls off), as title pages fall back; that
  failing too (embedding refused, Linux has no web view): closes with "Couldn't play the video." (YouTube's bot check: the
  existing V-Musik bot-check message).
- `TrailerVideo` gained `fit` (default cover: trailers unchanged) and controls on its state: `position`, `duration`,
  `playing` (null in the web player), `togglePlay`, `pause`, `seekBy` (web player: its own 10 s back / forward), `seekTo`.
- **Remote**: OK / Enter / Space / Play-Pause = pause / play (Play and Pause keys each do theirs), Left / Right and Rewind /
  Fast-forward = 10 s back / forward (repeats while held), Up / Down = show the bar, Stop = close, **Back = close through
  the page's PopScope** (system Back, a phone's back gesture, Esc / Backspace on a computer via DesktopBackKey). All keys
  are handled at the page's root Focus; the bar's buttons are ExcludeFocus (touch / mouse), like YouTubePlayerScreen.
- **Touch / mouse**: a tap shows / hides the bar, the mouse shows it; the bar = Close + title / artist on top, a seek bar
  (file only) and 10 s back / Play-Pause / 10 s forward at the bottom, on plain dark strips (no gradient over the video:
  CLAUDE.md §10 (19)). It hides after 3.5 s while playing, stays while paused; its clock ticks only while shown (§10 (12)).
- **Phones**: immersive + landscape while the page is open, released on close (the phone's rotation decides again, like
  the player's full screen). The screen stays on while it plays (wakelock_plus, released on close).
- It closes by itself at the end; it pops with `MusicVideoResult(position, duration, ended)`.

### The music around it

- Paused before the page opens; **played again on close only if it was playing** (paused music stays paused).
- **Where the song carries on** (`musicResumePoint`): the video's place when the two lengths are within 10 s (the same
  recording), kept a second before the song's end (a video watched to its end lets the song finish and the queue / Repeat
  go on); else where the song was (a video with an intro or a story). YouTube's web player doesn't say where it is: where
  the song was.
- Another song's video (the hold menu on an Up next row): the music isn't moved, it just carries on.
- Music started meanwhile from the notification or a headset: the video pauses (never both), and the music is left alone
  at close.
- Kids profiles: `MusicVideos.known` / `find` give nothing, so no button, no menu item, `watchMusicVideo` does nothing.
- Apple: `kAppStoreBinary` first in `watchMusicVideo`, `MusicVideos` and the screen's file lookup (V-Musik isn't in Apple
  builds anyway).

### Files

- New: `lib/services/music/music_video.dart`, `lib/screens/music/music_video_screen.dart`, `test/music_video_test.dart`,
  fixtures `test/fixtures/music/next_radio_paired.json` (real scrubbed rows of signed-out `next` answers for Blinding Lights
  J7p4bzqLvCw and its official video 4NRXx6U8ABQ, rows 1-2 put in the signed-in pair shape: says so in its
  `vespertvNote`), `videos_search.json` (three real Videos-chip searches), `artist_videos.json` (The Weeknd's artist page:
  Albums, Videos, Live performances).
- Changed: `music_models.dart` (`MusicTrack.musicVideoId`, `watchVideoId`, `withMusicVideo`, JSON `'mv'`;
  `MusicRadio.paired`), `ytm_parser.dart` (`parseQueue` pairs, `trackFromPanel(musicVideoId:)`, `parseRadio` `paired`),
  `music_player.dart` (`noteMusicVideo`; `_addRadio` stamps the seed), `music_now_playing.dart` (`MusicVideoButton` in the
  top bar + import), `music_menus.dart` ("Watch the video" + import), `widgets/detail_trailer.dart` (`TrailerVideo.fit` +
  controls).
- Strings (2 x 8): "Watch the video", "Couldn't play the video." (video_strings.json). Reused: "Video", "Close", "Play",
  "Pause", "Back 10 seconds", "Forward 10 seconds", the V-Musik bot-check message. **Existing gap:** "Close" and "Play"
  (already used by Now playing) have no fr / es / it / pt entry.

### Checked on the Android TV emulator (alpha 1.0.75-alpha.9103, 2026-12-05 22:40-22:53, signed out)

- Now playing showed the **Video** pill for "Forever After All" (a music-video queue entry, its `'mv'` read back from the
  saved queue) and, after a fresh song from Search ("Blinding Lights", the album track), the real lookup ran on the device:
  `Music: video 4NRXx6U8ABQ for J7p4bzqLvCw` (Videos search), then the pill appeared.
- The remote reached the pill (Play -> Up x3); OK opened the video full screen: `Trailer: YouTube stream hls in 497-690 ms`,
  picture shown (contain, the video's own letterbox), **sound**: the app's AudioTrack `CONTENT_TYPE_MOVIE` started while the
  music's `CONTENT_TYPE_MUSIC` track went `paused`.
- Right / Left skipped 10 s and showed the bar (title, seek bar 0:40 of 3:59, -10 / Pause / +10); OK paused (Play icon, bar
  stays, AudioTrack paused); Down showed the bar; the bar hid after 3.5 s while playing.
- **Back** closed it with one press (Now playing still there, focus back on the pill): log `closed at 54 of 239 s`.
  Music paused before -> stayed paused, moved 0:51 -> 0:54 (same recording: 240 vs 239 s). Music playing before -> paused
  during the video, then played on from the video's place (`closed at 32 of 239 s`, Now playing at 0:32-0:34, MUSIC track
  started). "Blinding Lights" (song 3:21, video 4:22): `closed at 8 of 262 s`, the song played on from where it was (~0:29),
  not from 0:08.
- The hold menu: "Watch the video" on a music-video row ("Shot in the Dark (Official Music Video)"), not on the album track
  before its lookup. Choosing it with another song playing: that song paused, then played on from where it paused (~1:52).
- **Not checked**: a phone (touch, the landscape / immersive switch, the wakelock), computers (mpv), the end of a video
  closing by itself (tests only), YouTube's web-player fallback and "Couldn't play the video." (tests only), a signed-in
  account (the pair shape in `next`), kids profiles (tests only), a Fire TV / real box, Linux.

### Tests

`test/music_video_test.dart` (23): the paired radio (each song once, the video on the song, a video's pair not listed,
`paired`), a signed-out radio has none, `'mv'` saved / old saves; the matcher on the real searches (Blinding Lights,
Bohemian Rhapsody "(Digital Remaster)", Levitating "(feat. DaBaby)") and on made-up rejects (live, cover, lyric upload,
remix, concert-long, a song), titles in Greek; `MusicVideos.find` signed in (pair; paired answer without one = no
search), signed out (search, then the artist page's Videos row, not its live performances), once per song, not cached
when YouTube Music doesn't answer, kids; `musicResumePoint`; `watchMusicVideo` with a fake engine and a fake video (pause ->
seek 120 -> play; a much longer video -> play from 50 s; paused stays paused; another song's video; kids); Now playing's
button (shown with a video, looked up once + kept on the queue + saved `'mv'`, hidden without, hidden for kids); the video
page with a fake player (OK / Play-Pause / Right / Left, Back pops with the position, the end pops `ended`, no file -> the
YouTube link -> "Couldn't play the video.").

## Android Auto (android session, 2026-12-06)

Owner: "Anyway to get the Vmusik to work with my android auto", then "The square app on GitHub I shared to you to base
vMusik off worked natively and isn't on play store do what must be done". Branch `claude/vmusik-auto` (worktree
`VesperTV-claude-vmusikauto`, from main 2185a3fa).

- **Manifest**: `res/xml/automotive_app_desc.xml` (`<uses name="media"/>`) + the `com.google.android.gms.car.application`
  meta-data; MusicService's intent filter adds `androidx.media3.session.MediaLibraryService` and
  `android.media.browse.MediaBrowserService`; `MusicArtProvider` (`${applicationId}.vmusikart`, exported, read only).
  A sideloaded app shows in Android Auto only with its Unknown sources setting on (Android Auto settings > tap Version
  ~10 times > ⋮ > Developer settings); Google's docs: it covers media apps. Never in Android Automotive (Play only).
- **MusicService** is a media3 `MediaLibraryService`, its session a `MediaLibrarySession` with `MusicCarLibrary`
  (MusicCar.kt):
  - root `root` (lists as a grid, songs as a list); an `isRecent` root (the system's resume card after a boot) is
    refused: no card, and no process start at every boot.
  - `onSubscribe` takes any id (media3's default asks `onGetItem` for a browsable item first).
  - `onGetChildren` and `onSearch` (then `notifySearchResultChanged` -> `onGetSearchResult`) ask Dart through
    `MusicLink.car` (`vespertv/music_car`); pages cut by `MusicCarIds.page` (media3 refuses a page longer than asked).
  - `onSetMediaItems` (a picked song = `playFromMediaId`; by voice = `playFromSearch`, a request item with only a search
    query) hands the id / words to Dart and returns a failed future. media3 1.9.2's legacy path ignores a failed
    request ("the session is free to ignore these requests", `MediaSessionLegacyStub.handleMediaRequest`), so Dart's
    MusicPlayer starts it and sends its queue down as for a tap in the app: no second copy of the queue.
  - `onPlaybackResumption(isForPlayback = true)` (Play with nothing loaded): Dart `resume` (the saved queue, else the
    first Quick pick and its radio), then a failed future: media3 then presses play on what Dart loaded.
- **Covers**: Android Auto loads a row's picture only from the phone (content:// / android.resource://); media3 passes
  `artworkUri` on as the row's icon URI and decodes only `artworkData`. `MusicArtProvider` serves
  `content://<package>.vmusikart/<32 hex of the URL's SHA-256>`: only https covers from googleusercontent / ggpht /
  ytimg listed this run (`MusicCarArt.remember`) or already in `cache/vmusik_car_art` (newest 400 kept, 3 MB at most
  each). Now playing's cover needs nothing: media3 loads `artworkUri` into the legacy metadata's bitmaps.
- **Dart** `lib/services/music/music_car.dart` (`MusicCar`): tabs Quick picks (MusicHome's; signed in, the account
  Home's first row of songs; nothing played yet, YouTube Music's start page), Liked songs, Playlists (V-Musik's, the
  saved albums / playlists, a signed-in account's through `YtmLibrary`), Recent (the plays, each song once). Song ids
  `s|<list>|<n>|<videoId>` (`MusicCarSongId`; lists `p|<id>`, `c|<browseId>`); each list kept as sent, 100 rows at
  most, kids profiles through `MusicKids.items`. Playing: a Quick pick or a search result = `playSong` (the song + its
  radio, as Home and search do); another list = `playList(start:, from: the list)`; a list another Dart listed =
  listed again; an id no list holds = the song if known, else its radio. Voice: `search`'s top result (a song with its
  radio, an album / playlist's songs, an artist's radio "{name} mix"), else its first song.
- **One Dart at a time** (`MusicBrain`, MusicCar.kt). The app closed and a car browsing (`onGetLibraryRoot`, any car
  call, a song lookup): V-Musik's own `FlutterEngine(app, null, false)` with SharedPreferences + the JNI plugins
  (path_provider goes through JNI) + SecretBox (the sign-in's sealed file), entry `musicCarMain` (music_car.dart, which
  main.dart imports so a release build keeps it): storage, language, MusicLibrary, the sign-in, the kids flag from the
  profile in use, MusicSound, then `MusicCar.attach()`.
  - `MusicCar.attach()`: listens, `MusicPlayer.adoptNative()` (MusicLink `queue` = `MusicService.queueState`, merged
    with the saved queue for lengths, radio and name; never sent again: a re-send restarted the song), then "ready".
    MusicLink keeps car calls and song lookups for "ready" and drops events before it (each is a full state).
  - The app opening (`MusicLink.connect` from MainActivity) drops V-Musik's own engine and the app's Dart adopts the
    queue (main.dart calls `MusicCar.attach()` on Android). The app's engine going while a car browses
    (`MusicLink.disconnect`) starts V-Musik's own, which adopts it; `onTaskRemoved` leaves the music on then.
  - "A car browsing" = MusicService bound with the browser action (`onBind` / `onRebind`; `onUnbind` returns true):
    media3 never reports a legacy browser leaving. The car gone a minute, or the music paused 10 min with no car: Dart
    `save`, the engine goes, then the music stops (stopping first ended the service, and the engine, before Dart
    answered).
  - main.dart `_musicPlaying()` (MusicLink `state`, playWhenReady) skips the launch's early channel and
    `_resumeLastChannel` (a warm return too): a channel pauses the music, and the app opened mid-drive paused the car's
    song on the first emulator try.
- **Checked on the phone emulator** (API 34, APK 1216) with a throwaway client on the platform `MediaBrowser` (Android
  Auto's protocol; built with aapt2 / d8, not in the repo): app closed -> own Dart up in 0.3 s, 4 tabs, Quick picks 20
  rows, a cover read through the provider (18.9 KB), a pick playing in 2.4 s with Now playing's cover, Next = the
  radio's next song, voice "bohemian rhapsody queen" -> Bohemian Rhapsody; the app opened mid-song -> taken over (50
  songs), no channel resumed, the song went on (13.7 s -> 38.1 s); the app's task removed -> own Dart took it over in
  0.1 s, the song went on, Next looked up through it; paused + disconnected -> saved and gone after a minute.
  **Owner-confirmed in his car** (2026-12-06, Xiaomi phone, APK 1216: "Work on my android auto"; his Android Auto
  already had Unknown sources on for Square).

Tests: test/music_car_test.dart (18), android MusicCarTest (5).
## V-Musik server: Apple plays V-Musik from a box (2026-12-06)
A box or computer shares its V-Musik as a small Jellyfin-style server; an iPhone / Apple TV adds it in Media Hub and
gets the V-Musik tab with these same screens, asking through `MusicCatalog` (`YtmClient` here, `ServerMusicCatalog`
there). Everything: dev-notes/vmusik-server.md.

## Music only (2026-12-09)
Owner, after asking whether V-Musik should ship as its own APK ("double the work") and "a toggle in vMusik to turn off
vesperTV and only use vMusik": "Build #1 as long as the Vmusik as a server keeps working". One APK, one repo, no second
updater; the APK stays the same size (the code is there), the gain is the work that never starts.

- **Switch:** V-Musik settings > App > Startup > **Music only** (Android + computers: `AppPreferences.musicSupported`;
  never Apple / App Store). Device-only key `vesper_music_only` (`_syncSkipExact`: never synced; Transfer / backups
  carry it like Open on). Turning it on / off asks, then `restartApp()` (what runs is decided at launch; a Mac just
  closes: `restartApp` relaunches only Android / Windows / Linux). While on, "Open VesperTV on V-Musik" is hidden and a
  **VesperTV settings** card opens Settings (PIN gate as usual).
- **This run:** `AppPreferences.musicOnly` (static, set once in `_bootstrap` right after the preferences load; never
  from the switch). `effectiveStartSection` = 'music'.
- **Root:** `_buildTvRoot` returns `MusicScreen(home: true)` (keyed by viewer + language like the TV root);
  `StartupRoutes.generate` treats it like Sports Mode (no start page pushed, crash-guard flag cleared). `home`: Back from
  the page = the tabs (TV), Back at the tabs (or any Back on a phone) = `ProfileGate.backToSelector` or `AppExit.back`
  (warm exit; a computer asks). The launch update popup is `LaunchUpdate` (services/launch_update.dart), shared with the
  TV home, shown once nothing is over V-Musik.
- **Skipped while on (main.dart):** EPG init + auto-refresh, catalog pre-load / category wait / splash floor, the
  "Update content now?" and welcome prompts, catalog size log + search indexes, Trakt / Simkl catalog sync, auto /
  series recordings, launcher rows (`LauncherChannels`) and search (`LauncherSearch` treats it as off: its index is
  deleted 20 s after launch), What's New TMDB, event-channel live refresh, the last-channel resume, in-app TV show
  checks (`EpisodeAlerts.start`) and Sports Trak phone alerts, the Guide key, the live / sports / programme / expiry
  overlays and channel-number overlay. `ContentUpdates.cancelForMusicOnly` cancels the closed-app update job (the next
  normal launch schedules it again). `PlaylistManager.init` still runs (small; sync and Settings need the profiles).
- **Kept:** `MusicServer` (V-Musik server) and its keep-awake service, `MusicCar` (Android Auto), YouTube Music
  sign-ins, profiles / Who's watching / profile lock, cloud sync, weekly backup, downloads' `RecordingService.init`,
  Vesper AI, Play on TV (a phone can still send music; a channel sent would still play), Notify me's closed-app worker.
- **VesperTV settings while on:** `SettingsCatalog.musicOnly` keeps `musicOnlyRows` (language, clock, V-Musik
  settings, profiles, profiles selector, relock, Open by itself, Ask before exiting, sync, transfer, backup, updates,
  release notes, Play on TV, Discord, Send log, support) + custom rows; Vesper stays whole.
- Send log: `MusicOnly: on: ...`, `MusicOnly: turned on|off, restarting`, `ContentUpdates: off while Music only is on`.
- Tests: test/music_only_test.dart (5). Not run on a device.

## Not done yet / ideas

- Equalizer (Android `audiofx.Equalizer` on the session's audio id; mpv `af`), crossfade, downloads for offline
  (YouTube's terms), cast, a TV home "now playing" cue
  when music plays behind other pages, a phone home-screen widget.
- Merging with `claude/live-tv-extras`: both add a sleep timer; V-Musik's strings were kept apart on purpose
  ("Stop the music", "{minutes} minutes" vs the live one's "Sleep timer", "{n} minutes").

## Phone Now playing: the controls over the cover (2026-12-11, `claude/vmusik-phone-overlay`)

Owner (an iPhone photo, the controls row boxed): "For V-Musik phone. That part should be an overlay similar to the stream playback. This way we can tuck the pill down and clean the screen". `_tall` (phones, portrait; TV keeps the row) no longer has `_controls()` in its Column: shuffle · previous · play / pause · next · repeat are over the cover (`_coverWithOverlay`: a 42 % black scrim rounded like the cover, 44 / 56 / 72 px `_RoundButton`s in a scale-down `FittedBox`). Shown 4 s when the page opens; a tap on the cover shows / hides it; hidden 4 s after the last touch while playing (a pointer-down re-arms), kept while paused (the timer starts again when playing resumes); 200 ms fade like the video player's bars; hidden = no taps, but the buttons stay in the screen reader's tree (`alwaysIncludeSemantics`) and `accessibleNavigation` keeps it up. The cover grows (up to half the screen's height, never more than the room under the top bar: `LayoutBuilder`). With a panel open (Lyrics / Up next / Sound / Info) a 44 px previous / play / next row (`_compactTransport`) sits under the seek bar; the panel pill is tucked down (4 px under it, inside the SafeArea). Labels, semantics, headphone / lock-screen keys and `_playNode` (TV) unchanged. Tests: test/music_now_playing_overlay_test.dart (15). Not run on a phone. Also fixed: the landscape page (`_wide`) overflowed by 12 px at 844 x 390 (a phone on its side, there since before): under 480 px high (`short`) its gaps are 8 / 6 / 8 (were 22 / 14 / 22) and its padding 4 / 6 (was 8 / 16); a TV (540 and up) keeps its own. Tested at 844 x 390 and 932 x 430, art view and all four panels.

## Personalize: Make V-Musik yours (2026-12-12, `claude/vmusik-personalize`)

Owner: "a *personalize* where a user chose the kind of music they want to be shown, by genre or artist or
countries even ... Gives new user without a YouTube music or Spotify a good start".

**What the service gives signed out** (WEB_REMIX, checked live 2026-12-12; trimmed saved answers in test/fixtures/music):
- `FEmusic_moods_and_genres`: 14 moods + 27 genres (Rock, Hip-hop, K-Pop, Francophone, Latin, Arabic...), each a
  `FEmusic_moods_and_genres_category` + params. The params are the same in every language (hl=fr checked).
- A genre page: shelves Songs (50, with artist ids), Featured playlists, Community playlists, Music videos, Albums.
  **No artists shelf**: suggestions come from the songs' artists (`genreArtists`, pictures = their song's cover).
- `FEmusic_charts` + `formData.selectedValues: ["FR"]`: that country's video charts (Trending 20, Daily Top, Top 100)
  and its Top artists (40). The page's country menu lists 70 countries (codes inside `formItemEntityKey`, base64
  `explore_charts_country_menu_<n><CC>`; `ZZ` = Global): `MusicTaste.chartCountries` (Global left out). No song chart
  signed out.
- Artist pages: top songs, the Mix (`RDEM...`), "Fans might also like" = related artists (`relatedArtists`).
- Search with the Artists chip: artists by name.
- `FEmusic_tastebuilder` (the service's own taste builder) answers only "Sign in": ours is client-side. No language
  filter exists; genres (K-Pop, Francophone, Latin...) and country charts cover it.

**Built:**
- `MusicTaste` (music_taste.dart): genres (mood collections with params), artists, countries, `dismissed`; saved in the
  music library JSON under `taste` (`MusicLibrary.taste`, `setTaste`, `resetTaste`, `dismissTastePrompt`): per profile
  (`_vk`) and synced with the library. An older build re-saving the library drops it (unknown field).
- `MusicTasteSuggest`: genres = `moods()`; artists = each picked genre's songs' artists + each picked country's top
  artists, in turns (`interleave`); nothing picked = the device country's top artists; picking an artist inserts its
  related artists right after its tile (never before: focus stays); search = `search().artists`.
- `MusicCatalog.charts({country})` everywhere: YtmClient sends the form data (two-letter codes only), the V-Musik
  server passes `c` through (an older server ignores it and answers its own), `ServerMusicCatalog` sends it.
- Page `MusicPersonalizeScreen` (V-Musik settings > Personalize, every platform; Home's offer; the walkthrough's V-Musik
  page): Genres -> Countries -> Artists (countries before artists: a country's top artists are its best suggestions).
  Own grid focus (`_GridFocus`: Left / Right in a row, Up / Down a column, Down past the last row = Next, Up from the
  top = the search field on Artists), `MusicHoldKeys` (hold Down = Next, hold Up = top), a scroll view keyed per step
  (one kept across steps stayed scrolled down). Saved when the page is left (Done, Back). Caps: 12 genres, 5 countries,
  40 artists.
- Home (`MusicHome.load`, `TasteHome`, `tasteHomeOf`): up to 8 artists' pages, 4 genres' pages, 3 countries' charts,
  kept 6 h or until the picks change. Thin history (`distinctRecent` < 15 songs in 60 days): Quick picks = history's
  picks then the picks' songs up to 20 ("Based on your picks" when history gave none), all rows (Your artists =
  stations, each genre's playlists, Top in {country}). Richer history: history's Quick picks alone; the picks keep
  stations + one row. Signed in (account or the box's): the account's Home, the picks (stations + one row) after its
  first two shelves. `tastePrompt` = no picks, not dismissed, nothing played, not signed in: "Make V-Musik yours" with
  Personalize / Not now. Home reloads when the picks change (MusicLibrary listener).
- Kids: every request already carries `enableSafetyMode` and MusicKids drops videos (genre songs filtered `isVideo` too).
- Apple: the page and Home's rows go through `MusicCatalog.current` = the V-Musik server; no text names the service
  (check_apple_path.sh: 0 words).

- **Home never waits for the picks** (Julius' review): `load()` answers with Home's own shelves; the picks' rows come
  through `MusicHomeData.morePicks` (the whole Home again, one rebuild in `_MusicHomeTabState.refresh`, dropped if a newer
  load came), unless kept from an earlier load (6 h, same picks). Their 15 pages are asked 4 at a time (`inTurns`,
  `MusicHome.maxAsked`); two loads share one fetch (`_tasteRunning`). `load(waitForPicks: true)`: the answer has them
  (Android Auto's Quick picks, tests). The pages are parsed on the UI isolate like every other V-Musik answer
  (`YtmClient._read`: there is no off-isolate parse pattern for InnerTube answers yet; a genre page is the biggest,
  ~2.5 MB of JSON before trimming).
- **An older build drops the picks**: the library JSON's `taste` is a field older builds don't know; when such a build
  (or a synced device on one) saves the library, `taste` is gone, like the watch list's done mark. Personalize again
  brings it back.

Tests: test/music_personalize_test.dart (25), music_server_test (+charts country), walkthrough_hub_music_steps_test
(+Personalize). Not on a device yet.

## Now playing: no cover over the art, TV's band (2026-12-12, `claude/vmusik-nowplaying-clean`)

Owner (an iPhone and a Homatics photo): "When art backdrop is selected the album / square thing should be gone just
like the TV. Also on TV we could tidy up the player options. Make it cleaner instead of a bulky thing taking half the
screen".
- **Album art backdrop, every device**: no `MusicArt` square. Phones in portrait (`_tall`): an empty square of the
  cover's size (`music-art-page`) keeps the phone's style (owner on APK 1279: "You fixed the backdrop but brought the old
  player style"): the controls overlay floats there over the art, same dim, same tap to show / hide, same 4 s; the bottom
  is main's (song pill, bar, panel pill; a panel open = the small previous / play / next row). A phone on its side / a
  computer (`_wide`): main's layout, the left side empty (was TV only). Other backdrops unchanged.
- **TV** (`_tvPage`, every backdrop): the art (or the cover on the left, or the open panel at most half the width / 640
  px) above, one band along the bottom (`music-band`, at most `MusicNowPlayingBand.maxShare` = a third of the height):
  the title 30 px + artist as plain text with Like / Add / Radio as plain 40 px icons beside it (`_songActions`), the
  thin bar with its times on one line (`_SeekBar(compact)`), the transport smaller (40 / 46 / 58) in the middle and the
  panels as plain 44 px icons at the right end (`_panelIcons`, `FittedBox` on narrow screens). Plain icons show focus as
  a soft pill (`_RoundButton.focusPill` -> `MusicTile.plainFocus`: no gold ring). The backdrop darkens from the bottom
  (`_Backdrop.band`), the panel side as before. Remote: the same order (song buttons, the bar, the transport, the panels;
  directional), Play focused at open.
- **Idle** (TV, no panel open): after `MusicNowPlayingBand.idleAfter` (8 s) with no key, the top bar, the song buttons,
  the bar, the transport and the panels fade (400 ms) to the title + artist and a thin progress line
  (`_ProgressLine`, `music-progress-line`). An early key handler (`FocusManager.addEarlyKeyEventHandler`) sees every key
  while the page is current: it restarts the 8 s, and a press that wakes the band is swallowed with the rest of it
  (`HeldKeySwallow.restOfPress`); media keys (play / pause, next, previous, FF / RW) still act. Opening a panel stops it.
- Not affected: the main V-Musik screen's TV mini pill / hold Up / Down (`MusicHoldKeys`), Back (the route).
  V-Musik doesn't follow Compact / Large interface sizes.
- Tests: test/music_now_playing_band_test.dart (13: band height at 960x540, 1280x720, 1920x1080 and Apple TV margins,
  every button inside it, panels, the cover above the band, idle fade + wake without acting, presses keep it, panels
  never fade, the remote's order, phones with album art: the overlay where the cover was); music_now_playing_overlay_test and music_art_backdrop_test
  updated (TV band, no cover on phones with album art). Not run on a box or a phone.
