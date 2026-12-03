import 'package:flutter/material.dart';

/// Vydra design tokens — Stage 5 design system (locked 2026-12-03).
///
/// Apple-clean, dark-first and dark-only for v1: a dark charcoal stage so
/// the video is always the brightest element, frosted-glass panels over the
/// preview, large radii, Inter type, springy micro-animations, and ONE
/// accent color (electric violet) reserved for the active tool and premium
/// (Vydra Pass) moments.
class VydraColors {
  VydraColors._();

  /// App/stage background — dark charcoal.
  static const Color background = Color(0xFF0E0E12);

  /// Standard card/panel surface.
  static const Color surface = Color(0xFF17171F);

  /// Frosted panel surface (translucent, sits over the preview).
  static const Color surfaceFrosted = Color(0xCC1C1C26);

  /// Raised surface (sheets, snackbars, menus).
  static const Color surfaceRaised = Color(0xFF23232F);

  /// Hairline borders/dividers.
  static const Color border = Color(0x1FFFFFFF);

  /// The one accent — active tool + premium only.
  static const Color accent = Color(0xFF8B7CFF);

  /// Accent at low alpha (selection indicators, chips).
  static const Color accentSoft = Color(0x338B7CFF);

  static const Color onAccent = Color(0xFFFFFFFF);
  static const Color textPrimary = Color(0xFFF5F5F7);
  static const Color textSecondary = Color(0xFF9B9BA6);
  static const Color textTertiary = Color(0xFF62626D);
  static const Color error = Color(0xFFFF6B6B);
}

/// Corner radii — large and friendly, per the design system.
class VydraRadii {
  VydraRadii._();

  static const double chip = 12;
  static const double card = 16;
  static const double sheet = 20;

  static const BorderRadius cardRadius =
      BorderRadius.all(Radius.circular(card));
  static const BorderRadius sheetRadius =
      BorderRadius.all(Radius.circular(sheet));
}

/// Motion — short, springy-feeling curves for panel/tab changes.
class VydraMotion {
  VydraMotion._();

  static const Duration fast = Duration(milliseconds: 200);
  static const Duration panel = Duration(milliseconds: 300);
  static const Curve spring = Curves.easeOutCubic;
}

/// Builds the single (dark-only) Vydra theme.
ThemeData buildVydraTheme() {
  const ColorScheme colorScheme = ColorScheme.dark(
    primary: VydraColors.accent,
    onPrimary: VydraColors.onAccent,
    secondary: VydraColors.accent,
    onSecondary: VydraColors.onAccent,
    surface: VydraColors.surface,
    onSurface: VydraColors.textPrimary,
    onSurfaceVariant: VydraColors.textSecondary,
    outline: VydraColors.border,
    error: VydraColors.error,
    onError: VydraColors.onAccent,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: Brightness.dark,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: VydraColors.background,
    // Inter is the design typeface; until the font files are bundled as
    // assets (polish step), the platform fallback chain applies.
    fontFamily: 'Inter',
    fontFamilyFallback: const <String>['Roboto', 'sans-serif'],
    appBarTheme: const AppBarTheme(
      backgroundColor: VydraColors.background,
      foregroundColor: VydraColors.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: VydraColors.surface,
      indicatorColor: VydraColors.accentSoft,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
        (Set<WidgetState> states) {
          final bool selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color:
                selected ? VydraColors.accent : VydraColors.textSecondary,
          );
        },
      ),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>(
        (Set<WidgetState> states) {
          final bool selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 24,
            color:
                selected ? VydraColors.accent : VydraColors.textSecondary,
          );
        },
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: VydraColors.accent,
        foregroundColor: VydraColors.onAccent,
        shape: const RoundedRectangleBorder(
          borderRadius: VydraRadii.cardRadius,
        ),
        textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: VydraColors.surfaceRaised,
      contentTextStyle: TextStyle(color: VydraColors.textPrimary),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(VydraRadii.chip)),
      ),
    ),
    dividerColor: VydraColors.border,
  );
}
