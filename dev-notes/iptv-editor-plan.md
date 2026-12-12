# IPTV Editor (plan, 2026-11-02, not started)

An in-app playlist editor: clean up provider lineups (rename, logos, duplicates, dead
streams, countries) and the EPG, with the heavy editing done from the user's phone or PC.
Everything stays on the device: the app never hosts a rewritten playlist or a user's
provider login (that would make VesperTV a content relay).

## Prior art to reuse

**Already in the app** (the editor builds on these, it doesn't replace them):
- Hide channels / groups, hide a playlist's groups per tab (`keyHiddenPlaylistGroups`).
- Own groups across playlists (`services/user_groups.dart`), Move Up/Down (`nox_channel_order`),
  favourite order across playlists.
- EPG matching / channel linking, custom EPG URL, backup servers + failover.
- `channelCopyKey` (`utils/channel_name_matching.dart`): groups copies of one channel by
  dropping 4K/FHD/HD tags, keeps the region tag. `distinctCopiesFirst` in Sports.
- Real 4K tag (`services/real_4k_channels.dart`): resolution measured from real playback.
- From phone pairing (LAN + relay) for sending data from a phone browser to the TV.

**Reference only: the owner's private server-side cleanup test** (outside this repo,
built for his own proxy users; don't copy its server details here). Owner, 2026-11-02:
a suggestion, not a spec; do better where possible. Its identity edge cases are worth
keeping as test cases for our own matcher:
- Station identity = country prefix (`CA|`, `US|`…) + name folded (accents, case,
  spacing, `+` -> PLUS) with only the quality tags FHD/HD/SD removed.
- Region, language, East/West, +1, channel numbers, Extra/PPV/event names stay part of
  the identity: "TSN 1" and "TSN 2", "CTV East" and "CTV West" are never duplicates.
- A shared EPG id alone never proves two channels are the same (providers reuse ids).
  A name alias (ARTV = ICI ARTV) counts only when it's an explicit pair **and** both have
  the same non-empty EPG id.
- Rank FHD > HD > SD > unlabelled. UHD/4K/8K copies are kept, not ranked away, until
  policy says otherwise (labels lie; see probing below).
- A tie at the top rank (two "FHD" copies) = keep both and show it for review.
- Separator rows (`##### SPORTS #####`) are removed by a pattern.
- **Guide retention check:** if the copy being hidden has future guide data and the
  kept one has none, flag it (or move the guide link to the kept copy) before applying.
- Preview first (counts before/after per group, every hidden pair with its reason), then
  apply.
- Its known weakness: exclusions are static, so newly renamed provider channels need a new
  run. **In the app, rules are re-applied on every content update** instead.
- The tool covers a server the owner controls; most VesperTV users have no proxy, so the
  in-app editor is the client-side version of the same idea.

## Data model: an edit layer, never rewriting provider data

Per viewer (like own groups), carried by Backup & Transfer, keyed by composite `Channel.id`
(`playlistId::rawId`; ids are made unique by `Channel.withUniqueIds`):
- **Overrides:** display name, logo URL, group (own groups already), hidden, order.
- **Rules:** ordered list, re-run after each content update and on edit:
  rename (find/replace or regex, e.g. strip `US| `), hide by country/group/keyword,
  keep-best-copy, remove separators, hide dead streams.
- Manual override > rule > provider value.
- **Sports matching, EPG lookups and search keep using the provider name / `epgId`**;
  only the display uses the override. A user rename must never break game matching.
  Search matches both names.
- Rule results are computed at load time into a cache (one pass over the live list,
  like `withUniqueIds`); never per row per build.

## Phase 1: TV quick edits
- Hold OK on a channel > **Rename** / **Change logo** / **Reset**.
- Every display site reads the override: live list, Timeline guide, player bar/info card,
  side panel, search, Multiview picker, recordings, favourites.

## Phase 2: phone / PC editor
- Settings > Playlists > **Edit on phone or PC**: QR + code (same pairing as From phone).
  The TV serves the edit page over LAN (relay path later, encrypted like Transfer).
- Page: searchable table of channels per playlist/group, multi-select, bulk
  hide/move/rename/logo, rules editor with live preview ("142 channels match").
- Saves go to the TV as one edit-layer document; TV applies and confirms.
- Windows: the same page opened in the PC's browser, or directly in the app window.

## Phase 3: quality and duplicates

Better than hide-the-rest (what server-side cleanups do): **collapse copies into one
channel row** and let the app pick which copy plays.

- **One identity function** for the whole app: extend `channelCopyKey` (already used by
  Sports) with the edge cases above, and use it for the editor, Sports, Multiview and
  failover. Never a second, separate matcher.
- **Collapse copies** (switch, per playlist or across playlists): the live list and guide
  show "TSN 1" once; hold OK > Choose copy lists them (4K, FHD, HD, which playlist).
- **Best copy = quality and reliability**, not the label alone. The app learns from
  every real playback, with no probing: measured resolution/fps/HDR (the Real 4K tag,
  extended to all sizes), time to first frame, rebuffers, errors and restart loops per
  copy (rolling, local). A "4K" that buffers every minute loses to a solid FHD.
- Before any data exists, rank by label (user-ordered, default 4K > FHD > HD > SD >
  unlabelled); measured data replaces the guess as it comes in.
- **Automatic inline failover** (FHD fails -> HD plays, no error screen, no user action):
  a new step `_retryOnCopies` in `PlaybackService`, modelled on `_retryOnBackupServers`
  (same "is it still the current channel?" checks after every await, same 3 s spacing,
  `reconnectStatus` "Trying the HD copy (2/3)…", then a short "Playing the HD copy" note).
  - Order: backup servers for the same copy first (same stream, other host), then the
    next copy, then the next.
  - **Unlike backup servers, decoder errors DO move to the next copy:** a box that can't
    decode a 4K HDR HEVC copy can usually play the FHD one. That's the case where this
    helps most (Formuler/Fire Stick 4K failures).
  - Also mid-stream: when the restart-loop cap fires (`_watchRestartLoop`), or a dead
    link (404/410), go to the next copy instead of the error screen.
  - **Connection limit:** a copy on the same provider account must release the failed
    player **before** opening the next one (1-connection accounts would reject it).
    Only a copy on another playlist/account may be built before dropping the old one
    (the backup-server "build first" pattern).
  - The requested channel stays `currentChannel` (guide, zapping, history, favourites,
    EPG, Sports pick); the copy actually playing is separate, like catch-up's
    `liveChannel`. The badge/Data pool show which copy and quality is playing.
  - The failure counts against that copy's reliability, so next time the best working
    copy is tried first; a recovered copy earns its place back over time.
  - Stops after every copy has failed once (no loops), then the normal error screen.
  - Per-device switch in Settings > Playback ("Switch to another copy when a channel
    fails", on by default) and per-channel off in the editor.
  - Windows needs its own version in `DesktopPlayerScreen` (separate stack).
- A user's explicit copy choice is kept (like Sports saved picks).
- **Manual fallbacks for any live channel**, same pattern as Sports' Add sources
  (`_addSources` in `sports_screen.dart`: picker from All channels / My lists, user
  choices keep their own label): hold OK on a channel > **Fallback channels** > add any
  channel from any playlist, even a different name or feed (e.g. "TSN 1" from another
  provider, or "TSN 4" as a last resort), and order them.
  - Failover order: user's pick > manual fallbacks in their order > automatic copies
    (best first). The automatic copies still apply after the manual list, unless the
    user turns them off for that channel.
  - Also the manual swap: in the player, hold OK / the info card > "Switch to fallback",
    one press per step, like Sports' pick/swap.
  - Stored in the edit layer by composite `Channel.id`; a fallback whose channel is gone
    after an update is skipped (and shown as missing in the editor), never deleted.
  - Sports keeps its own scoped sources (game/team/league); when it plays a channel
    that has editor fallbacks, those apply too.
  - The phone/PC editor shows fallbacks per channel and lets the user drag them in order.
- **Duplicates view** in the phone/PC editor: each station with its copies, labels,
  measured quality, reliability, dead/working; merge or split a wrong grouping there
  (manual merges/splits override the identity function).
- Still possible: really hide a copy (the user's choice), or hide dead copies.

### Optional stream test (probing), opt-in with a warning
- Warning before starting: "Testing opens each stream one at a time. If your provider
  allows only 1 connection, or watches for unusual activity, your account could be
  suspended. Continue?"
- Xtream: read `user_info` `max_connections` / `active_cons` first and show them; refuse
  while a connection is in use (someone watching elsewhere).
- Never while this device is playing, recording or in Multiview.
- Strictly sequential, 2-3 s pause between streams, a few seconds per stream:
  HLS = master playlist `RESOLUTION`/`FRAME-RATE` (often no video bytes needed);
  TS = read ~1 s, parse the SPS/PMT for codec, size, fps, HDR without a decoder.
- Only duplicate groups or a user selection; show count + estimated time first.
- Auto-stop on HTTP 401/403/429, "max connections" replies, or several failures in a row.
- Stoppable, resumes where it stopped; the phone/PC page can start it and watch progress.
- Results per channel, dated (stale after ~30 days): "1080p 50fps", "4K HDR", "dead".
  They seed the same per-copy quality data as real playback (catches fake 4K early).
  Most users never need it: passive learning fills the data in as they watch.

## Phase 4: EPG filtering
- **Prune the guide to kept channels:** skip programmes of hidden/filtered channels when
  importing into `EpgDatabase` (big win on weak Fire Sticks: smaller DB, faster Update EPG).
  Re-showing a channel needs an EPG refresh (say so in the UI).
- **EPG source per channel / per group** when several guides cover it.
- **"No guide data" filter** with a jump to the existing EPG matching.
- Days to keep per playlist, never below what catch-up needs (7 days past for catch-up ids).

## Phase 5: merged lineup
- One curated "My lineup" across playlists: own groups + keep-best across providers,
  other providers' copies as failover.

## Optional: export
- Export the edited lineup as an M3U file to local storage (no hosting). Contains the
  provider's stream URLs with credentials: warn before saving, never upload it.

## Open questions for the owner
- Edit layer per viewer (like own groups) or per device?
- Probing on Windows too (media_kit path) or Android only first?
- Should Collapse copies be on by default for new playlists (preview shown once)?

## Group rename rules + merging into a hidden group's name (2026-12-03, `claude/editor-group-rules`)
Discord (Thefibertek, #testbuild-feedback, PC): merging DOCUMENTARY into ENTERTAINMENT made "the 40 channels in that
group" disappear; also "a way to get rid of USA prefix from my groups without me doing each one by one". Owner: "Do it".
- **Merge fix (editor page, `saveGroups`):** `hidden` was every hidden row's NEW title, so merging into a name a hidden
  group already had (a non-US "ENTERTAINMENT" hidden by Keep only these countries) hid the whole merged group: reproduced
  with the real editor server (all channels gone). Now a title is sent hidden only when every row that ends up under it
  is hidden (a shown group never vanishes into a hidden one); the TV's Rename… already worked that way
  (`carryLiveGroupState`). test/editor_group_merge.test.mjs (fails on the old page).
- **Rename rules on Live TV group names:** the Rules tab's In column = Name / Group for Rename rules too (was Name only).
  `PlaylistEdits.ruleGroupTitle` (enabled replace rules with field `group`, in order, spaces tidied, empty = keep;
  remembered per title) under `groupTitle` (= `groupNames[t] ?? ruleGroupTitle(t)`); `renamesGroups` replaces the
  `groupNames.isEmpty` fast paths (`_providerTvGroups`, `_m3uGroupEntries`, kid allowlist names). Hand renames win; a
  provider name kept despite a rule is stored as `groupNames[t] = t`. Live groups only (Movies / TV Shows categories
  unchanged); hide rules still match the provider's group title.
- **State follows the new titles:** `PlaylistSession.carryRuleRenames(before)` (via
  `PlaylistManager.carryRuleGroupRenames`, also my-groups refs) after the editor's Save (`POST /api/edits`) and every AI
  `_editorCommit` (add_rule / remove_rule / undo): order place (the first old title's), hidden only when all merged
  parts were, star, colour, channel order. Only titles whose `groupNames` entry did not change (renames carry
  themselves). Removing the rule moves them back.
- **Page:** `GET /api/groups` adds `r` (the title after the rules) and Save groups sends only names that differ from it
  (`POST /api/groups` compares with `ruleGroupTitle`), `GET /api/channels` / preview add `gt` (provider -> shown title)
  for the Channels tab, preview says how many groups a draft renames (`groupsRenamed`).
- Vesper / AI apps: `add_rule rule_type "replace" field "group"` (was refused), help example "Remove USA from my group
  names". test/editor_group_rules_test.dart (7). Not run on a TV / in a browser.
- **Owner, same day: "Give Mcp ai the tools to also do these and add a Undo to the group page".** (1) Groups tab **Undo**
  (`gUndo`): unsaved steps one at a time (`noteGroupStep` snapshots `groupState()` on each render / name box left, 100
  max), then `POST /api/groups/undo?pl=&kind=` = the state before the last Save groups (`_GroupsSnapshot`: Live TV
  names + order + hidden; Movies / TV Shows order + hidden), 10 saves per playlist and kind, static for the app's run;
  `GET /api/groups` says `undo` (count). (2) AI: `my_groups add from_group` (+ `from_playlist`) copies / moves a whole
  group's channels (`_channelsOfGroup`); `rename_group` merges keep the result shown when any part (or the group it
  joins) was (`carryLiveGroupRename(staysShown:)`), and so does the TV's Rename… (`carryLiveGroupState(staysShown:)`:
  a hidden group renamed into a shown one hid it); help examples Merge / Copy a group. Tests: editor_group_merge
  (+2 Undo), editor_group_rules_test (+1 Undo), group_rename_test (+5).

## Favourites tab (2026-12-05, `claude/editor-favourites`)
Discord suggestion "Favorite group channel editor" (Thefibertek): "I'd like to be able to edit my channels list and
order in the FAVORITE group". Owner: "Through the playlist editor."
- **A whole-viewer view**, not tied to the page's playlist picker: `orderedFavoriteLiveChannels(mixPlaylists:
  storage.getMixFavoritePlaylists())`, i.e. exactly the TV tab's Favourites list (starred channels + every channel
  of a starred group, hidden groups left out, Mix / Sort favourites / the saved manual order applied). The Mix
  setting is the TV's (device-wide) and never written from the page. Every route awaits
  `PlaylistManager.ensureLiveChannelsLoaded()` first (Xtream live lists load lazily). Per viewer like everything
  else: the `X-Editor-Viewer` check (409) keeps another profile's favourites safe.
- **Routes** (`playlist_editor_server.dart`): `GET /api/favorites` -> `{mix, sort, total, playlists (the viewer's
  shown ones), items: [{id, n, l, pl, pn, g, via: star|group, group}]}`, at most `maxFavoriteRows` (3000; the rest
  follow, like Channel order); `POST /api/favorites/order {ids}` -> `orderFavoriteLiveChannels` (all shown ids = the
  whole order; unavailable ids keep their saved slots; sort goes back to Original); `POST /api/favorites/remove {ids}`
  -> `setLiveFavorites(false)` for **starred** rows only (`skipped` = group-only rows, `stay` = unstarred rows still
  listed because their group is starred too); `POST /api/favorites/group {pl, group, star}` -> `setGroupFavorited`
  (star: true is the page's Undo, only for a group the playlist has); `POST /api/favorites/add {ids}` -> composite
  ids of visible live channels (`visibleChannels(category: 'tv')`, `isLive`; `unknown`, `notShown` = starred but its
  group is hidden); `GET /api/favorites/find?q=&pl=` -> up to 60 visible live channels ranked by `TitleSearch` (the
  TV's Search matching, provider name too), `f` = starred, `gf` = listed through its starred group. Each write sets
  `lastChange` = "Favourites" and notifies. Answers carry the new list.
- **Two kinds of favourite.** A row there only because its group is starred is not "removed" by a star toggle
  (`toggleFavorite` would ADD a star): the page's ✕ explains and offers to unstar the group (channels starred one by
  one stay); a starred row whose group is starred too says "group ★ too" (taking its star leaves it listed). Search
  offers **Star it too** for group-only rows, so a channel can stay when its group is unstarred.
- **Mix off is one list too:** the saved manual order applies across playlists in both modes (the TV's own Move Up /
  Down already crosses playlist runs; with Mix off it labels each run with its playlist name). So the page orders
  one list, shows a playlist tag per row when 2+ playlists, and a saved order is exactly what the TV lists. Notes say
  when the TV sorts A–Z / Z–A (saving switches it back to own order) and when Mix is off.
- **Page** (`editor.html`, tab `favs`, deep link `#code&tab=favorites` ready for a TV QR): the order is a draft
  (drag by the grip as in Channel order, ⤒ ▲ ▼, tap the number for a place, A–Z; **Save order**); ✕, unstar group
  and Add apply at once with an **Undo** for the last one, and keep an unsaved order (rows still there keep their
  place, new ones go last; an undone remove goes back to its place). A draft is dropped when the profile changed.
- **TV redraw fix:** `PlaylistManager.setGroupFavorited` bumps `favoritesVersion` before the session notifies, and
  `liveViewSignature` has a `favouriteGroups` part: a group starred / unstarred anywhere (phone, TV, a rename
  carrying the star) redraws the TV tab; before, the unstarred group's channels stayed until another change.
- Tests: test/playlist_editor_favorites_test.dart (9: list, order with Mix off / Mix + A–Z, remove vs group rows,
  unstar + TV redraw, the TV's own group star, add, find, viewer 409; the two redraw tests fail without the fix),
  test/editor_favorites.test.mjs (8). Not run in a browser or on a TV.

## Your own channel numbers (2026-12-12, `claude/editor-numbers`)

di5cord20 (Discord #suggestions, "Ability to update channel numbers (via Playlist editor)"): "In addition to inheriting
provider channels, provide the ability to override or create custom channel numbers ... a specific group that emulates my
cable provider ... I can code the channel numbers via Tuliprox and inherit. I'd like the ability to manage without
Tuliprox"; owner: "This one also".

- **Layer:** `PlaylistEdits.numbers` (rawId -> 1..999999, `maxNumber` = the remote's 6-digit box), JSON `numbers` (int or
  numeric text; anything else dropped by `numberOf`). `apply` stamps `Channel.numberOverride`; `Channel.number` = override,
  else `sourceNumber` (the provider's `num` / `tvg-chno`, the only one saved with the channel: toJson / copyWith).
  Line ids follow (`lineIdsInUse`, `followIds`, `_EditsIds.touched`). An older build that saves the layer drops them.
- **Where it shows:** everything that read `Channel.number` (guide numbers with Your provider's channel numbers on,
  `ChannelNumbers.find` for the number keys, `widestDigits`). `ChannelNumbers.forget()` runs on every `onEditsApplied`
  (numbers are stamped in place; its scans were cached by list identity). `refreshLiveNumbers` checks `sourceNumber`.
- **Page:** Channels: a No. column (placeholder = the provider's `no`, red when two channels of the playlist share a
  number), **Number…** on the ticked channels (list order), filter Your numbers; saved with Save to TV. Channel order:
  each row shows its number; **Number from…** = `POST /api/numbers` {`playlistId::rawId`: n | null} saved at once on each
  playlist it names (a custom group spans playlists), the page's own copy of this playlist updated so Save keeps them.
- **Known (The Spartan's review):** `ChannelNumbers.anyNumbered` is true once one channel of a list has a number, so a
  playlist without provider numbers stops counting its rows (the unnumbered channels show none and can't be typed) once the
  viewer numbers one channel; the page's how-to says so. The No. box only re-marks duplicates (re-drawing the rows dropped
  the cursor on Tab). Server errors on /api/numbers are English like the page (the page checks numbers first).
- **Not done:** Vesper / AI apps can't set numbers yet (`EditsDiff` has no numbers); the TV has no number editing of its
  own (the editor only).
- Tests: test/editor_channel_numbers_test.dart (8), test/editor_numbers.test.mjs (9), saved_live_lines_test (+1).
