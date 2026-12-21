import 'package:flutter/material.dart';

/// Vydra design system (Sheroz, 2026-12-21) — portrait only,
/// Lightroom palette, flat fills. This replaces every earlier
/// design completely: no white/blue/green/blue flat, no
/// panel/flat shell, no landscape composition.
///
/// Tokens: near-black #101010 background, #1A1A1A panel,
/// #262626 raised, white #F5F5F5 text, grey #9A9A9E secondary.
/// Identity mix (Sheroz, 2026-12-21: "mixing two colors"):
/// blue #2E7CF6 -> teal #18C8B9 gradient is THE accent, used
/// for Export, New Project, selected nav/family/tool states,
/// the logo wordmark and slider active tracks. Panels stay
/// near-black; colour tools keep their own colours. Thin
/// sliders, hollow white-ring thumbs, signed number on
/// every slider.
class VydraColors {
  VydraColors._();

  static const Color background = Color(0xFF101010);

  /// Mix-tinted panel (Sheroz: "these interface too" — the
  /// blue->teal mix colours the whole interface, not only
  /// buttons): near-black lifted toward blue, still dark
  /// enough for white text everywhere.
  static const Color surface = Color(0xFF17212D);

  /// Translucent panel over preview (flat, no blur).
  static const Color surfaceOverlay = Color(0xCC17212D);
  static const Color surfaceRaised = Color(0xFF223140);
  static const Color border = Color(0xFF2E4256);

  /// Identity mix, colour 1: blue (selected state, Export).
  static const Color accent = Color(0xFF2E7CF6);
  static const Color accentSoft = Color(0x2E2E7CF6);

  /// Identity mix, colour 2: teal — always paired with
  /// [accent] as the blue->teal gradient, never a rainbow.
  static const Color accent2 = Color(0xFF18C8B9);
  static const Color accent2Soft = Color(0x2E18C8B9);
  static const Color onAccent = Color(0xFFFFFFFF);
  static const Color passAccent = Color(0xFF2E7CF6);
  static const Color passAccentSoft = Color(0x2E2E7CF6);

  /// Flat white for icons/labels on dark panels.
  static const Color inkWhite = Color(0xFFF5F5F5);

  /// THE identity gradient: blue -> teal, diagonal. Export
  /// pill, New Project, selected family chip/tool, primary
  /// buttons and the logo wordmark wear this.
  static const LinearGradient primaryGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[accent, accent2],
  );
  static const LinearGradient passGradient = primaryGradient;

  /// Soft blue->teal tint for selected pills/chips on dark
  /// panels (bottom nav, family item, trial pill, home row
  /// icon chips) — the mix at low alpha, white text on top.
  static const LinearGradient selectionGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0x402E7CF6), Color(0x4018C8B9)],
  );

  /// The soft tint reversed (teal -> blue) so alternating
  /// home rows read as one mix, not two flat colours.
  static const LinearGradient selectionGradientReverse =
      LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0x4018C8B9), Color(0x402E7CF6)],
  );
  /// Stronger soft mix for the selected bottom-nav pill.
  static const LinearGradient selectionGradientStrong =
      LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0x732E7CF6), Color(0x7318C8B9)],
  );

  /// Whole-interface wash: blue glow top-left, near-black
  /// middle, teal glow bottom-right. Flat gradient only —
  /// no blur, cheap on low-end phones. Behind every screen
  /// via the app builder + transparent scaffolds.
  static const LinearGradient interfaceWash = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[
      Color(0xFF16283F),
      Color(0xFF101418),
      Color(0xFF122B28),
    ],
    stops: <double>[0.0, 0.55, 1.0],
  );

  /// Card fill: dark surface with a faint mix wash.
  static const LinearGradient cardGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF1B2A3C), Color(0xFF152A2A)],
  );
  static const LinearGradient cardGradientReverse =
      LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF152A2A), Color(0xFF1B2A3C)],
  );

  /// Tool-panel fill: fainter mix wash than cards.
  static const LinearGradient panelGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: <Color>[Color(0xFF182636), Color(0xFF142624)],
  );

  /// Top/bottom bar fill: horizontal blue->teal tint.
  static const LinearGradient barGradient = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: <Color>[Color(0xFF1A2C42), Color(0xFF14302C)],
  );

  /// Gradient-tinted card/panel borders (blue side / teal
  /// side alternate so rows read as one mix).
  static const Color borderBlue = Color(0xFF33587E);
  static const Color borderTeal = Color(0xFF256B63);

  /// Timeline lane tints: video blue, audio teal, text the
  /// mix midpoint. Dark enough under clips/waveforms.
  static const Color videoLane = Color(0xFF1B2F47);
  static const Color audioLane = Color(0xFF14332E);
  static const Color textLane = Color(0xFF18313B);

  static const LinearGradient surfaceFlat =
      LinearGradient(colors: <Color>[surface, surface]);

  /// Translucent flat panel fill (no flat blur).
  static const Color panelOverlay = Color(0xB817212D);
  static const LinearGradient panelFlat = panelGradient;

  /// Audio waveform green (track colour, not flat accent).
  static const Color audioGreen = Color(0xFF2FBF71);
  static const Color audioGreenMuted = Color(0xFF1E5C3A);
  static const Color hairline = Color(0x14FFFFFF);
  static const LinearGradient stageFlat =
      LinearGradient(colors: <Color>[background, background]);
  static const Color textPrimary = Color(0xFFF5F5F5);
  static const Color textSecondary = Color(0xFF9A9A9E);
  static const Color textTertiary = Color(0xFF6E6E73);
  static const Color error = Color(0xFFFF6B6B);
  static const Color selection = Color(0xFF2E7CF6);
  static const Color selectionSoft = Color(0x2E2E7CF6);
}

