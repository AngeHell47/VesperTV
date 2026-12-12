// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import '../../utils/app_store.dart';
import 'steps/devices_steps.dart';
import 'steps/finish_steps.dart';
import 'steps/groups_steps.dart';
import 'steps/guide_steps.dart';
import 'steps/hub_steps.dart';
import 'steps/look_steps.dart';
import 'steps/mode_steps.dart';
import 'steps/music_steps.dart';
import 'steps/playlist_steps.dart';
import 'steps/profile_steps.dart';
import 'steps/sports_steps.dart';
import 'steps/start_steps.dart';
import 'walkthrough_step.dart';

/// The first-setup walkthrough's pages in order (dev-notes/walkthrough.md).
/// Each one decides with [WalkthroughStep.available] whether it shows on
/// this device; ids are saved, never rename them.
List<WalkthroughStep> walkthroughSteps() => [
      // start (The Spartan)
      const WelcomeStep(),
      // Basic (Minimalist) or Advanced: later pages follow the choice.
      const ModeStep(),
      // playlist (The Spartan)
      const PlaylistStep(),
      // groups (The Spartan)
      const GroupsWhyStep(),
      const GroupsStep(),
      // guide (The Senate)
      const GuideIntroStep(),
      const GuideFreeStep(),
      const GuideUpdatesStep(),
      // look (The Spartan)
      const LookTabsStep(),
      const LookSizeStep(),
      const LookColourStep(),
      // profile + home (SONNET): profile_ask, profile, profile_kids,
      // startup, home_rows, home_wallpaper
      ...profileWalkthroughSteps(),
      // sports (SONNET): sports_leagues, sports_open, sports_teams
      ...sportsWalkthroughSteps(),
      // hub (The Senate)
      const HubIntroStep(),
      const HubSourcesStep(),
      // music (The Senate): never compiled into App Store builds.
      if (!kAppStoreBinary) const MusicStep(),
      // devices (The Senate): the Apple TV remote page and the Android TV
      // one never show on the same device.
      const DevicesSyncStep(),
      const DevicesRemoteStep(),
      const DevicesAppleRemoteStep(),
      // finish (The Spartan)
      const FinishStep(),
    ];
