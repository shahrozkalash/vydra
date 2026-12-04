import 'package:flutter/material.dart';

/// Vydra design tokens — Stage 5 design system (locked 2026-12-03;
/// palette revised 2026-12-04 to the user's monochrome reference).
///
/// Apple-clean, dark-first and dark-only for v1: a near-true-black stage
/// so the video is always the brightest element, frosted-glass panels
/// over the preview, large radii, Inter type, springy micro-animations,
/// and a MONOCHROME scheme — neutral gray surfaces, white text, and a
/// white accent reserved for the active tool and premium (Vydra Pass)
/// moments. No color tint anywhere; primary actions are white on black.
/// Chrome-silver polish (2026-12-04, from the user's install-screen
/// reference): the brand wordmark and filled primary buttons wear a
/// polished-metal silver gradient, and frosted surfaces carry a subtle
/// top-down sheen — glossy black + chrome silver, no layout change.
class VydraColors {
  VydraColors._();

  /// App/stage background — near-true black.
  static const Color background = Color(0xFF050505);

  /// Standard card/panel surface — neutral dark gray.
  static const Color surface = Color(0xFF161616);

  /// Frosted panel surface (translucent neutral gray, sits over the
  /// preview; the glass blur does the rest).
  static const Color surfaceFrosted = Color(0xCC1C1C1E);

  /// Raised surface (sheets, snackbars, menus).
  static const Color surfaceRaised = Color(0xFF1C1C1E);

  /// Hairline borders/dividers.
  static const Color border = Color(0x1FFFFFFF);

  /// The one accent — white: active tool + premium only. On dark
  /// surfaces it reads as a white icon/label; as a fill (primary
  /// buttons, selection pill) it pairs with [onAccent] black text.
  static const Color accent = Color(0xFFFFFFFF);

  /// Accent at low alpha (selection indicators, chips) — a subtle
  /// light-gray wash.
  static const Color accentSoft = Color(0x33FFFFFF);

  /// Foreground on an accent fill — black (white button, black text).
  static const Color onAccent = Color(0xFF000000);

  /// Flat chrome-silver — the metallic companion to [accent]: chip
  /// text/icons, the Pass chip border, anywhere a full gradient would
  /// be too much.
  static const Color silver = Color(0xFFD9D9DE);

  /// Polished-chrome gradient: bright at the top, a hard bright band
  /// through the middle, darker toward the bottom — like the metal
  /// wordmark on the install screen. Used for the brand wordmark
  /// (via ShaderMask) and for filled primary buttons.
  static const LinearGradient silverGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      Color(0xFFF5F5F7),
      Color(0xFFEDEDF0),
      Color(0xFFC7C7CC),
      Color(0xFFAEAEB5),
      Color(0xFF8E8E93),
    ],
    stops: <double>[0.0, 0.38, 0.55, 0.78, 1.0],
  );

  /// A raised surface lit from above: [surface] with a soft white
  /// sheen at the top edge settling into [surfaceRaised] — the
  /// glossy-black half of the chrome look, for cards and the
  /// preview frame.
  static const LinearGradient surfaceSheen = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      Color(0xFF26262B),
      surface,
      surfaceRaised,
    ],
    stops: <double>[0.0, 0.4, 1.0],
  );

  /// Translucent dark fill for the floating-glass elements (the
  /// editor's tab bar and tools strip, the stage's import pills):
  /// dark enough to read as a surface, light enough that the
  /// frosted blur behind it shows through.
  static const Color glassSurface = Color(0xB81C1C1E);

  /// The glass tint as a top-lit gradient: a subtle sheen pooled at
  /// the top edge settling into [glassSurface] — for the blurred
  /// floating bars (tab bar, tools strip).
  static const LinearGradient glassSheen = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      Color(0xD12E2E34),
      glassSurface,
    ],
    stops: <double>[0.0, 1.0],
  );

  /// Hairline divider inside the glass tab bar, between tabs —
  /// white at ~8%.
  static const Color glassDivider = Color(0x14FFFFFF);

  /// Fill of the selected tab's pill inside the glass tab bar —
  /// white at ~12%.
  static const Color glassSelected = Color(0x1FFFFFFF);

  /// The preview stage's gloss: a gentle diagonal light sweep,
  /// strongest at the top-left and fading down across a near-black
  /// base — the soft glass reflection of the reference look.
  static const LinearGradient stageGloss = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Color(0xFF34343B),
      Color(0xFF1D1D21),
      surface,
      Color(0xFF101013),
    ],
    stops: <double>[0.0, 0.35, 0.7, 1.0],
  );
  static const Color textPrimary = Color(0xFFFFFFFF);
  static const Color textSecondary = Color(0xFF9A9AA0);
  static const Color textTertiary = Color(0xFF636366);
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
