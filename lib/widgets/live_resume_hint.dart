import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../models/channel.dart';
import '../screens/player_screen.dart';
import '../services/playback_service.dart';
import '../services/external_player.dart';
import '../l10n/l10n.dart';

/// Replaces the earlier "Live Island" floating pill (see git history on
/// the `backup/live-island-attempt` branch for that whole attempt) —
/// scrapped after it kept surfacing real, hard-to-fix native rendering
/// bugs (a platform-view teardown/recreate race that made the pill vanish
/// on a second minimize; two simultaneous consumers of the same HDR
/// decode session corrupting each other's picture) all rooted in the same
/// place: rendering a *second* live video surface for the same channel
/// anywhere outside the one already showing it. This widget renders no
/// video at all, so none of that can happen.
///
/// The idea it replaces the pill with: leaving a live channel's fullscreen
/// view doesn't stop it — [PlaybackService]'s controller keeps playing in
/// the background exactly like a movie/episode already did. Instead of a
/// floating video pill representing that, **holding Right on the D-pad
/// from anywhere in the app** jumps straight back to fullscreen (see
/// [_handleGlobalKey]), and a small text reminder at the bottom of the
/// screen (also plain-tappable, for touch/mouse) names what's playing and
/// the gesture that resumes it (see [build]) for as long as it's playing
/// somewhere other than its own fullscreen view.
///
/// Also doubles as the cold-launch "resume last channel" entry point (see
/// [PlaybackService.pendingResumeChannel]'s doc comment) — nothing is
/// actually playing yet in that case, but the same gesture and the same
/// pill UI both still apply, so [_resumableChannel] just picks whichever
/// of the two applies and [_resume] pushes [PlayerScreen] either way
/// (that screen's own `initState` always calls `play()`, a no-op if this
/// is already the current channel, a real start if it isn't).
///
/// Lives directly above [MaterialApp]'s `Navigator` (see main.dart's
/// `builder`), as a sibling of it rather than a descendant, so the hold
/// gesture and the reminder both work from any screen — same reason the
/// pill needed that position. Being a sibling means `Navigator.of
/// (context)` from in here finds nothing; [navigatorKey] is how
/// [_resume] reaches the real Navigator instead.
class LiveResumeHint extends StatefulWidget {
  const LiveResumeHint({super.key, required this.navigatorKey});

  final GlobalKey<NavigatorState> navigatorKey;

  /// Screens that hide the reminder pill while they're open (Sports and
  /// Standings — it covered their tables). A count, not a bool, so stacked
  /// screens don't un-hide each other; use [hideWhileMounted]. Only the
  /// pill goes away; hold-Right still resumes. Shared with
  /// `DesktopLiveResumeHint`.
  static final ValueNotifier<int> hiddenBy = ValueNotifier(0);

  /// Settings > General > "Show the resume reminder" (set from storage at
  /// startup and by that switch). Off hides the pill everywhere; the
  /// hold-Right gesture keeps working.
  static final ValueNotifier<bool> pillEnabled = ValueNotifier(true);

  /// Settings > Playback > "Reminder position": 'middle' (bottom middle,
  /// the default), 'right' or 'left' (24 px from that edge). Device-only,
  /// like the switch; the pill moves at once.
  static final ValueNotifier<String> pillPlace = ValueNotifier('middle');

  /// Whether a pill may be drawn right now (setting on, no screen hiding it).
  static bool get pillAllowed => pillEnabled.value && hiddenBy.value == 0;

  /// Call from a screen's initState; call the returned function from its
  /// dispose.
  static VoidCallback hideWhileMounted() {
    hiddenBy.value++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      hiddenBy.value--;
    };
  }

  @override
  State<LiveResumeHint> createState() => _LiveResumeHintState();
}

/// Right let go, or another key pressed: the hold is over, wherever the
/// focus is by then. Right on Add Playlist's File row goes into the Name
/// field; its release was left alone there like every key while typing, the
/// hold ran on, and Down to the button under it opened live TV over
/// Settings (box 1293, 2026-12-13).
bool endsResumeHold(KeyEvent event) => event is KeyUpEvent
    ? event.logicalKey == LogicalKeyboardKey.arrowRight
    : event is KeyDownEvent;

