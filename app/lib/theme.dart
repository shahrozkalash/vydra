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

  /// App/stage background — near-true black (the Aura
  /// reference's #09090B, adopted 2026-12-05).
  static const Color background = Color(0xFF09090B);

  /// Standard card/panel surface (reference #131317).
  static const Color surface = Color(0xFF131317);

  /// Frosted panel surface (translucent neutral gray, sits over the
  /// preview; the glass blur does the rest).
  static const Color surfaceFrosted = Color(0xCC1C1C1E);

  /// Raised surface (sheets, snackbars, menus; reference
  /// #27272F — a lighter lift than the old neutral gray).
  static const Color surfaceRaised = Color(0xFF27272F);

  /// Hairline borders/dividers.
  static const Color border = Color(0x1FFFFFFF);

  /// The one accent — champagne gold (METAL DECISION, Sheroz,
  /// 2026-12-05: "Gold like the picture" — the accent metal is
  /// gold on black, replacing chrome silver; these tokens are
  /// the single source, so the metal is a token swap): active
  /// tool + premium + selected states. On dark surfaces it
  /// reads as a gold icon/label; as a fill (primary buttons,
  /// selection pill) it pairs with [onAccent] black text.
  static const Color accent = Color(0xFFD9BB8E);

  /// Accent at low alpha (selection indicators, chips) — a
  /// subtle gold wash.
  static const Color accentSoft = Color(0x33D9BB8E);

  /// Foreground on an accent fill — black (gold button, black text).
  static const Color onAccent = Color(0xFF000000);

  /// Flat champagne gold — the metal token (historically named
  /// silver from the chrome era; the VALUE is the metal, swapped
  /// 2026-12-05): chip text/icons, the Pass chip border,
  /// anywhere a full gradient would be too much.
  static const Color silver = Color(0xFFD9BB8E);

  /// Polished champagne-gold gradient — SAMPLED FROM THE
  /// IMAGE Sheroz chose (2026-12-05, 1000264523_10_qrmy.jpg;
  /// the image is the colour authority, not the HTML mockup's
  /// hex ramp): percentiles of the Export pill's gold pixels —
  /// highlight #EACC9C (p90), bright #D9BB8E (p70), primary
  /// #C8AA7F (p50), mid #A68B63 (p25), deep bronze #8E7553
  /// (p8). Warm, brushed, pale-luxury. Used for the brand
  /// wordmark (via ShaderMask) and for filled primary buttons
  /// (Export / Create).
  static const LinearGradient silverGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Color(0xFFEACC9C),
      Color(0xFFD9BB8E),
      Color(0xFFC8AA7F),
      Color(0xFFA68B63),
      Color(0xFF8E7553),
    ],
    stops: <double>[0.0, 0.3, 0.52, 0.78, 1.0],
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

  /// The audio family's mint (layout-rescue rack decision,
  /// 2026-12-05): live audio waveforms and audio accents
  /// across the editors — A1/A-track peaks in the video
  /// editor, the Audio Editor's waveforms and track sliders.
  /// Gold stays the chrome; mint is the SOUND colour and is
  /// never repainted gold.
  static const Color audioMint = Color(0xFF7FE7B2);

  /// The mint at rest: muted tracks and quiet waveform
  /// states.
  static const Color audioMintMuted = Color(0xFF46685A);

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

