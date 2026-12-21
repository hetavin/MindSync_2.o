import 'package:flutter/material.dart';

/// Exact color palette sampled from MindSync UI-design.pdf (Light and Dark).
@immutable
class MindSyncColors extends ThemeExtension<MindSyncColors> {
  const MindSyncColors({
    required this.brightness,
    required this.scaffoldBg,
    required this.surface,
    required this.sidebarBg,
    required this.surfaceSecondary,
    required this.fill,
    required this.blue,
    required this.blueSoft,
    required this.blueSelected,
    required this.green,
    required this.greenSoft,
    required this.orange,
    required this.orangeSoft,
    required this.orangeBanner,
    required this.orangeBannerBorder,
    required this.red,
    required this.redSoft,
    required this.redButtonBg,
    required this.label,
    required this.secondaryLabel,
    required this.tertiaryLabel,
    required this.divider,
    required this.border,
  });

  final Brightness brightness;
  final Color scaffoldBg;
  final Color surface;
  final Color sidebarBg;
  final Color surfaceSecondary;
  final Color fill;
  final Color blue;
  final Color blueSoft;
  final Color blueSelected;
  final Color green;
  final Color greenSoft;
  final Color orange;
  final Color orangeSoft;
  final Color orangeBanner;
  final Color orangeBannerBorder;
  final Color red;
  final Color redSoft;
  final Color redButtonBg;
  final Color label;
  final Color secondaryLabel;
  final Color tertiaryLabel;
  final Color divider;
  final Color border;

  bool get isDark => brightness == Brightness.dark;

  static const light = MindSyncColors(
    brightness: Brightness.light,
    scaffoldBg: Color(0xFFF3F2F7),
    surface: Color(0xFFFFFFFF),
    sidebarBg: Color(0xFFFFFFFF),
    surfaceSecondary: Color(0xFFF2F2F6),
    fill: Color(0xFFE6E5EA),
    blue: Color(0xFF007AFF),
    blueSoft: Color(0xFFE5EBF7),
    blueSelected: Color(0xFFDFEFFF),
    green: Color(0xFF34C759),
    greenSoft: Color(0xFFDEF7E4),
    orange: Color(0xFFFF9500),
    orangeSoft: Color(0xFFFEEED5),
    orangeBanner: Color(0xFFF4E3CF),
    orangeBannerBorder: Color(0xFFF3C374),
    red: Color(0xFFFF3B30),
    redSoft: Color(0xFFFFE7E5),
    redButtonBg: Color(0xFFF4DBDF),
    label: Color(0xFF000000),
    secondaryLabel: Color(0xFF6C6C70),
    tertiaryLabel: Color(0xFF8E8E93),
    divider: Color(0xFFE4E3E9),
    border: Color(0xFFC7C6CB),
  );

  static const dark = MindSyncColors(
    brightness: Brightness.dark,
    scaffoldBg: Color(0xFF000000),
    surface: Color(0xFF1C1C1E),
    sidebarBg: Color(0xFF161618),
    surfaceSecondary: Color(0xFF242426),
    fill: Color(0xFF323234),
    blue: Color(0xFF0A84FF),
    blueSoft: Color(0xFF18304C),
    blueSelected: Color(0xFF18304C),
    green: Color(0xFF30D158),
    greenSoft: Color(0xFF204029),
    orange: Color(0xFFFF9F0A),
    orangeSoft: Color(0xFF49351A),
    orangeBanner: Color(0xFF332002),
    orangeBannerBorder: Color(0xFF8B5A08),
    red: Color(0xFFFF453A),
    redSoft: Color(0xFF482424),
    redButtonBg: Color(0xFF340E0D),
    label: Color(0xFFFFFFFF),
    secondaryLabel: Color(0xFF98989D),
    tertiaryLabel: Color(0xFF636366),
    divider: Color(0xFF2C2C2E),
    border: Color(0xFF38383A),
  );