/// setState for a pill listening to [LiveResumeHint.hiddenBy]: screens bump
/// it from initState/dispose, i.e. mid-frame, where a direct setState on
/// another widget asserts — defer to after the frame then.
void rebuildResumeHintSafely(State state, VoidCallback rebuild) {
  final phase = SchedulerBinding.instance.schedulerPhase;
  if (phase == SchedulerPhase.idle ||
      phase == SchedulerPhase.postFrameCallbacks) {
    rebuild();
  } else {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (state.mounted) rebuild();
    });
  }
}

class _LiveResumeHintState extends State<LiveResumeHint> {
  // Same duration the pill's own hold-Down/hold-Up gestures settled on —
  // confirmed comfortable on real hardware for a deliberate hold.
  static const _holdDuration = Duration(milliseconds: 1200);

  Timer? _holdTimer;

  late final PlaybackService _playback;

  @override
  void initState() {
    super.initState();
    _playback = context.read<PlaybackService>();
    _playback.addListener(_onPlaybackChanged);
    LiveResumeHint.hiddenBy.addListener(_onHiddenChanged);
    LiveResumeHint.pillEnabled.addListener(_onHiddenChanged);
    LiveResumeHint.pillPlace.addListener(_onHiddenChanged);
    // Two earlier versions of this each got half of it right and not the
    // other — see [_handleGlobalKey] for why neither the pill's own
    // "consume everything, synthesize a substitute on release" pattern
    // nor a fully non-blocking observer actually work for Right
    // specifically, and what this does instead.
    FocusManager.instance.addEarlyKeyEventHandler(_handleGlobalKey);
  }

  void _onPlaybackChanged() {
    if (mounted) setState(() {});
  }

  void _onHiddenChanged() =>
      rebuildResumeHintSafely(this, () => setState(() {}));

  @override
  void dispose() {
    _playback.removeListener(_onPlaybackChanged);
    LiveResumeHint.hiddenBy.removeListener(_onHiddenChanged);
    LiveResumeHint.pillEnabled.removeListener(_onHiddenChanged);
    LiveResumeHint.pillPlace.removeListener(_onHiddenChanged);
    FocusManager.instance.removeEarlyKeyEventHandler(_handleGlobalKey);
    _holdTimer?.cancel();
    super.dispose();
  }

  /// Whichever channel the pill would act on — a real already-playing
  /// background channel if there is one, otherwise the cold-launch
  /// [PlaybackService.pendingResumeChannel] nothing has actually opened
  /// yet. [PlayerScreen.initState] calling `play()` unconditionally is
  /// what makes a single code path in [_resume] correct for both: a
  /// no-op for the already-playing case (same channel, controller already
  /// exists), a real start for the pending one.
  Channel? get _resumableChannel =>
      _playback.currentChannel ?? _playback.pendingResumeChannel;

  bool get _canResume {
    final channel = _resumableChannel;
    if (channel == null ||
        // rawId, not the composite `id` — Channel.isLiveId expects the
        // raw, unprefixed id. With `id` here this always read false,
        // silently disabling this whole bubble for every live channel.
        (!channel.isLive && _playback.catchup == null)) {
      return false;
    }
    if (_playback.currentChannel == null) {
      // Cold-launch pending case — nothing is open yet at all, so there's
      // no controller/fullscreen state to check.
      return true;
    }
    return _playback.controller != null && !_playback.isFullscreenActive;
  }

  /// True whenever D-pad focus is currently inside a text-editing widget
  /// (a `TextField`'s own `EditableText`) — checked generically off the
  /// currently focused node's own `BuildContext`, not per-screen, so no
  /// screen with a text field needs to register anything for this.
  ///
  /// Added after this exact gesture was confirmed firing from an
  /// unintended source: the known Fire OS/remote quirk where the
  /// on-screen keyboard intercepts a real Back press and resynthesizes it
  /// as internal keyboard-navigation key events (arrowRight among them —
  /// indistinguishable from a real hold once Flutter sees them, same
  /// "no way to tell this apart from the user genuinely pressing it"
  /// problem documented for the Back-becomes-Enter case) pushed a real
  /// [PlayerScreen] on top of a Settings screen the user was actually
  /// typing a playlist name into. A held Right while a text field has
  /// focus is never a deliberate "resume live TV" gesture, so this widget
  /// now stays out of it entirely in that case — real presses, repeats,
  /// and releases for that key all just fall through normally instead.
  bool get _textFieldFocused =>
      FocusManager.instance.primaryFocus?.context
          ?.findAncestorWidgetOfExactType<EditableText>() !=
      null;