/// Shared interface decorations (blue->teal mix everywhere):
/// cards, tool panels and bars wear the same wash so Home,
/// editor, photo, audio and design read as one interface.
BoxDecoration vydraCardDecoration({
  double radius = 14,
  bool reverse = false,
}) {
  return BoxDecoration(
    gradient: reverse
        ? VydraColors.cardGradientReverse
        : VydraColors.cardGradient,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: reverse
          ? VydraColors.borderTeal
          : VydraColors.borderBlue,
    ),
  );
}

BoxDecoration vydraPanelDecoration({double radius = 12}) {
  return BoxDecoration(
    gradient: VydraColors.panelGradient,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: VydraColors.border),
  );
}

/// Top/bottom bar: horizontal mix tint + hairline edge.
BoxDecoration vydraBarDecoration({bool topEdge = false}) {
  return BoxDecoration(
    gradient: VydraColors.barGradient,
    border: Border(
      top: topEdge
          ? const BorderSide(color: VydraColors.borderBlue)
          : BorderSide.none,
      bottom: topEdge
          ? BorderSide.none
          : const BorderSide(color: VydraColors.borderTeal),
    ),
  );
}

/// Full-screen interface wash behind a screen's content.
class VydraInterfaceBackground extends StatelessWidget {
  const VydraInterfaceBackground({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration:
          const BoxDecoration(gradient: VydraColors.interfaceWash),
      child: child,
    );
  }
}

