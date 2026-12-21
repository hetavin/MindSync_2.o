import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../theme/mindsync_theme.dart';
import 'flow_popup.dart';

class MindSyncLogoBadge extends StatelessWidget {
  const MindSyncLogoBadge({
    super.key,
    this.size = 28,
    this.showText = true,
    this.fontSize = 17,
  });

  final double size;
  final bool showText;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: c.blue,
            borderRadius: BorderRadius.circular(size * 0.28),
          ),
          child: Icon(
            Icons.arrow_upward_rounded,
            color: Colors.white,
            size: size * 0.62,
          ),
        ),
        if (showText) ...[
          const SizedBox(width: 9),
          Text(
            'MindSync',
            style: TextStyle(
              fontSize: fontSize,
              fontWeight: FontWeight.w700,
              color: c.label,
              letterSpacing: -0.3,
            ),
          ),
        ],
      ],
    );
  }
}

class MindSyncCard extends StatelessWidget {
  const MindSyncCard({
    super.key,
    required this.child,
    this.padding,
    this.margin,
    this.borderRadius = 14,
    this.color,
    this.borderColor,
    this.borderWidth = 0.8,
    this.onTap,
  });

  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;
  final double borderRadius;
  final Color? color;
  final Color? borderColor;
  final double borderWidth;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final cardColor = color ?? c.surface;
    final effectiveBorder = borderColor ??
        (c.isDark ? c.border.withOpacity(0.55) : c.divider.withOpacity(0.7));

    Widget content = Container(
      margin: margin,
      decoration: BoxDecoration(
        color: cardColor,
        borderRadius: BorderRadius.circular(borderRadius),
        border: Border.all(color: effectiveBorder, width: borderWidth),
      ),
      // Material sits between the painted background and the child so that
      // ListTile / InkWell inside a card have a Material ancestor to paint on.
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(borderRadius),
        child: padding != null ? Padding(padding: padding!, child: child) : child,
      ),
    );

    if (onTap != null) {
      return Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(borderRadius),
        child: InkWell(
          borderRadius: BorderRadius.circular(borderRadius),
          onTap: onTap,
          child: content,
        ),
      );
    }
    return content;
  }
}

enum StatusTone { green, orange, red, blue, neutral }

class StatusPill extends StatelessWidget {
  const StatusPill({
    super.key,
    required this.text,
    this.tone = StatusTone.neutral,
    this.icon,
    this.compact = false,
  });

  final String text;
  final StatusTone tone;
  final IconData? icon;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    Color bg;
    Color fg;
    switch (tone) {
      case StatusTone.green:
        bg = c.greenSoft;
        fg = c.isDark ? c.green : const Color(0xFF1A8F3C);
        break;
      case StatusTone.orange:
        bg = c.orangeSoft;
        fg = c.isDark ? c.orange : const Color(0xFFB25E00);
        break;
      case StatusTone.red:
        bg = c.redSoft;
        fg = c.red;
        break;
      case StatusTone.blue:
        bg = c.blueSoft;
        fg = c.blue;
        break;
      case StatusTone.neutral:
        bg = c.fill;
        fg = c.secondaryLabel;
        break;
    }

    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 8 : 10,
        vertical: compact ? 3 : 4,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: compact ? 11 : 13, color: fg),
            const SizedBox(width: 4),
          ],
          Text(
            text,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              fontWeight: FontWeight.w600,
              color: fg,
              height: 1.15,
            ),
          ),
        ],
      ),
    );
  }
}

class PrimaryButton extends StatelessWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expanded = true,
    this.height = 48,
    this.color,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool expanded;
  final double height;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final btn = SizedBox(
      height: height,
      width: expanded ? double.infinity : null,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: color ?? c.blue,
          foregroundColor: Colors.white,
          disabledBackgroundColor: (color ?? c.blue).withOpacity(0.45),
          disabledForegroundColor: Colors.white70,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 20),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(
                label,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
      ),
    );
    return btn;
  }
}

class SecondaryButton extends StatelessWidget {
  const SecondaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expanded = true,
    this.height = 46,
    this.textColor,
    this.backgroundColor,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool expanded;
  final double height;
  final Color? textColor;
  final Color? backgroundColor;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return SizedBox(
      height: height,
      width: expanded ? double.infinity : null,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: backgroundColor ?? c.fill,
          foregroundColor: textColor ?? c.blue,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 18),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(label, overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
      ),
    );
  }
}

class DestructiveSoftButton extends StatelessWidget {
  const DestructiveSoftButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.expanded = true,
    this.height = 46,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final bool expanded;
  final double height;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return SizedBox(
      height: height,
      width: expanded ? double.infinity : null,
      child: ElevatedButton(
        onPressed: onPressed,
        style: ElevatedButton.styleFrom(
          backgroundColor: c.redButtonBg,
          foregroundColor: c.red,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 18),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(999),
          ),
          textStyle: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 17, color: c.red),
              const SizedBox(width: 7),
            ],
            Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
          ],
        ),
      ),
    );
  }
}