/// Meaningful colour for tool tiles (glow-up addition,
/// 2026-12-05, Sheroz: "instead of black and white, the
/// color will represent their buttons"). Every strip tile
/// gets a signature hue — one family per tab, distinct per
/// tool, tasteful saturation: colour carries MEANING, it is
/// not decoration confetti. The tile's icon glyph takes the
/// hue and its icon box a soft tint of it (stronger when
/// selected); labels stay white/neutral for readability.
/// Tiles whose label is absent here keep the chrome look.
const Map<String, Color> kToolAccentColors = <String, Color>{
  // Edit family — steel blues.
  'Trim': Color(0xFF4FC3F7),
  'Split': Color(0xFF29B6F6),
  'Import': Color(0xFF90A4AE),
  'Speed': Color(0xFF64B5F6),
  'Speed & Reverse': Color(0xFF64B5F6),
  'Text': Color(0xFF90CAF9),
  'Text Editor': Color(0xFF90CAF9),
  // Color & Image family — the Lightroom-warm set.
  'Adjust': Color(0xFFFFB300),
  'Color Studio': Color(0xFFFFB300),
  'Auto Grade': Color(0xFF7E57C2),
  'Reset': Color(0xFFB0BEC5),
  'Clarity & Sharpen': Color(0xFF4DD0E1),
  'Perspective': Color(0xFF00897B),
  'Color Tools': Color(0xFFEF5350),
  'Mask Blur': Color(0xFF9575CD),
  'Color Scopes': Color(0xFF4CE0B3),
  'Motion Blur': Color(0xFF29B6F6),
  'LockSteady': Color(0xFF9CCC65),
  'Smart Continuity': Color(0xFF26C6DA),
  // Effects & Tracking family — violets (Chroma Key is the
  // honourable exception: its colour is its meaning, the
  // green screen).
  'Auto Follow': Color(0xFFB39DDB),
  '3D Track': Color(0xFF7E57C2),
  'Overlays': Color(0xFFBA68C8),
  'Animation': Color(0xFFAB47BC),
  'Cutout': Color(0xFFCE93D8),
  'Nulls': Color(0xFF9575CD),
  'Camera': Color(0xFF5E35B1),
  'Shapes': Color(0xFF7C4DFF),
  'Particles': Color(0xFFF06292),
  'Chroma Key': Color(0xFF43A047),
  'Split Screen': Color(0xFF5C6BC0),
  // Audio family — warm + teal.
  'Audio Tools': Color(0xFF26A69A),
  'Volume Envelope': Color(0xFFFFA726),
  'Beat Grid': Color(0xFFFFCA28),
  'Beat Pump': Color(0xFFFF7043),
  'DJ Blend': Color(0xFFEC407A),
  'Audio Split': Color(0xFF4DB6AC),
  'Voice Enhance': Color(0xFF26C6DA),
  'Noise Reduce': Color(0xFF80CBC4),
  // AI Studio family — purple sparkle.
  'Connect AI': Color(0xFFCE93D8),
  'Match This Edit': Color(0xFFBA68C8),
  'AI Edit Session': Color(0xFFB388FF),
  'Brush Tracker': Color(0xFF9575CD),
  'Object Remover': Color(0xFF7E57C2),
  'Best Thumbnail': Color(0xFFF48FB1),
  'Thumbnail': Color(0xFFF48FB1),
  'Background Jobs': Color(0xFF7986CB),
  // Export family.
  'Vydra Pass': Color(0xFFD9BB8E),
  'Quality Inspector': Color(0xFFAED581),
  'GIF Export': Color(0xFF4DD0E1),
  'Platform Presets': Color(0xFF90CAF9),
  // Photo workspace tiles.
  'Layers': Color(0xFF90CAF9),
  'Add Photo': Color(0xFF81C784),
  'Add Text': Color(0xFFB39DDB),
  'Edit Text': Color(0xFFB39DDB),
  'Add Shape': Color(0xFFFFB74D),
  'Add Solid': Color(0xFFF48FB1),
  'Double Exposure': Color(0xFFBA68C8),
  'Add Adjustment': Color(0xFFFFB300),
  'Layer Blend': Color(0xFF4DD0E1),
  'Mask Brush': Color(0xFF9575CD),
  'Canvas': Color(0xFF26A69A),
};

/// The family hue each main tab's icon takes when selected
/// (a subtle version of its tools' family; unselected tabs
/// stay neutral chrome).
const Map<String, Color> kTabAccentColors = <String, Color>{
  'Edit': Color(0xFF64B5F6),
  'Color & Image': Color(0xFFFFB300),
  'Effects & Tracking': Color(0xFF9575CD),
  'Audio': Color(0xFF26A69A),
  'AI Studio': Color(0xFFB388FF),
  'Export & License': Color(0xFF81C784),
  'Layers': Color(0xFF64B5F6),
  'Adjust': Color(0xFFFFB300),
  'Mask': Color(0xFF9575CD),
  'Text': Color(0xFFB388FF),
  'Canvas': Color(0xFF26A69A),
  'Export': Color(0xFF81C784),
};