/// Tool tile icons are flat white; blue is reserved for the
/// selected state, applied by the tile widget itself.
const Map<String, Color> kToolAccentColors = <String, Color>{
    'Trim': Color(0xFFF5F5F5),
  'Split': Color(0xFFF5F5F5),
  'Import': Color(0xFFF5F5F5),
  'Speed': Color(0xFFF5F5F5),
  'Speed & Reverse': Color(0xFFF5F5F5),
  'Text': Color(0xFFF5F5F5),
  'Text Editor': Color(0xFFF5F5F5),
    'Adjust': Color(0xFFF5F5F5),
  'Color Studio': Color(0xFFF5F5F5),
  'Auto Grade': Color(0xFFF5F5F5),
  'Reset': Color(0xFFF5F5F5),
  'Clarity & Sharpen': Color(0xFFF5F5F5),
  'Perspective': Color(0xFFF5F5F5),
  'Color Tools': Color(0xFFF5F5F5),
  'Mask Blur': Color(0xFFF5F5F5),
  'Color Scopes': Color(0xFFF5F5F5),
  'Motion Blur': Color(0xFFF5F5F5),
  'LockSteady': Color(0xFFF5F5F5),
  'Smart Continuity': Color(0xFFF5F5F5),
      'Auto Follow': Color(0xFFF5F5F5),
  '3D Track': Color(0xFFF5F5F5),
  'Overlays': Color(0xFFF5F5F5),
  'Animation': Color(0xFFF5F5F5),
  'Cutout': Color(0xFFF5F5F5),
  'Nulls': Color(0xFFF5F5F5),
  'Camera': Color(0xFFF5F5F5),
  'Shapes': Color(0xFFF5F5F5),
  'Particles': Color(0xFFF5F5F5),
  'Chroma Key': Color(0xFFF5F5F5),
  'Split Screen': Color(0xFFF5F5F5),
    'Audio Tools': Color(0xFFF5F5F5),
  'Volume Envelope': Color(0xFFF5F5F5),
  'Beat Grid': Color(0xFFF5F5F5),
  'Beat Pump': Color(0xFFF5F5F5),
  'DJ Blend': Color(0xFFF5F5F5),
  'Audio Split': Color(0xFFF5F5F5),
  'Voice Enhance': Color(0xFFF5F5F5),
  'Noise Reduce': Color(0xFFF5F5F5),
    // home, with the Pass).
  'Connect AI': Color(0xFFF5F5F5),
  'Match This Edit': Color(0xFFF5F5F5),
  'AI Edit Session': Color(0xFFF5F5F5),
  'Brush Tracker': Color(0xFFF5F5F5),
  'Object Remover': Color(0xFFF5F5F5),
  'Best Thumbnail': Color(0xFFF5F5F5),
  'Thumbnail': Color(0xFFF5F5F5),
  'Background Jobs': Color(0xFFF5F5F5),
    'Vydra Pass': Color(0xFFF5F5F5),
  'Quality Inspector': Color(0xFFF5F5F5),
  'GIF Export': Color(0xFFF5F5F5),
  'Platform Presets': Color(0xFFF5F5F5),
    'Layers': Color(0xFFF5F5F5),
  'Add Photo': Color(0xFFF5F5F5),
  'Add Text': Color(0xFFF5F5F5),
  'Edit Text': Color(0xFFF5F5F5),
  'Add Shape': Color(0xFFF5F5F5),
  'Add Solid': Color(0xFFF5F5F5),
  'Double Exposure': Color(0xFFF5F5F5),
  'Add Adjustment': Color(0xFFF5F5F5),
  'Layer Blend': Color(0xFFF5F5F5),
  'Mask Brush': Color(0xFFF5F5F5),
  'Canvas': Color(0xFFF5F5F5),
};

