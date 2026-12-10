import 'package:flutter/material.dart';

/// Vydra design tokens — Stage 5 design system (locked 2026-12-03;
/// palette revised 2026-12-04 to the user's monochrome reference;
/// RESKINNED 2026-12-10 to "Aurora" — Spark's own design, by
/// Sheroz's free choice: ink blue-black surfaces, a mint primary
/// accent, and a soft violet reserved for AI Studio / Vydra Pass
/// elements only. The champagne-gold metal era ends here; every
/// token below is Aurora's, so the whole app follows.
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

  /// App/stage background — Aurora ink, a blue-black
  /// (#0A0D12) so the video is always the brightest element.
  static const Color background = Color(0xFF0B0C0E);

  /// Standard card/panel surface (#12161E).
  static const Color surface = Color(0xFF15171B);

  /// Frosted panel surface (translucent ink, sits over the
  /// preview; the glass blur does the rest).
  static const Color surfaceFrosted = Color(0xCC15171B);

  /// Raised surface (sheets, snackbars, menus; #1A1F29).
  static const Color surfaceRaised = Color(0xFF1D2025);

  /// Hairline borders/dividers — white at ~7%.
  static const Color border = Color(0xFF2B3037);

  /// The primary accent — Aurora mint (#2FE6A8): active tool,
  /// selected states, playhead, primary buttons, slider tracks.
  /// On dark surfaces it reads as a mint icon/label; as a fill
  /// (primary buttons, selection pill) it pairs with
  /// [onAccent] ink text.
  static const Color accent = Color(0xFFD8DCE2);

  /// Accent at ~18% alpha (selection indicators, chips) — a
  /// subtle mint wash; also the selected tab's pill fill in
  /// the floating bars.
  static const Color accentSoft = Color(0x2ED8DCE2);

  /// Foreground on an accent fill — ink (mint button, ink text).
  static const Color onAccent = Color(0xFF0B0C0E);

  /// The secondary accent — soft violet (#8B7CFF), reserved
  /// ONLY for AI Studio and Vydra Pass elements (the Pass
  /// pill, premium surfaces, AI tiles). Never a general accent.
  static const Color passAccent = Color(0xFFD8DCE2);

  /// Violet at ~18% alpha — the Pass pill's tinted fill.
  static const Color passAccentSoft = Color(0x2ED8DCE2);

  /// Flat accent — the flat counterpart of the gradient token
  /// (historically named silver from the chrome era; the VALUE
  /// is the current design's flat accent, Aurora mint): chip
  /// text/icons, selected outlines, anywhere a full gradient
  /// would be too much.
  static const Color silver = Color(0xFFD8DCE2);

  /// The Aurora mint gradient — a bright-to-deep mint ramp
  /// (highlight #6FF5C0 → mint #2FE6A8 → deep #0E8A5F). Used
  /// for filled primary buttons (Export / Create) via the
  /// shared gradient-button widget. (Historically named
  /// silverGradient from the chrome era; the VALUE is the
  /// current design's gradient.)
  static const LinearGradient silverGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Color(0xFFF2F4F7),
      Color(0xFFD8DCE2),
      Color(0xFFC9CED6),
      Color(0xFF9EA7B3),
      Color(0xFF6B7280),
    ],
    stops: <double>[0.0, 0.3, 0.52, 0.78, 1.0],
  );

  /// The Aurora violet gradient — the Pass/AI counterpart of
  /// [silverGradient] (bright #B3A8FF → violet #8B7CFF → deep
  /// #4636B4): the Premium screen's pill button and emblem.
  static const LinearGradient passGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Color(0xFFF2F4F7),
      Color(0xFFD8DCE2),
      Color(0xFFC9CED6),
      Color(0xFF9EA7B3),
      Color(0xFF6B7280),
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
      Color(0xFF262A31),
      surface,
      surfaceRaised,
    ],
    stops: <double>[0.0, 0.4, 1.0],
  );

  /// Translucent dark fill for the floating-glass elements (the
  /// editor's tab bar and tools strip, the stage's import pills):
  /// dark enough to read as a surface, light enough that the
  /// frosted blur behind it shows through.
  static const Color glassSurface = Color(0xB815171B);

  /// The glass tint as a top-lit gradient: a subtle sheen pooled at
  /// the top edge settling into [glassSurface] — for the blurred
  /// floating bars (tab bar, tools strip).
  static const LinearGradient glassSheen = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: <Color>[
      Color(0xD12A2E35),
      glassSurface,
    ],
    stops: <double>[0.0, 1.0],
  );

  /// The audio family's colour — Aurora mint (the design's
  /// primary accent): live audio waveforms and audio accents
  /// across the editors — A1/A-track peaks in the video
  /// editor, the Audio Editor's waveforms and track sliders.
  static const Color audioMint = Color(0xFFD8DCE2);

  /// The mint at rest: muted tracks and quiet waveform
  /// states.
  static const Color audioMintMuted = Color(0xFF4A5058);

  /// Hairline divider inside the glass tab bar, between tabs —
  /// white at ~8%.
  static const Color glassDivider = Color(0x14FFFFFF);

  /// Fill of the selected tab's pill inside the glass bars —
  /// the Aurora mint at ~18%: the selected tab reads as a
  /// mint-tinted filled pill.
  static const Color glassSelected = Color(0x2E2E9BFF);

  /// The preview stage's gloss: a gentle diagonal light sweep,
  /// strongest at the top-left and fading down across a near-black
  /// base — the soft glass reflection of the reference look.
  static const LinearGradient stageGloss = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Color(0xFF262A31),
      Color(0xFF1D2025),
      surface,
      Color(0xFF0B0C0E),
    ],
    stops: <double>[0.0, 0.35, 0.7, 1.0],
  );
  static const Color textPrimary = Color(0xFFF2F4F7);
  static const Color textSecondary = Color(0xFF9EA7B3);
  static const Color textTertiary = Color(0xFF6B7280);
  static const Color error = Color(0xFFFF6B6B);

  /// Selection ONLY (Nexora silver language, +90): the one
  /// chromatic accent — selected nav/tab/tool, playhead,
  /// selection outlines. Never a fill for primary actions
  /// (those are silver) and never decoration.
  static const Color selection = Color(0xFF2E9BFF);
  static const Color selectionSoft = Color(0x2E2E9BFF);
}