class MindSyncSwitch extends StatelessWidget {
  const MindSyncSwitch({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return CupertinoSwitch(
      value: value,
      onChanged: onChanged,
      activeColor: c.green,
      trackColor: c.isDark ? c.fill : const Color(0xFFDCDCE0),
    );
  }
}

class SegmentedPillBar extends StatelessWidget {
  const SegmentedPillBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onChanged,
    this.expanded = true,
  });

  final List<String> items;
  final int selectedIndex;
  final ValueChanged<int> onChanged;
  final bool expanded;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: expanded ? MainAxisSize.max : MainAxisSize.min,
        children: List.generate(items.length, (i) {
          final active = i == selectedIndex;
          final pill = GestureDetector(
            onTap: () => onChanged(i),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(
                color: active ? (c.isDark ? c.surfaceSecondary : c.surface) : Colors.transparent,
                borderRadius: BorderRadius.circular(999),
                boxShadow: active && !c.isDark
                    ? [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.06),
                          blurRadius: 4,
                          offset: const Offset(0, 1),
                        ),
                      ]
                    : null,
              ),
              child: Center(
                child: Text(
                  items[i],
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    color: active ? c.label : c.secondaryLabel,
                  ),
                ),
              ),
            ),
          );
          return expanded ? Expanded(child: pill) : pill;
        }),
      ),
    );
  }
}

class BackHeader extends StatelessWidget {
  const BackHeader({
    super.key,
    required this.backLabel,
    this.title,
    this.subtitle,
    this.onBack,
    this.trailing,
    this.topBadge,
  });

  final String backLabel;
  final String? title;
  final String? subtitle;
  final VoidCallback? onBack;
  final Widget? trailing;
  final Widget? topBadge;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            GestureDetector(
              onTap: onBack ?? () => closeFlow(context),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (backLabel != 'Close' || !backLabel.startsWith('×'))
                      Icon(Icons.chevron_left_rounded, color: c.blue, size: 22),
                    Text(
                      backLabel,
                      style: TextStyle(
                        color: c.blue,
                        fontSize: 16,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (trailing != null) trailing!,
          ],
        ),
        if (topBadge != null) ...[
          const SizedBox(height: 8),
          topBadge!,
        ],
        if (title != null) ...[
          const SizedBox(height: 6),
          Text(
            title!,
            style: TextStyle(
              fontSize: 28,
              fontWeight: FontWeight.w700,
              color: c.label,
              letterSpacing: -0.6,
              height: 1.15,
            ),
          ),
        ],
        if (subtitle != null) ...[
          const SizedBox(height: 4),
          Text(
            subtitle!,
            style: TextStyle(
              fontSize: 14,
              color: c.secondaryLabel,
              height: 1.35,
            ),
          ),
        ],
      ],
    );
  }
}

class SectionLabel extends StatelessWidget {
  const SectionLabel(this.text, {super.key, this.uppercase = false});

  final String text;
  final bool uppercase;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, left: 2),
      child: Text(
        uppercase ? text.toUpperCase() : text,
        style: TextStyle(
          fontSize: uppercase ? 11.5 : 13,
          fontWeight: FontWeight.w600,
          letterSpacing: uppercase ? 0.5 : 0,
          color: c.secondaryLabel,
        ),
      ),
    );
  }
}

class DeviceGlyph extends StatelessWidget {
  const DeviceGlyph({
    super.key,
    required this.isPhone,
    this.online = true,
    this.size = 38,
    this.highlighted = false,
  });

  final bool isPhone;
  final bool online;
  final double size;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    final bg = highlighted || online ? c.blueSoft : c.fill;
    final fg = highlighted || online ? c.blue : c.secondaryLabel;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(size * 0.28),
      ),
      child: Icon(
        isPhone ? Icons.smartphone_rounded : Icons.computer_rounded,
        color: fg,
        size: size * 0.52,
      ),
    );
  }
}

class PrivacyNoteRow extends StatelessWidget {
  const PrivacyNoteRow({
    super.key,
    required this.text,
    this.icon = Icons.lock_outline_rounded,
  });

  final String text;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 15, color: c.blue),
        ),
        const SizedBox(width: 7),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 12.5,
              color: c.secondaryLabel,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }
}

class KeyValueRow extends StatelessWidget {
  const KeyValueRow({
    super.key,
    required this.label,
    required this.value,
    this.valueColor,
  });

  final String label;
  final String value;
  final Color? valueColor;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(fontSize: 14, color: c.secondaryLabel),
          ),
          const SizedBox(width: 12),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.right,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: valueColor ?? c.label,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Short grey text shown when a list has no items yet.
class EmptyStateText extends StatelessWidget {
  const EmptyStateText(
    this.text, {
    super.key,
    this.padding = const EdgeInsets.symmetric(vertical: 12, horizontal: 14),
  });

  final String text;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final c = context.msColors;
    return Padding(
      padding: padding,
      child: Text(
        text,
        style: TextStyle(fontSize: 13, color: c.secondaryLabel),
      ),
    );
  }
}
