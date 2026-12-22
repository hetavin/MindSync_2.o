import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/mindsync_theme.dart';

/// Opens a screen as a centered popup on every device.
///
/// The popup has its own nested [Navigator], so screens that push or replace
/// pages stay inside it. Use [closeFlow] to close it.
///
/// Pass [fullWindow] for a screen that is a whole page (the Google page). It opens as a full page
/// over the app instead of a popup. Other callers keep the popup.
Future<T?> openFlow<T>(BuildContext context, WidgetBuilder builder, {bool fullWindow = false}) {
  if (fullWindow) {
    return Navigator.of(context, rootNavigator: true).push<T>(
      MaterialPageRoute<T>(builder: builder),
    );
  }
  final size = MediaQuery.of(context).size;
  final width = math.min(520.0, size.width - 48);
  final height = math.min(720.0, size.height - 96);

  return showDialog<T>(
    context: context,
    builder: (dialogContext) {
      final c = dialogContext.msColors;
      return Dialog(
        backgroundColor: c.scaffoldBg,
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        child: SizedBox(
          width: width,
          height: height,
          child: MediaQuery(
            // Lay the screens out at popup size, not window size.
            data: MediaQuery.of(dialogContext)
                .copyWith(size: Size(width, height)),
            child: Navigator(
              onGenerateRoute: (settings) => MaterialPageRoute<T>(
                builder: builder,
                settings: settings,
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// Closes the current flow screen.
///
/// Inside a popup the first screen has no earlier page in its nested
/// navigator, so this closes the popup itself. Elsewhere it pops normally.
void closeFlow(BuildContext context) {
  final nav = Navigator.of(context);
  if (nav.canPop()) {
    nav.pop();
  } else {
    // maybePop: if nothing is open above this screen, do nothing rather than fail.
    Navigator.of(context, rootNavigator: true).maybePop();
  }
}