/// Meaningful colour for tool tiles. AURORA RULE (2026-12-10):
/// the dock is one language — every tool tile wears the mint
/// accent on a raised-surface chip; ONLY the AI Studio family
/// and Vydra Pass wear the violet secondary. (This replaces
/// the 2026-12-05 per-family rainbow: in Aurora, colour
/// carries the AI/manual distinction, nothing else.) Tiles
/// whose label is absent here keep the chrome treatment.
const Map<String, Color> kToolAccentColors = <String, Color>{
  // Edit family — mint.
  'Trim': Color(0xFFD8DCE2),
  'Split': Color(0xFFD8DCE2),
  'Import': Color(0xFFD8DCE2),
  'Speed': Color(0xFFD8DCE2),
  'Speed & Reverse': Color(0xFFD8DCE2),
  'Text': Color(0xFFD8DCE2),
  'Text Editor': Color(0xFFD8DCE2),
  // Color & Image family — mint.
  'Adjust': Color(0xFFD8DCE2),
  'Color Studio': Color(0xFFD8DCE2),
  'Auto Grade': Color(0xFFD8DCE2),
  'Reset': Color(0xFFD8DCE2),
  'Clarity & Sharpen': Color(0xFFD8DCE2),
  'Perspective': Color(0xFFD8DCE2),
  'Color Tools': Color(0xFFD8DCE2),
  'Mask Blur': Color(0xFFD8DCE2),
  'Color Scopes': Color(0xFFD8DCE2),
  'Motion Blur': Color(0xFFD8DCE2),
  'LockSteady': Color(0xFFD8DCE2),
  'Smart Continuity': Color(0xFFD8DCE2),
  // Effects & Tracking family — mint (Chroma Key included:
  // Aurora has no exceptions in the dock).
  'Auto Follow': Color(0xFFD8DCE2),
  '3D Track': Color(0xFFD8DCE2),
  'Overlays': Color(0xFFD8DCE2),
  'Animation': Color(0xFFD8DCE2),
  'Cutout': Color(0xFFD8DCE2),
  'Nulls': Color(0xFFD8DCE2),
  'Camera': Color(0xFFD8DCE2),
  'Shapes': Color(0xFFD8DCE2),
  'Particles': Color(0xFFD8DCE2),
  'Chroma Key': Color(0xFFD8DCE2),
  'Split Screen': Color(0xFFD8DCE2),
  // Audio family — mint.
  'Audio Tools': Color(0xFFD8DCE2),
  'Volume Envelope': Color(0xFFD8DCE2),
  'Beat Grid': Color(0xFFD8DCE2),
  'Beat Pump': Color(0xFFD8DCE2),
  'DJ Blend': Color(0xFFD8DCE2),
  'Audio Split': Color(0xFFD8DCE2),
  'Voice Enhance': Color(0xFFD8DCE2),
  'Noise Reduce': Color(0xFFD8DCE2),
  // AI Studio family — violet (the secondary accent's only
  // home, with the Pass).
  'Connect AI': Color(0xFFD8DCE2),
  'Match This Edit': Color(0xFFD8DCE2),
  'AI Edit Session': Color(0xFFD8DCE2),
  'Brush Tracker': Color(0xFFD8DCE2),
  'Object Remover': Color(0xFFD8DCE2),
  'Best Thumbnail': Color(0xFFD8DCE2),
  'Thumbnail': Color(0xFFD8DCE2),
  'Background Jobs': Color(0xFFD8DCE2),
  // Export family — mint, except the Pass itself (violet).
  'Vydra Pass': Color(0xFFD8DCE2),
  'Quality Inspector': Color(0xFFD8DCE2),
  'GIF Export': Color(0xFFD8DCE2),
  'Platform Presets': Color(0xFFD8DCE2),
  // Photo workspace tiles — mint.
  'Layers': Color(0xFFD8DCE2),
  'Add Photo': Color(0xFFD8DCE2),
  'Add Text': Color(0xFFD8DCE2),
  'Edit Text': Color(0xFFD8DCE2),
  'Add Shape': Color(0xFFD8DCE2),
  'Add Solid': Color(0xFFD8DCE2),
  'Double Exposure': Color(0xFFD8DCE2),
  'Add Adjustment': Color(0xFFD8DCE2),
  'Layer Blend': Color(0xFFD8DCE2),
  'Mask Brush': Color(0xFFD8DCE2),
  'Canvas': Color(0xFFD8DCE2),
};

