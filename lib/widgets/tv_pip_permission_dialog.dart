// Copyright (C) 2026 VesperTV contributors
// SPDX-License-Identifier: GPL-3.0-only

import 'package:flutter/material.dart';

import '../l10n/l10n.dart';
import '../services/goal_overlay_probe.dart';
import 'mode_button.dart';
import 'top_notice_overlay.dart';

/// The PiP tile before Display over other apps is allowed: why in one
/// sentence, then Android's page for it. A box without that page (some Fire
/// TVs) is told so plainly.
Future<void> askTvPipPermission(BuildContext context) async {
  final open = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: const Color(0xFF15151A),
      title: Text(tr('Allow Display over other apps')),
      content: SizedBox(
        width: 480,
        child: Text(tr(
            'PiP keeps the picture in a corner over your other apps, which Android only allows once VesperTV has "Display over other apps": turn it on for VesperTV on the next page, then press PiP again.')),
      ),
      // ModeButton: clear D-pad focus (see CheckUpdatesScreen).
      actions: [
        ModeButton(
          label: tr('Cancel'),
          selected: false,
          onTap: () => Navigator.of(context).pop(false),
        ),
        ModeButton(
          icon: Icons.open_in_new,
          label: tr('Open the page'),
          selected: false,
          autofocus: true,
          onTap: () => Navigator.of(context).pop(true),
        ),
      ],
    ),
  );
  if (open != true) return;
  if (!await GoalOverlayProbe.openSettings()) {
    TopNotice.show(
        tr("This box has no page to allow Display over other apps, so PiP can't work on it."),
        duration: const Duration(seconds: 8));
  }
}