/// The eight HSL band colours, in kHslBandNames order (band
/// centre hues 0/30/60/120/180/240/275/315): the band chips
/// wear their own colour, and the band's sliders take their
/// gradients from it.
const List<Color> kHslBandColors = <Color>[
  Color(0xFFE53935), // Red
  Color(0xFFFB8C00), // Orange
  Color(0xFFFDD835), // Yellow
  Color(0xFF43A047), // Green
  Color(0xFF26C6DA), // Aqua
  Color(0xFF1E88E5), // Blue
  Color(0xFF8E24AA), // Purple
  Color(0xFFD81B60), // Magenta
];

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
/// The app version label shown on the Profile tab. Kept in
/// step with pubspec.yaml's version by hand at each bump.
const String kVydraVersionLabel = '0.11.39';

/// Vydra's page transition (Premium Feel round): a short fade
/// with a small rise, ease-out — calm and premium, never
/// bouncy. Applied to every pushed route via the theme.
class VydraPageTransitionsBuilder extends PageTransitionsBuilder {
  const VydraPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final Animation<double> curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.035),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}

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
    pageTransitionsTheme: const PageTransitionsTheme(
      builders: <TargetPlatform, PageTransitionsBuilder>{
        TargetPlatform.android: VydraPageTransitionsBuilder(),
        TargetPlatform.iOS: VydraPageTransitionsBuilder(),
      },
    ),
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
    // Elevated buttons are primary actions wherever they
    // remain (the Audio panels' render actions, the Pass
    // screen's fallbacks): the Studio gold pill, so no
    // primary action renders in the old M3 gray.
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        backgroundColor: VydraColors.accent,
        foregroundColor: VydraColors.onAccent,
        disabledBackgroundColor: VydraColors.accentSoft,
        disabledForegroundColor: VydraColors.textSecondary,
        elevation: 0,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(999)),
        ),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      ),
    ),
    // Dialogs (Studio Phase 3): the app's dialog surface —
    // glossy black card, sheet radius, serif display title —
    // so every AlertDialog / SimpleDialog in the app (delete
    // confirm, name/text prompts, the photo dialogs, project
    // details) wears the system without per-call styling.
    dialogTheme: const DialogThemeData(
      backgroundColor: VydraColors.surface,
      iconColor: VydraColors.silver,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(VydraRadii.sheet)),
      ),
      titleTextStyle: TextStyle(
        fontFamily: 'Playfair Display',
        fontSize: 19,
        fontWeight: FontWeight.w700,
        color: VydraColors.textPrimary,
      ),
      contentTextStyle: TextStyle(
        fontSize: 14,
        height: 1.4,
        color: VydraColors.textSecondary,
      ),
    ),
    // Bottom sheets: the raised glossy surface and sheet
    // radius the sheets already pass by hand, as the theme
    // default so any sheet inherits the system.
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: VydraColors.surfaceRaised,
      modalBackgroundColor: VydraColors.surfaceRaised,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(VydraRadii.sheet),
        ),
      ),
    ),
    // Text fields: hairline outline, gold focus — the field
    // treatment the dialogs and the Pass redeem field share.
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VydraRadii.chip),
        borderSide: const BorderSide(color: VydraColors.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VydraRadii.chip),
        borderSide: const BorderSide(color: VydraColors.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(VydraRadii.chip),
        borderSide: const BorderSide(color: VydraColors.accent, width: 1.4),
      ),
      labelStyle: const TextStyle(
        fontSize: 14,
        color: VydraColors.textSecondary,
      ),
      floatingLabelStyle: const TextStyle(
        fontSize: 14,
        color: VydraColors.accent,
      ),
      hintStyle: const TextStyle(
        fontSize: 14,
        color: VydraColors.textTertiary,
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