/// The hue each main tab's icon takes when selected
/// (Aurora: mint everywhere; AI Studio and Export & License —
/// the Pass's tab — take the violet secondary).
const Map<String, Color> kTabAccentColors = <String, Color>{
  'Edit': Color(0xFFD8DCE2),
  'Color & Image': Color(0xFFD8DCE2),
  'Effects & Tracking': Color(0xFFD8DCE2),
  'Audio': Color(0xFFD8DCE2),
  'AI Studio': Color(0xFFD8DCE2),
  'Export & License': Color(0xFFD8DCE2),
  'Layers': Color(0xFFD8DCE2),
  'Adjust': Color(0xFFD8DCE2),
  'Mask': Color(0xFFD8DCE2),
  'Text': Color(0xFFD8DCE2),
  'Canvas': Color(0xFFD8DCE2),
  'Export': Color(0xFFD8DCE2),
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

/// Corner radii — Aurora's language: cards at 20, sheets a
/// touch larger, chips and fields fully pill.
class VydraRadii {
  VydraRadii._();

  static const double chip = 999;
  static const double card = 20;
  static const double sheet = 24;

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
const String kVydraVersionLabel = '0.11.73';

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
    // HDR-mockup sliders (+92): thin track, white round knob.
    sliderTheme: const SliderThemeData(
      activeTrackColor: VydraColors.silver,
      inactiveTrackColor: VydraColors.border,
      thumbColor: Colors.white,
      overlayColor: VydraColors.selectionSoft,
      trackHeight: 2.5,
      thumbShape: RoundSliderThumbShape(enabledThumbRadius: 8),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 16),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: VydraColors.surface,
      indicatorColor: VydraColors.selectionSoft,
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith<TextStyle>(
        (Set<WidgetState> states) {
          final bool selected = states.contains(WidgetState.selected);
          return TextStyle(
            fontSize: 11,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color:
                selected ? VydraColors.selection : VydraColors.textSecondary,
          );
        },
      ),
      iconTheme: WidgetStateProperty.resolveWith<IconThemeData>(
        (Set<WidgetState> states) {
          final bool selected = states.contains(WidgetState.selected);
          return IconThemeData(
            size: 24,
            color:
                selected ? VydraColors.selection : VydraColors.textSecondary,
          );
        },
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: VydraColors.accent,
        foregroundColor: VydraColors.onAccent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(999)),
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