  /// Neither of the two things already tried for a hold gesture in this
  /// app actually fits Right:
  ///
  /// - The pill's own hold-Down/hold-Up "consume everything, then
  ///   synthesize `focusInDirection` on release if the hold didn't
  ///   complete" pattern relied on that synthesized call being a faithful
  ///   substitute for whatever a normal press would have done. For
  ///   Down/Up that happened to hold. For Right it doesn't: this app's
  ///   own screens bind Right to *custom* `CallbackShortcuts` actions —
  ///   `TvHomeScreen`'s column navigation (`_moveColumnFocus`,
  ///   `_enterBrowseColumn`, its own "Right in the last column" shortcut)
  ///   and `PlayerScreen`'s deliberate no-op — none of which
  ///   `focusInDirection` (Flutter's generic geometric focus search) has
  ///   any way to know about or replicate. Confirmed on real hardware:
  ///   consuming a real press and replacing it with that generic
  ///   fallback made Right stop doing its actual job, not just look
  ///   different — every press after a hold attempt kept landing on the
  ///   same inaccurate substitute instead of the screen's real handler.
  /// - A fully non-blocking observer (tried right before this) avoids
  ///   that by never touching the real event at all — but then nothing
  ///   stops Android's own repeated `KeyRepeatEvent`s (what actually
  ///   drives smooth scrolling anywhere else in the app while a
  ///   directional key is held) from rapid-firing the underlying screen
  ///   for the entire hold, which read as broken even with no functional
  ///   conflict.
  ///
  /// The actual fix needs no synthesis at all: let the *real* first
  /// `KeyDownEvent` through untouched (`ignored`), so whatever the
  /// focused screen actually does on a real Right press happens exactly
  /// as it always would. Only the *repeats* that would otherwise rapid-
  /// fire for the rest of a sustained hold get swallowed. `KeyUpEvent`
  /// has nothing left to do beyond stopping the timer — the real action
  /// already ran the moment the key went down, so there's never a
  /// substitute to get wrong. Accepted trade-off: a sustained hold no
  /// longer smoothly fast-scrolls a long grid past its first step while
  /// something's playing in the background, same as holding Down never
  /// scrolled a list while the pill existed — but every ordinary press,
  /// including the very next one right after a hold, is the real thing,
  /// never a guess. Gated on [_canResume] first, so every other screen's
  /// own use of Right is completely unaffected whenever there's nothing
  /// to resume.
  KeyEventResult _handleGlobalKey(KeyEvent event) {
    if (_holdTimer != null && endsResumeHold(event)) {
      _holdTimer?.cancel();
      _holdTimer = null;
    }
    if (!_canResume || _textFieldFocused) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.arrowRight)
      return KeyEventResult.ignored;