  @override
  MindSyncColors copyWith({
    Brightness? brightness,
    Color? scaffoldBg,
    Color? surface,
    Color? sidebarBg,
    Color? surfaceSecondary,
    Color? fill,
    Color? blue,
    Color? blueSoft,
    Color? blueSelected,
    Color? green,
    Color? greenSoft,
    Color? orange,
    Color? orangeSoft,
    Color? orangeBanner,
    Color? orangeBannerBorder,
    Color? red,
    Color? redSoft,
    Color? redButtonBg,
    Color? label,
    Color? secondaryLabel,
    Color? tertiaryLabel,
    Color? divider,
    Color? border,
  }) {
    return MindSyncColors(
      brightness: brightness ?? this.brightness,
      scaffoldBg: scaffoldBg ?? this.scaffoldBg,
      surface: surface ?? this.surface,
      sidebarBg: sidebarBg ?? this.sidebarBg,
      surfaceSecondary: surfaceSecondary ?? this.surfaceSecondary,
      fill: fill ?? this.fill,
      blue: blue ?? this.blue,
      blueSoft: blueSoft ?? this.blueSoft,
      blueSelected: blueSelected ?? this.blueSelected,
      green: green ?? this.green,
      greenSoft: greenSoft ?? this.greenSoft,
      orange: orange ?? this.orange,
      orangeSoft: orangeSoft ?? this.orangeSoft,
      orangeBanner: orangeBanner ?? this.orangeBanner,
      orangeBannerBorder: orangeBannerBorder ?? this.orangeBannerBorder,
      red: red ?? this.red,
      redSoft: redSoft ?? this.redSoft,
      redButtonBg: redButtonBg ?? this.redButtonBg,
      label: label ?? this.label,
      secondaryLabel: secondaryLabel ?? this.secondaryLabel,
      tertiaryLabel: tertiaryLabel ?? this.tertiaryLabel,
      divider: divider ?? this.divider,
      border: border ?? this.border,
    );
  }

  @override
  MindSyncColors lerp(ThemeExtension<MindSyncColors>? other, double t) {
    if (other is! MindSyncColors) return this;
    return MindSyncColors(
      brightness: t < 0.5 ? brightness : other.brightness,
      scaffoldBg: Color.lerp(scaffoldBg, other.scaffoldBg, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      sidebarBg: Color.lerp(sidebarBg, other.sidebarBg, t)!,
      surfaceSecondary: Color.lerp(surfaceSecondary, other.surfaceSecondary, t)!,
      fill: Color.lerp(fill, other.fill, t)!,
      blue: Color.lerp(blue, other.blue, t)!,
      blueSoft: Color.lerp(blueSoft, other.blueSoft, t)!,
      blueSelected: Color.lerp(blueSelected, other.blueSelected, t)!,
      green: Color.lerp(green, other.green, t)!,
      greenSoft: Color.lerp(greenSoft, other.greenSoft, t)!,
      orange: Color.lerp(orange, other.orange, t)!,
      orangeSoft: Color.lerp(orangeSoft, other.orangeSoft, t)!,
      orangeBanner: Color.lerp(orangeBanner, other.orangeBanner, t)!,
      orangeBannerBorder: Color.lerp(orangeBannerBorder, other.orangeBannerBorder, t)!,
      red: Color.lerp(red, other.red, t)!,
      redSoft: Color.lerp(redSoft, other.redSoft, t)!,
      redButtonBg: Color.lerp(redButtonBg, other.redButtonBg, t)!,
      label: Color.lerp(label, other.label, t)!,
      secondaryLabel: Color.lerp(secondaryLabel, other.secondaryLabel, t)!,
      tertiaryLabel: Color.lerp(tertiaryLabel, other.tertiaryLabel, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      border: Color.lerp(border, other.border, t)!,
    );
  }
}

extension MindSyncThemeContext on BuildContext {
  MindSyncColors get msColors =>
      Theme.of(this).extension<MindSyncColors>() ?? MindSyncColors.light;
}

class MindSyncTheme {
  static ThemeData build(MindSyncColors c) {
    final base = c.isDark ? ThemeData.dark() : ThemeData.light();
    return base.copyWith(
      brightness: c.brightness,
      scaffoldBackgroundColor: c.scaffoldBg,
      primaryColor: c.blue,
      colorScheme: (c.isDark ? const ColorScheme.dark() : const ColorScheme.light()).copyWith(
        primary: c.blue,
        secondary: c.green,
        error: c.red,
        surface: c.surface,
        onPrimary: Colors.white,
        onSurface: c.label,
      ),
      dividerColor: c.divider,
      cardColor: c.surface,
      textTheme: base.textTheme.apply(
        bodyColor: c.label,
        displayColor: c.label,
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.surface,
        hintStyle: TextStyle(color: c.tertiaryLabel, fontSize: 15),
        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.divider, width: 0.8),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.divider, width: 0.8),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: c.blue, width: 1.5),
        ),
      ),
      extensions: [c],
    );
  }
}