/// The hue each main tab's icon takes when selected
const Map<String, Color> kTabAccentColors = <String, Color>{
  'Edit': Color(0xFFF5F5F5),
  'Color & Image': Color(0xFFF5F5F5),
  'Effects & Tracking': Color(0xFFF5F5F5),
  'Audio': Color(0xFFF5F5F5),
  'AI Studio': Color(0xFFF5F5F5),
  'Export & License': Color(0xFFF5F5F5),
  'Layers': Color(0xFFF5F5F5),
  'Adjust': Color(0xFFF5F5F5),
  'Mask': Color(0xFFF5F5F5),
  'Text': Color(0xFFF5F5F5),
  'Canvas': Color(0xFFF5F5F5),
  'Export': Color(0xFFF5F5F5),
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
    secondary: VydraColors.accent2,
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
    // Transparent: the interface wash (app builder) shows
    // through every screen — Home, editor, photo, audio,
    // design all inherit the blue->teal mix background.
    scaffoldBackgroundColor: Colors.transparent,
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
      backgroundColor: Color(0xFF182A3E),
      foregroundColor: VydraColors.textPrimary,
      elevation: 0,
      scrolledUnderElevation: 0,
    ),
    // HDR-mockup sliders (+92): thin track, white round knob.
    sliderTheme: const SliderThemeData(
      // Active track paints the blue->teal identity gradient
      // (VydraGradientSliderTrackShape); activeTrackColor is
      // the fallback the shape honours when a caller sets it
      // transparent for its own colour-tool gradient bar.
      activeTrackColor: VydraColors.accent,
      inactiveTrackColor: Color(0xFF3A3A3C),
      thumbColor: Colors.white,
      overlayColor: VydraColors.selectionSoft,
      trackHeight: 2,
      trackShape: VydraGradientSliderTrackShape(),
      thumbShape: VydraHollowThumbShape(),
      overlayShape: RoundSliderOverlayShape(overlayRadius: 16),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Color(0xFF16283A),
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
    // screen's fallbacks): the Studio blue pill, so no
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
    // flat black card, sheet radius, serif display title —
    // so every AlertDialog / SimpleDialog in the app (delete
    // confirm, name/text prompts, the photo dialogs, project
    // details) wears the system without per-call styling.
    dialogTheme: const DialogThemeData(
      backgroundColor: VydraColors.surface,
      iconColor: VydraColors.inkWhite,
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
    // Bottom sheets: the raised flat surface and sheet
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
    // Text fields: hairline outline, blue focus — the field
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


/// Lightroom slider thumb: a hollow white ring (transparent
/// centre) so the track/value shows through, per Sheroz's
/// reference screenshots.
class VydraHollowThumbShape extends SliderComponentShape {
  const VydraHollowThumbShape({this.radius = 9});

  final double radius;

  @override
  Size getPreferredSize(bool isEnabled, bool isDiscrete) =>
      Size.fromRadius(radius);

  @override
  void paint(
    PaintingContext context,
    Offset center, {
    required Animation<double> activationAnimation,
    required Animation<double> enableAnimation,
    required bool isDiscrete,
    required TextPainter labelPainter,
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required TextDirection textDirection,
    required double value,
    required double textScaleFactor,
    required Size sizeWithOverflow,
  }) {
    final Paint ring = Paint()
      ..color = Colors.white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final Paint fill = Paint()
      ..color = const Color(0xFF1A1A1A)
      ..style = PaintingStyle.fill;
    context.canvas.drawCircle(center, radius - 1, fill);
    context.canvas.drawCircle(center, radius - 1, ring);
  }
}

/// Slider active track in the blue->teal identity gradient
/// (Sheroz two-colour mix, 2026-12-21). Respects a caller
/// that sets active/inactive track colours transparent —
/// the colour tools paint their own meaningful gradient bar
/// behind the slider and must not get this one on top.
class VydraGradientSliderTrackShape extends SliderTrackShape {
  const VydraGradientSliderTrackShape();

  @override
  Rect getPreferredRect({
    required RenderBox parentBox,
    Offset offset = Offset.zero,
    required SliderThemeData sliderTheme,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final double trackHeight = sliderTheme.trackHeight ?? 2;
    final double trackLeft = offset.dx;
    final double trackTop =
        offset.dy + (parentBox.size.height - trackHeight) / 2;
    return Rect.fromLTWH(
        trackLeft, trackTop, parentBox.size.width, trackHeight);
  }

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final Rect trackRect = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
      isEnabled: isEnabled,
      isDiscrete: isDiscrete,
    );
    final Radius radius = Radius.circular(trackRect.height / 2);
    final Color inactive =
        sliderTheme.inactiveTrackColor ?? const Color(0xFF3A3A3C);
    if (inactive.a > 0) {
      context.canvas.drawRRect(
        RRect.fromRectAndRadius(trackRect, radius),
        Paint()..color = inactive,
      );
    }
    final Color active =
        sliderTheme.activeTrackColor ?? VydraColors.accent;
    if (active.a == 0) return;
    final bool ltr = textDirection == TextDirection.ltr;
    final Rect activeRect = ltr
        ? Rect.fromLTRB(trackRect.left, trackRect.top,
            thumbCenter.dx, trackRect.bottom)
        : Rect.fromLTRB(thumbCenter.dx, trackRect.top,
            trackRect.right, trackRect.bottom);
    if (activeRect.width <= 0) return;
    context.canvas.save();
    context.canvas.clipRRect(
        RRect.fromRectAndRadius(trackRect, radius));
    context.canvas.drawRect(
      activeRect,
      Paint()
        ..shader = VydraColors.primaryGradient
            .createShader(trackRect),
    );
    context.canvas.restore();
  }
}