    if (event is KeyDownEvent) {
      _holdTimer?.cancel();
      _holdTimer = Timer(_holdDuration, _resume);
      return KeyEventResult.ignored;
    }
    if (event is KeyRepeatEvent) return KeyEventResult.handled;
    return KeyEventResult.ignored;
  }

  void _resume() {
    _holdTimer = null;
    // Re-checks [_textFieldFocused] here too, not just in
    // [_handleGlobalKey]'s own gate — confirmed directly as the real gap
    // in that first fix: the timer can be armed by a real arrowRight
    // press *before* focus ever lands in a text field at all (e.g.
    // navigating `AddPlaylistScreen`'s own Left/Right pane-switching on
    // the way to the Name field), then fire 1.2s later while the user is
    // now actively typing, with nothing about *that* moment ever
    // re-checked. Confirmed isolated to exactly this: reported as not
    // reproducing at all with a movie playing in the background (where
    // [_canResume] is false, so this whole widget never arms anything),
    // only with a live channel.
    if (!mounted || !_canResume || _textFieldFocused) return;
    final channel = _resumableChannel;
    if (channel == null) return;
    unawaited(_open(channel));
  }

  /// Full screen, or the viewer's other player app (Settings > Playback >
  /// external player).
  Future<void> _open(Channel channel) async {
    if (await ExternalPlayer.instance.handOff(channel)) return;
    widget.navigatorKey.currentState?.push(
      PlayerPageRoute(builder: (_) => PlayerScreen(channel: channel)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final channel = _resumableChannel;
    final show = _canResume && channel != null && LiveResumeHint.pillAllowed;

    // Always Positioned, shown or not — a bare non-Positioned child here
    // would collapse this whole Stack (and the Navigator painted
    // alongside it) to 0x0. See player_screen.dart's `UpNextBubble` for
    // the full story on why.
    if (!show) {
      return const Positioned(
          bottom: 24, left: 0, right: 0, child: SizedBox.shrink());
    }

    return resumePillPositioned(
        context,
        GestureDetector(
          onTap: _resume,
          child: ResumePill(name: channel.name, hint: ResumePill.holdRight()),
        ));
  }
}

/// The reminder itself: a small dark pill with a red dot, the channel's name
/// and, under it, how to resume. About 70 % of its first size (owner,
/// 2026-12-11: "can we make it smaller"); still readable on a TV's 960 x 540
/// canvas. [LiveResumeHint] (Android) and `DesktopLiveResumeHint` (computers,
/// Apple) draw it the same.
class ResumePill extends StatelessWidget {
  const ResumePill(
      {super.key, required this.name, required this.hint, this.trailing});

  final String name;

  /// The line under the name ([holdRight], [click]).
  final Widget hint;

  /// After the text (a computer's full-screen icon).
  final Widget? trailing;

  static const _hintStyle = TextStyle(color: Colors.white70, fontSize: 9.5);

  /// "Hold > to resume": the D-pad's Right.
  static Widget holdRight() => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(tr('Hold '), style: _hintStyle),
          const Icon(Icons.keyboard_arrow_right,
              color: Colors.white70, size: 11),
          Text(tr(' to resume'), style: _hintStyle),
        ],
      );

  /// A mouse's "Click to resume".
  static Widget click() => Text(tr('Click to resume'), style: _hintStyle);

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: Colors.black87,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color: Theme.of(context).colorScheme.primary, width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.circle, color: Colors.redAccent, size: 7),
            const SizedBox(width: 6),
            // Flexible inside the cap: a long name shortens, the line under
            // it stays whole.
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 240),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.w600),
                    ),
                    hint,
                  ],
                ),
              ),
            ),
            if (trailing case final trailing?) ...[
              const SizedBox(width: 8),
              trailing,
            ],
          ],
        ),
      );
}

/// Where [pill] sits: [LiveResumeHint.pillPlace] (bottom middle, or 24 px
/// from the right / left edge), inside the safe area; [clearTabBar] lifts it
/// above a portrait phone's tab bar. Always a Positioned (see the comment in
/// [_LiveResumeHintState.build]).
Widget resumePillPositioned(BuildContext context, Widget pill,
    {bool clearTabBar = true}) {
  final size = MediaQuery.sizeOf(context);
  final phonePortrait =
      clearTabBar && size.width < 600 && size.height > size.width;
  final bottom = phonePortrait ? 104.0 : 24.0;
  // A sibling of the Navigator has no Material ancestor, so plain Text here
  // fell back to Flutter's debug style (yellow double underline, monospace).
  // The transparent Material supplies the app's normal text style.
  final body = SafeArea(
    top: false,
    child: Material(type: MaterialType.transparency, child: pill),
  );
  return switch (LiveResumeHint.pillPlace.value) {
    'right' => Positioned(bottom: bottom, right: 24, child: body),
    'left' => Positioned(bottom: bottom, left: 24, child: body),
    _ => Positioned(
        bottom: bottom, left: 0, right: 0, child: Center(child: body)),
  };
}
