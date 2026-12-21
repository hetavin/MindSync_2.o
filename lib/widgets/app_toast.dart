import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../theme/mindsync_theme.dart';

/// Windows at or above this width show toasts at the top-right corner.
const double _desktopBreakpoint = 760;

const Duration _visibleFor = Duration(milliseconds: 2800);

/// Dismisses the toast that is currently on screen, if any.
void Function()? _activeDismiss;

/// Shows a short notification on top of the app.
///
/// Desktop: top-right corner. Phone: bottom-center, rounded corners.
/// A new toast replaces the one already showing.
void showAppToast(BuildContext context, String message, {IconData? icon}) {
  final overlay = Overlay.maybeOf(context, rootOverlay: true);
  if (overlay == null) return;

  _activeDismiss?.call();

  OverlayEntry? entry;
  var gone = false;
  void dismiss() {
    if (gone) return;
    gone = true;
    entry?.remove();
  }

  _activeDismiss = dismiss;

  entry = OverlayEntry(
    builder: (overlayContext) {
      final size = MediaQuery.of(overlayContext).size;
      final padding = MediaQuery.of(overlayContext).padding;
      final isDesktop = size.width >= _desktopBreakpoint;
      final width = math.min(isDesktop ? 360.0 : 420.0, size.width - 32);

      final card = _ToastCard(
        message: message,
        icon: icon,
        slideFromRight: isDesktop,
        onFinished: dismiss,
        onTap: dismiss,
      );

      if (isDesktop) {
        return Positioned(
          top: padding.top + 16,
          right: 16,
          width: width,
          child: card,
        );
      }
      return Positioned(
        left: 0,
        right: 0,
        bottom: padding.bottom + 24,
        child: Center(
          child: SizedBox(width: width, child: card),
        ),
      );
    },
  );

  overlay.insert(entry);
}

class _ToastCard extends StatefulWidget {
  const _ToastCard({
    required this.message,
    required this.icon,
    required this.slideFromRight,
    required this.onFinished,
    required this.onTap,
  });

  final String message;
  final IconData? icon;
  final bool slideFromRight;
  final VoidCallback onFinished;
  final VoidCallback onTap;

  @override
  State<_ToastCard> createState() => _ToastCardState();
}

class _ToastCardState extends State<_ToastCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _controller.forward();
    _timer = Timer(_visibleFor, _hide);
  }

  Future<void> _hide() async {
    if (!mounted) return;
    await _controller.reverse().catchError((_) {});
    if (mounted) widget.onFinished();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final curved = CurvedAnimation(parent: _controller, curve: Curves.easeOut);
    final slide = Tween<Offset>(
      begin: widget.slideFromRight ? const Offset(0.25, 0) : const Offset(0, 0.4),
      end: Offset.zero,
    ).animate(curved);

    final radius = BorderRadius.circular(14);
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: slide,
        child: Material(
          color: c.surface,
          elevation: 6,
          shadowColor: Colors.black38,
          shape: RoundedRectangleBorder(
            borderRadius: radius,
            side: BorderSide(color: c.divider, width: 0.8),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (widget.icon != null) ...[
                    Icon(widget.icon, size: 18, color: c.blue),
                    const SizedBox(width: 10),
                  ],
                  Flexible(
                    child: Text(
                      widget.message,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w500,
                        color: c.label,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
