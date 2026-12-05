import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'ai_connect.dart';
import 'ai_config.dart';
import 'app_settings.dart';
import 'audio_studio.dart';
import 'icon_art.dart';
import 'premium.dart';
import 'premium_screen.dart';
import 'serif_font.dart';
import 'grade_lut.dart';
import 'photo_layers.dart';
import 'project.dart';
import 'plan_engine.dart';
import 'jobs.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Register the bundled serif display face (wordmark +
  // headers) before the first frame.
  await loadPlayfairDisplay();
  runApp(const VydraApp());
}

/// Vydra — Stage 5.
///
/// M1 was the skeleton plus the build pipeline. M2 slice 1 makes projects
/// real (create/list/delete, persisted as JSON), imports a source video
/// from the gallery, and plays it in the editor preview. M2 slice 2 adds
/// the first real edit: a persisted trim range (Edit tab) and an export
/// of the trimmed clip through the mobile_video_pro engine (Export tab),
/// with a play-export preview toggle. M2 slice 3 generalises the trim
/// range into kept parts: Split at the playhead and Delete part on the
/// timeline, playback that skips the deleted parts, and a segmented
/// export that joins the kept parts into one file. The multi-clip round
/// generalises parts into a real timeline: a list of clips, each a range
/// of its OWN source file (older projects migrate losslessly on load),
/// played back to back across controller swaps and exported as one
/// joined file — plus repeatable extra tracks (overlay video tracks
/// V2, V3, …, previewed as picture-in-picture, and extra audio tracks
/// A2, A3, …), which all export: audio tracks through the Media3
/// composition, overlay videos through the native composite pass.
/// Per-clip speed and reverse (a native pre-render) round out the
/// Edit tab. Projects come in three kinds — video, photo (a
/// full layer workspace since Phase 6) and audio (the Audio
/// Studio). Since the strip honesty sweep (2026-12-05) every
/// tile in the strip is a real tool; the only tiles that
/// cannot run yet are the two AI Studio brains still in
/// training, and they say so in plain words when tapped.
class VydraApp extends StatelessWidget {
  const VydraApp({super.key});

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = buildVydraTheme();
    return MaterialApp(
      title: 'Vydra',
      theme: theme,
      darkTheme: theme,
      themeMode: ThemeMode.dark, // Dark-only in v1, per the design system.
      home: const ProjectListScreen(),
    );
  }
}

/// The Vydra wordmark in chrome-silver gradient (the metal
/// logo treatment from the install screen and Sheroz's Home
/// reference).
class VydraWordmark extends StatelessWidget {
  const VydraWordmark({super.key, this.fontSize = 26});

  final double fontSize;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      shaderCallback: (Rect bounds) =>
          VydraColors.silverGradient.createShader(bounds),
      child: Text(
        'Vydra',
        style: TextStyle(
          fontFamily: 'Playfair Display',
          fontSize: fontSize,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.2,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// Crafted chrome emblem art (Premium Feel round): the play
/// logo, clapperboard, photo frame and audio wave drawn as
/// vector chrome — silver gradients, dark glass bodies, a
/// gloss highlight — instead of emoji or stock imagery. One
/// painter, four kinds: 'logo', 'clapper', 'photo', 'audio'.
class ChromeEmblem extends StatelessWidget {
  const ChromeEmblem({super.key, required this.kind, this.size = 64});

  final String kind;
  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _ChromeEmblemPainter(kind)),
    );
  }
}

class _ChromeEmblemPainter extends CustomPainter {
  _ChromeEmblemPainter(this.kind);

  final String kind;

  @override
  void paint(Canvas canvas, Size size) {
    final double s = size.width;
    final Rect full = Offset.zero & size;
    final Shader silver = const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: <Color>[
        Color(0xFFEACC9C),
        Color(0xFFD9BB8E),
        Color(0xFFC8AA7F),
        Color(0xFFA68B63),
        Color(0xFF8E7553),
      ],
      stops: <double>[0.0, 0.35, 0.55, 0.8, 1.0],
    ).createShader(full);
    final Paint silverFill = Paint()..shader = silver;
    final Paint silverStroke = Paint()
      ..shader = silver
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeCap = StrokeCap.round;
    final Paint body = Paint()..color = const Color(0xFF17171C);
    final Paint gloss = Paint()
      ..color = Colors.white.withValues(alpha: 0.10);

    Offset p(double x, double y) => Offset(x * s, y * s);

    void glossSweep() {
      final Path g = Path()
        ..moveTo(0, 0.30 * s)
        ..quadraticBezierTo(0.5 * s, 0.02 * s, s, 0.22 * s)
        ..lineTo(s, 0)
        ..lineTo(0, 0)
        ..close();
      canvas.drawPath(g, gloss);
    }

    switch (kind) {
      case 'logo':
        final Path outer = Path()
          ..moveTo(0.30 * s, 0.18 * s)
          ..lineTo(0.82 * s, 0.50 * s)
          ..lineTo(0.30 * s, 0.82 * s)
          ..close();
        canvas.drawPath(outer, body);
        silverStroke.strokeWidth = 0.075 * s;
        canvas.drawPath(outer, silverStroke);
        final Path inner = Path()
          ..moveTo(0.42 * s, 0.35 * s)
          ..lineTo(0.68 * s, 0.50 * s)
          ..lineTo(0.42 * s, 0.65 * s)
          ..close();
        canvas.drawPath(inner, silverFill);
      case 'photo':
        final RRect frame = RRect.fromRectAndRadius(
          Rect.fromLTWH(0.13 * s, 0.17 * s, 0.74 * s, 0.66 * s),
          Radius.circular(0.09 * s),
        );
        canvas.drawRRect(frame, body);
        silverStroke.strokeWidth = 0.035 * s;
        canvas.drawRRect(frame, silverStroke);
        canvas.drawCircle(p(0.33, 0.37), 0.055 * s, silverFill);
        final Path mountains = Path()
          ..moveTo(0.19 * s, 0.79 * s)
          ..lineTo(0.40 * s, 0.53 * s)
          ..lineTo(0.52 * s, 0.67 * s)
          ..lineTo(0.63 * s, 0.55 * s)
          ..lineTo(0.81 * s, 0.79 * s)
          ..close();
        canvas.drawPath(mountains, silverFill);
        glossSweep();
      case 'audio':
        canvas.drawCircle(
          p(0.5, 0.5),
          0.40 * s,
          Paint()
            ..color = Colors.white.withValues(alpha: 0.16)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.018 * s,
        );
        const List<double> heights = <double>[
          0.16, 0.32, 0.50, 0.64, 0.50, 0.32, 0.16,
        ];
        for (int i = 0; i < heights.length; i++) {
          final double x = (0.20 + i * 0.10) * s;
          final double h = heights[i] * s;
          canvas.drawRRect(
            RRect.fromRectAndRadius(
              Rect.fromLTWH(x, (s - h) / 2, 0.055 * s, h),
              Radius.circular(0.03 * s),
            ),
            silverFill,
          );
        }
      default: // 'clapper'
        // Orbit ring behind the board.
        canvas.save();
        canvas.translate(0.5 * s, 0.60 * s);
        canvas.rotate(-0.18);
        canvas.drawOval(
          Rect.fromCenter(
            center: Offset.zero,
            width: 0.94 * s,
            height: 0.34 * s,
          ),
          Paint()
            ..color = Colors.white.withValues(alpha: 0.28)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 0.014 * s,
        );
        canvas.restore();
        // Board.
        final RRect board = RRect.fromRectAndRadius(
          Rect.fromLTWH(0.17 * s, 0.40 * s, 0.66 * s, 0.44 * s),
          Radius.circular(0.06 * s),
        );
        canvas.drawRRect(board, body);
        silverStroke.strokeWidth = 0.028 * s;
        canvas.drawRRect(board, silverStroke);
        // Slats: a tilted striped bar over the board's top.
        canvas.save();
        canvas.translate(0.5 * s, 0.33 * s);
        canvas.rotate(-0.13);
        final Rect slatRect = Rect.fromCenter(
          center: Offset.zero,
          width: 0.74 * s,
          height: 0.15 * s,
        );
        canvas.clipRRect(
          RRect.fromRectAndRadius(slatRect, Radius.circular(0.03 * s)),
        );
        canvas.drawRect(slatRect, body);
        final Paint stripe = Paint()..color = const Color(0xFFEACC9C);
        for (int i = -1; i < 5; i++) {
          final Path band = Path()
            ..moveTo((i * 0.19 - 0.37) * s, 0.09 * s)
            ..lineTo((i * 0.19 - 0.28) * s, -0.09 * s)
            ..lineTo((i * 0.19 - 0.19) * s, -0.09 * s)
            ..lineTo((i * 0.19 - 0.28) * s, 0.09 * s)
            ..close();
          canvas.drawPath(band, stripe);
        }
        canvas.restore();
        silverStroke.strokeWidth = 0.024 * s;
        canvas.save();
        canvas.translate(0.5 * s, 0.33 * s);
        canvas.rotate(-0.13);
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromCenter(
              center: Offset.zero,
              width: 0.74 * s,
              height: 0.15 * s,
            ),
            Radius.circular(0.03 * s),
          ),
          silverStroke,
        );
        canvas.restore();
        // Play triangle on the board.
        final Path tri = Path()
          ..moveTo(0.43 * s, 0.52 * s)
          ..lineTo(0.61 * s, 0.62 * s)
          ..lineTo(0.43 * s, 0.72 * s)
          ..close();
        canvas.drawPath(tri, silverFill);
        glossSweep();
    }
  }

  @override
  bool shouldRepaint(_ChromeEmblemPainter oldDelegate) =>
      oldDelegate.kind != kind;
}

/// Press feedback (Premium Feel round): scales its child down
/// a touch while a pointer is held on it. Built on a Listener,
/// so it never competes with the child's own tap handling —
/// InkWell ripples and gestures inside keep working.
class _Pressable extends StatefulWidget {
  const _Pressable({required this.child, this.scale = 0.97});

  final Widget child;
  final double scale;

  @override
  State<_Pressable> createState() => _PressableState();
}

class _PressableState extends State<_Pressable> {
  bool _down = false;

  void _set(bool value) {
    if (_down != value && mounted) setState(() => _down = value);
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedScale(
        scale: _down ? widget.scale : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: widget.child,
      ),
    );
  }
}

/// One tool inside a tab: user-facing name, its own icon, and whether it
/// belongs to Vydra Pass (premium items carry the accent chip).
/// [note] is set only on a tile that is shown before its feature
/// can run (the two AI Studio brains still in training): tapping
/// the tile explains, in plain words, exactly what it is waiting
/// for. A tile with no real handler and no honest note does not
/// belong in the strip at all (strip honesty sweep, 2026-12-05).
class EditorTool {
  const EditorTool(this.name, this.icon, {this.premium = false, this.note});

  final String name;
  final IconData icon;
  final bool premium;
  final String? note;
}

/// One editor tab: label and icon for the bottom navigation, plus the
/// user-facing tools it carries (MODULES.md, 2026-12-02 layout).
class EditorTab {
  const EditorTab({
    required this.label,
    required this.icon,
    required this.tagline,
    required this.tools,
  });

  final String label;
  final IconData icon;
  final String tagline;
  final List<EditorTool> tools;
}

/// The six tabs and their tools, by user-facing name (MODULES.md).
/// Internal names map as: color_grade -> Color Studio,
/// clarity_tools -> Clarity & Sharpen, stabilize_v2 -> LockSteady,
/// follow_cam -> Auto Follow, camera_track_3d -> 3D Track,
/// reference_mode -> Match This Edit, editor_session -> AI Edit Session,
/// audio_layers -> Audio Split, premium_tools -> Vydra Pass.
const List<EditorTab> kEditorTabs = <EditorTab>[
  EditorTab(
    label: 'Edit',
    icon: Icons.content_cut,
    tagline: 'The timeline and the everyday cuts.',
    // Only real tools are listed (strip honesty sweep,
    // 2026-12-05): the everyday edit actions (Split, Import,
    // trim, per-part mute…) live in the timeline action row,
    // and the strip carries the two panel tools. The umbrella
    // tiles that used to sit here (Video Tools, Editor Core)
    // and the unbuilt features (Keyframes, Clean Cut
    // (I-frame), Multicam, Nested Sequences) were removed
    // rather than left as dead labels — the four genuine
    // features are recorded as named future work in the
    // product plan.
    tools: <EditorTool>[
      EditorTool('Speed', Icons.speed),
      EditorTool('Text Editor', Icons.text_fields),
    ],
  ),
  EditorTab(
    label: 'Color & Image',
    icon: Icons.color_lens_outlined,
    tagline: 'Grade, sharpen and steady the picture.',
    tools: <EditorTool>[
      EditorTool('Color Studio', Icons.palette),
      EditorTool('Clarity & Sharpen', Icons.contrast),
      EditorTool('Perspective', Icons.transform),
      EditorTool('Motion Blur', Icons.blur_on),
      EditorTool('LockSteady', Icons.center_focus_strong),
      EditorTool('Mask Blur', Icons.blur_circular),
      EditorTool('Color Scopes', Icons.show_chart),
      EditorTool('Color Tools', Icons.colorize),
      EditorTool('Smart Continuity', Icons.compare),
    ],
  ),
  EditorTab(
    label: 'Effects & Tracking',
    icon: Icons.blur_on,
    tagline: 'Overlays, animation and things that follow the action.',
    tools: <EditorTool>[
      EditorTool('Auto Follow', Icons.gps_fixed),
      EditorTool('3D Track', Icons.view_in_ar),
      EditorTool('Overlays', Icons.layers_outlined),
      EditorTool('Animation', Icons.animation),
      EditorTool('Cutout', Icons.person_remove),
      EditorTool('Particles', Icons.grain),
      EditorTool('Chroma Key', Icons.gradient),
      EditorTool('Split Screen', Icons.splitscreen),
    ],
  ),
  EditorTab(
    label: 'Audio',
    icon: Icons.graphic_eq,
    tagline: 'Sound, layers and voice.',
    tools: <EditorTool>[
      EditorTool('Audio Tools', Icons.audiotrack),
      EditorTool('Volume Envelope', Icons.show_chart, premium: true),
      EditorTool('Beat Grid', Icons.grid_on),
      EditorTool('Beat Pump', Icons.graphic_eq, premium: true),
      EditorTool('DJ Blend', Icons.merge_type, premium: true),
      EditorTool('Audio Split', Icons.call_split),
      EditorTool('Voice Enhance', Icons.record_voice_over),
      EditorTool('Noise Reduce', Icons.waves),
    ],
  ),
  EditorTab(
    label: 'AI Studio',
    icon: Icons.auto_awesome,
    tagline: 'Your own AI drives the edit — or show it a reference.',
    tools: <EditorTool>[
      EditorTool('Match This Edit', Icons.compare_arrows, premium: true),
      EditorTool('AI Edit Session', Icons.smart_toy, premium: true),
      EditorTool(
        'Brush Tracker',
        Icons.brush,
        premium: true,
        note: 'Brush Tracker arrives when its AI brain finishes training',
      ),
      EditorTool(
        'Object Remover',
        Icons.auto_fix_high,
        premium: true,
        note: 'Object Remover arrives when its AI brain finishes training',
      ),
      EditorTool('Best Thumbnail', Icons.image_search),
      EditorTool('Connect AI', Icons.key_outlined),
    ],
  ),
  EditorTab(
    label: 'Export & License',
    icon: Icons.ios_share,
    tagline: 'Finish, check and share — and Vydra Pass.',
    tools: <EditorTool>[
      EditorTool('Vydra Pass', Icons.workspace_premium, premium: true),
      EditorTool('Quality Inspector', Icons.fact_check),
      EditorTool('GIF Export', Icons.gif),
      EditorTool('Thumbnail', Icons.image),
      EditorTool('Platform Presets', Icons.devices),
    ],
  ),
];

/// The six tabs of the PHOTO workspace (Phase 6). A photo
/// project with a layer document shows THESE tabs instead of
/// the video ones — same six slots in the glass bar, photo
/// tools only; nothing video-shaped is shown, not even greyed.
/// The tools lists name what each tab carries; the strip and
/// panels are built per tab in the editor state.
const List<EditorTab> kPhotoTabs = <EditorTab>[
  EditorTab(
    label: 'Layers',
    icon: Icons.layers,
    tagline: 'The layer stack — add, stack, blend.',
    tools: <EditorTool>[
      EditorTool('Layers', Icons.layers),
      EditorTool('Add Photo', Icons.add_photo_alternate_outlined),
      EditorTool('Add Text', Icons.text_fields),
      EditorTool('Add Shape', Icons.shape_line_outlined),
      EditorTool('Add Solid', Icons.format_color_fill),
      EditorTool('Double Exposure', Icons.exposure_outlined),
    ],
  ),
  EditorTab(
    label: 'Adjust',
    icon: Icons.tune,
    tagline: 'Adjustment layers and per-layer blending.',
    tools: <EditorTool>[
      EditorTool('Add Adjustment', Icons.tune),
      EditorTool('Layer Blend', Icons.opacity),
    ],
  ),
  EditorTab(
    label: 'Mask',
    icon: Icons.brush,
    tagline: 'Paint where a layer shows and hides.',
    tools: <EditorTool>[
      EditorTool('Mask Brush', Icons.brush),
    ],
  ),
  EditorTab(
    label: 'Text',
    icon: Icons.text_fields,
    tagline: 'Text layers — content, size, colour.',
    tools: <EditorTool>[
      EditorTool('Add Text', Icons.text_fields),
      EditorTool('Edit Text', Icons.edit),
    ],
  ),
  EditorTab(
    label: 'Canvas',
    icon: Icons.crop,
    tagline: 'Canvas size, background, crop and straighten.',
    tools: <EditorTool>[
      EditorTool('Canvas Size', Icons.aspect_ratio),
      EditorTool('Background', Icons.format_color_fill),
      EditorTool('Crop', Icons.crop),
      EditorTool('Rotate', Icons.rotate_right),
      EditorTool('Straighten', Icons.straighten),
    ],
  ),
  EditorTab(
    label: 'Export',
    icon: Icons.ios_share,
    tagline: 'Render the stack at full resolution.',
    tools: <EditorTool>[
      EditorTool('Export Photo', Icons.ios_share),
    ],
  ),
];

/// The tiny caption under each tab-bar label (VYDRA STUDIO
/// round, from Sheroz's mockup): the tab's name on the first
/// line, this hint of its contents on the second, in the
/// mockup's parenthesised style. Keyed by tab label; a label
/// missing here simply shows no caption.
const Map<String, String> kTabCaptions = <String, String>{
  'Edit': '(Trim/Split)',
  'Color & Image': '(HSL/Scopes)',
  'Effects & Tracking': '(3D/Cutout)',
  'Audio': '(Vol/Env)',
  'AI Studio': '(Vydra AI)',
  'Export & License': '(Vydra Pass 💎)',
  'Layers': '(Add/Stack)',
  'Adjust': '(Blend)',
  'Mask': '(Paint)',
  'Text': '(Type)',
  'Canvas': '(Frame)',
  'Export': '(Save)',
};

void _showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message)),
  );
}

/// "Dec 4, 2026 · 3:12 AM" — hand-rolled so no intl dependency is needed.
String _formatDate(DateTime dt) {
  const List<String> months = <String>[
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final int hour12 = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
  final String ampm = dt.hour < 12 ? 'AM' : 'PM';
  final String minute = dt.minute.toString().padLeft(2, '0');
  return '${months[dt.month - 1]} ${dt.day}, ${dt.year} · $hour12:$minute $ampm';
}

/// The display name of a clip pre-render kind (the panels'
/// shared vocabulary): the Phase A passes plus Phase C's Auto
/// Follow and Cutout.
String _preRenderKindName(String? kind) {
  return switch (kind) {
    'motionBlur' => 'Motion Blur',
    'stabilize' => 'LockSteady',
    'follow' => 'Auto Follow',
    'cutout' => 'Cutout',
    _ => 'Render',
  };
}

/// "1:23" for the preview transport labels.
String _formatDuration(Duration d) {
  final int totalSeconds = d.inSeconds < 0 ? 0 : d.inSeconds;
  final int minutes = totalSeconds ~/ 60;
  final int seconds = totalSeconds % 60;
  return '$minutes:${seconds.toString().padLeft(2, '0')}';
}

/// "74.5 MB" / "812 KB" for the exported file's size line.
String _formatBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}

/// Small premium pill shown in app bars. Accent color is reserved for
/// premium moments like this one. Since M5 the pill carries the
/// live entitlement status in plain words ("Trial: 9 days left",
/// "Vydra Pass active", "Trial ended") and opens the Premium
/// screen.
class VydraPassChip extends StatelessWidget {
  const VydraPassChip({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: InkWell(
        borderRadius: VydraRadii.cardRadius,
        onTap: () => openPremiumScreen(context),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: VydraColors.accentSoft,
            borderRadius: VydraRadii.cardRadius,
            border: Border.all(color: VydraColors.silver),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.workspace_premium_outlined,
                size: 16,
                color: VydraColors.silver,
              ),
              const SizedBox(width: 6),
              ListenableBuilder(
                listenable: PremiumController.instance,
                builder: (BuildContext context, Widget? _) {
                  final PremiumController pc = PremiumController.instance;
                  return Text(
                    pc.loaded ? pc.statusNow().statusLine : 'Vydra Pass',
                    style: const TextStyle(
                      color: VydraColors.silver,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A filled primary button wearing the chrome-silver gradient instead
/// of the theme's flat accent fill — same shape, padding and type as a
/// FilledButton, black label on polished silver. Every filled accent
/// button in the app goes through here so the chrome stays consistent;
/// the gradient dims while the button is disabled.
class SilverFilledButton extends StatelessWidget {
  const SilverFilledButton({
    super.key,
    required this.onPressed,
    required Widget child,
  })  : icon = null,
        label = child;

  const SilverFilledButton.icon({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
  });

  final VoidCallback? onPressed;
  final Widget? icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    final ButtonStyle style = FilledButton.styleFrom(
      backgroundColor: Colors.transparent,
      foregroundColor: VydraColors.onAccent,
      shadowColor: Colors.transparent,
      shape: const RoundedRectangleBorder(
        borderRadius: VydraRadii.cardRadius,
      ),
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
    );
    final Widget button = icon == null
        ? FilledButton(onPressed: onPressed, style: style, child: label)
        : FilledButton.icon(
            onPressed: onPressed,
            style: style,
            icon: icon!,
            label: label,
          );
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: VydraColors.silverGradient,
        borderRadius: VydraRadii.cardRadius,
      ),
      child: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: button,
      ),
    );
  }
}

/// A dark-glass pill button: translucent dark fill, hairline border,
/// white text and icon. Only the preview stage's import actions wear
/// this (the floating-glass reference look); primary actions
/// elsewhere keep the chrome-silver [SilverFilledButton]. Same type
/// size and padding as the silver button; the fill dims while the
/// button is disabled.
class GlassButton extends StatelessWidget {
  const GlassButton.icon({
    super.key,
    required this.onPressed,
    required this.icon,
    required this.label,
  });

  final VoidCallback? onPressed;
  final Widget icon;
  final Widget label;

  @override
  Widget build(BuildContext context) {
    const BorderRadius pillRadius = BorderRadius.all(Radius.circular(999));
    final ButtonStyle style = FilledButton.styleFrom(
      backgroundColor: Colors.transparent,
      foregroundColor: VydraColors.textPrimary,
      shadowColor: Colors.transparent,
      shape: const RoundedRectangleBorder(borderRadius: pillRadius),
      textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: VydraColors.glassSurface,
        borderRadius: pillRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Opacity(
        opacity: onPressed == null ? 0.45 : 1,
        child: FilledButton.icon(
          onPressed: onPressed,
          style: style,
          icon: icon,
          label: label,
        ),
      ),
    );
  }
}

/// Home: the project list. Projects are real in M2 — created, persisted
/// and deleted through [ProjectStore].
class ProjectListScreen extends StatefulWidget {
  const ProjectListScreen({super.key});

  @override
  State<ProjectListScreen> createState() => _ProjectListScreenState();
}

class _ProjectListScreenState extends State<ProjectListScreen> {
  final ProjectStore _store = ProjectStore();
  List<Project> _projects = <Project>[];
  bool _loading = true;

  /// The shell's selected tab (Premium Feel round):
  /// 0 Home, 1 Projects, 2 Premium, 3 Profile.
  int _shellTab = 0;

  /// The Projects view's studio filter ('video' / 'photo' /
  /// 'audio'), set when the editor's studio switcher lands
  /// here (VYDRA STUDIO round); null shows every project.
  /// Cleared from the filter chip or by tapping the
  /// Projects nav item directly.
  String? _projectsKindFilter;

  /// Branded splash (Premium Feel round): shown over the shell
  /// at cold start, fading out after ~1s. Pure presentation —
  /// the shell loads underneath it in parallel.
  bool _splashVisible = true;
  bool _splashFading = false;

  /// Lazily extracted thumbnails for project rows, by project
  /// id (video projects that never got a Best Thumbnail, and
  /// photo projects' base image, resolve through here).
  final Map<String, String> _homeThumbs = <String, String>{};
  final Set<String> _thumbTried = <String>{};

  @override
  void initState() {
    super.initState();
    // Vydra Pass (M5): load the entitlement state — the first
    // launch on this device starts the 15-day trial clock.
    PremiumController.instance.load();
    AppSettings.instance.load();
    _reload();
    Timer(const Duration(milliseconds: 1050), () {
      if (mounted) setState(() => _splashFading = true);
    });
  }

  Future<void> _reload() async {
    final List<Project> loaded = await _store.load();
    if (!mounted) return;
    setState(() {
      _projects = loaded;
      _loading = false;
    });
    _ensureHomeThumbs();
  }

  /// The thumbnail a project row shows: the saved thumbnail
  /// when there is one, else the lazily resolved one.
  String? _thumbFor(Project project) =>
      project.thumbnailPath ?? _homeThumbs[project.id];

  /// Resolves row thumbnails in the background: a photo
  /// project's first image layer, or one frame extracted from
  /// a video project's first clip. Failures leave the styled
  /// placeholder — a row never blocks on this.
  Future<void> _ensureHomeThumbs() async {
    for (final Project project in _projects) {
      if (project.thumbnailPath != null ||
          _homeThumbs.containsKey(project.id) ||
          _thumbTried.contains(project.id)) {
        continue;
      }
      _thumbTried.add(project.id);
      String? found;
      if (project.isPhoto) {
        final PhotoDoc? doc = project.photoDoc;
        if (doc != null) {
          for (final PhotoLayer layer in doc.layers) {
            if (layer.type == 'image' && layer.sourcePath != null) {
              found = layer.sourcePath;
              break;
            }
          }
        }
      } else if (!project.isAudio) {
        final List<EditClip>? clips = project.clips;
        final String? source = (clips != null && clips.isNotEmpty)
            ? clips.first.effectiveSourcePath
            : project.sourceVideoPath;
        if (source != null) {
          try {
            final List<String?> frames =
                await MobileVideoFrames.extractFrames(
                  source,
                  <int>[0],
                  heightPx: 360,
                );
            if (frames.isNotEmpty) found = frames.first;
          } on PlatformException {
            found = null;
          }
        }
      }
      if (found != null && mounted) {
        setState(() => _homeThumbs[project.id] = found!);
      }
    }
  }

  /// Renames a project from a row's menu (same dialog and
  /// store path as the editor's rename).
  Future<void> _renameProjectFromList(Project project) async {
    final String? next = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextContentDialog(
        title: 'Rename project',
        initial: project.name,
        label: 'Project name',
        hint: null,
      ),
    );
    if (next == null || !mounted) return;
    final String trimmed = next.trim();
    if (trimmed.isEmpty || trimmed == project.name) return;
    project.name = trimmed;
    await _store.update(project);
    await _reload();
  }

  /// Create a project of [kind] ('video' or 'photo'): the name
  /// dialog first, then straight into the editor.
  Future<void> _createProject(String kind) async {
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _NameProjectDialog(),
    );
    if (name == null || !mounted) return;
    final Project project = await _store.create(name, kind: kind);
    await _reload();
    if (!mounted) return;
    await _openProject(project);
  }

  /// The big creation entries at the top of Home: "Video
  /// Editor", "Photo Editor" and "Audio Editor" (Phase 7).
  /// Tapping one goes straight to the name dialog and creates
  /// a project of that kind.
  Widget _buildCreateOptions() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: _CreateOptionCard(
            icon: Icons.movie_outlined,
            label: 'Video Editor',
            emblem: 'clapper',
            onTap: () => _createProject('video'),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _CreateOptionCard(
            icon: Icons.image_outlined,
            label: 'Photo Editor',
            emblem: 'photo',
            onTap: () => _createProject('photo'),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _CreateOptionCard(
            icon: Icons.audiotrack,
            label: 'Audio Editor',
            emblem: 'audio',
            onTap: () => _createProject('audio'),
          ),
        ),
      ],
    );
  }

  Future<void> _openProject(Project project) async {
    final String? result = await Navigator.of(context).push<String?>(
      MaterialPageRoute<String?>(
        builder: (BuildContext context) => project.isAudio
            ? AudioStudioScreen(store: _store, project: project)
            : EditorScreen(store: _store, project: project),
      ),
    );
    await _reload();
    if (!mounted) return;
    // The editor's studio switcher (VYDRA STUDIO round) pops
    // with a studio intent: land on that studio's project
    // list — the Projects view filtered to the kind, with
    // its create row on top.
    if (result == 'studio:video' ||
        result == 'studio:photo' ||
        result == 'studio:audio') {
      setState(() {
        _shellTab = 1;
        _projectsKindFilter = result!.substring('studio:'.length);
      });
    }
  }

  Future<void> _confirmDelete(Project project) async {
    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: Text('Delete "${project.name}"?'),
          content: const Text(
            'This removes the project from this device. '
            'The source media file itself is not deleted.',
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              style: TextButton.styleFrom(
                foregroundColor: VydraColors.error,
              ),
              child: const Text('Delete'),
            ),
          ],
        );
      },
    );
    if (confirmed != true) return;
    await _store.delete(project.id);
    await _reload();
    if (!mounted) return;
    _showSnack(context, 'Project deleted');
  }

  @override
  Widget build(BuildContext context) {
    // Vydra Pass (M5): when the trial has ended without a Pass
    // (or a tamper verdict has landed), the app is blocked on
    // this device — the block screen replaces the home screen.
    // Projects and media are never touched by the block.
    return ListenableBuilder(
      listenable: PremiumController.instance,
      builder: (BuildContext context, Widget? _) {
        final PremiumController pc = PremiumController.instance;
        if (pc.loaded && pc.statusNow().isBlocked) {
          return BlockedScreen(tamper: pc.statusNow().tamper);
        }
        return _buildShell(context);
      },
    );
  }

  /// The app shell (Premium Feel round, Sheroz's Home
  /// reference): a floating glass nav pill — Home / Projects /
  /// Premium / Profile — under the active view, with the
  /// branded splash over everything at cold start.
  Widget _buildShell(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
          ),
        ),
        child: Stack(
          children: <Widget>[
            SafeArea(
              child: Column(
                children: <Widget>[
                  Expanded(
                    child: AnimatedSwitcher(
                      duration: const Duration(milliseconds: 220),
                      switchInCurve: Curves.easeOutCubic,
                      switchOutCurve: Curves.easeInCubic,
                      child: KeyedSubtree(
                        key: ValueKey<int>(_shellTab),
                        child: switch (_shellTab) {
                          1 => _buildProjectsView(),
                          2 => _buildPremiumView(),
                          3 => _buildProfileView(),
                          _ => _buildHomeView(),
                        },
                      ),
                    ),
                  ),
                  _buildNavPill(),
                ],
              ),
            ),
            if (_splashVisible) _buildSplash(),
          ],
        ),
      ),
    );
  }

  /// The branded launch splash: black, the chrome emblem and
  /// wordmark resolving in. Fast by design — it fades at ~1s
  /// whether or not loading has finished (the shell is live
  /// underneath either way).
  Widget _buildSplash() {
    return Positioned.fill(
      child: AnimatedOpacity(
        opacity: _splashFading ? 0.0 : 1.0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        onEnd: () {
          if (mounted && _splashFading) {
            setState(() => _splashVisible = false);
          }
        },
        child: Container(
          color: const Color(0xFF050505),
          child: Center(
            child: TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.0, end: 1.0),
              duration: const Duration(milliseconds: 650),
              curve: Curves.easeOutCubic,
              builder: (BuildContext context, double t, Widget? child) {
                return Opacity(
                  opacity: t,
                  child: Transform.scale(
                    scale: 0.92 + 0.08 * t,
                    child: child,
                  ),
                );
              },
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  VydraIconArt(size: 88),
                  SizedBox(height: 16),
                  VydraWordmark(fontSize: 38),
                  SizedBox(height: 6),
                  Text(
                    'Edit • Create • Inspire',
                    style: TextStyle(
                      fontSize: 12,
                      letterSpacing: 1.6,
                      color: VydraColors.textSecondary,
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

  /// The floating glass nav pill (Home reference): four tabs,
  /// the selected one on a soft light pill with its family hue.
  Widget _buildNavPill() {
    Widget item(int tab, IconData icon, String label, Color hue) {
      final bool selected = _shellTab == tab;
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (_shellTab != tab) {
              VydraHaptics.tap();
              setState(() {
                _shellTab = tab;
                // A direct tap on Projects means the full
                // list — the studio filter is the switcher's
                // landing state, not a sticky preference.
                if (tab == 1) _projectsKindFilter = null;
              });
            }
          },
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7),
            decoration: BoxDecoration(
              color: selected
                  ? VydraColors.glassSelected
                  : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  icon,
                  size: 20,
                  color: selected ? hue : VydraColors.textSecondary,
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: selected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: selected
                        ? VydraColors.textPrimary
                        : VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(999),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
            decoration: BoxDecoration(
              gradient: VydraColors.glassSheen,
              color: VydraColors.glassSurface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: VydraColors.border),
            ),
            child: Row(
              children: <Widget>[
                item(0, Icons.home_outlined, 'Home', VydraColors.silver),
                item(1, Icons.folder_outlined, 'Projects',
                    const Color(0xFF64B5F6)),
                item(2, Icons.workspace_premium_outlined, 'Premium',
                    const Color(0xFFD9BB8E)),
                item(3, Icons.person_outline, 'Profile',
                    const Color(0xFFB388FF)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// A big screen header in the serif display face (Home
  /// reference typography): used for the shell's view titles.
  Widget _viewHeader(String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 10),
      child: Text(
        title,
        style: const TextStyle(
          fontFamily: 'Playfair Display',
          fontSize: 26,
          fontWeight: FontWeight.w700,
          color: VydraColors.textPrimary,
        ),
      ),
    );
  }

  /// HOME: brand header, the three studio cards, and the
  /// recent projects (Sheroz's Home reference layout).
  Widget _buildHomeView() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final List<Project> recent = _projects.take(3).toList();
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      children: <Widget>[
        Row(
          children: <Widget>[
            const VydraIconArt(size: 36),
            const SizedBox(width: 8),
            // The wordmark column flexes (layout rescue): at
            // 360dp the old fixed row — icon 42 + wordmark +
            // pill + gear — overflowed right by 37px. The
            // pill and gear now keep their size; the brand
            // text truncates instead.
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  VydraWordmark(fontSize: 22),
                  Text(
                    'Edit • Create • Inspire',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 9.5,
                      letterSpacing: 1.1,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            _buildPassPill(),
            const SizedBox(width: 6),
            _glassCircleButton(
              Icons.settings_outlined,
              () => setState(() => _shellTab = 3),
            ),
          ],
        ),
        const SizedBox(height: 18),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: _StudioCard(
                emblem: 'clapper',
                name: 'Video Editor',
                tagline: 'Trim • Cut • Enhance',
                onTap: () => _createProject('video'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: _StudioCard(
                emblem: 'photo',
                name: 'Photo Editor',
                tagline: 'Edit • Beautify • Design',
                onTap: () => _createProject('photo'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _StudioCard(
          emblem: 'audio',
          name: 'Audio Editor',
          tagline: 'Mix • Polish • Master',
          wide: true,
          onTap: () => _createProject('audio'),
        ),
        const SizedBox(height: 22),
        Row(
          children: <Widget>[
            const Icon(
              Icons.folder_outlined,
              size: 19,
              color: VydraColors.silver,
            ),
            const SizedBox(width: 8),
            const Text(
              'Your Projects',
              style: TextStyle(
                fontFamily: 'Playfair Display',
                fontSize: 20,
                fontWeight: FontWeight.w700,
                color: VydraColors.textPrimary,
              ),
            ),
            const Spacer(),
            if (_projects.isNotEmpty)
              TextButton(
                onPressed: () => setState(() => _shellTab = 1),
                child: const Text('See All'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        if (_projects.isEmpty)
          _buildNoProjects()
        else
          for (final Project project in recent)
            _ProjectCard(
              project: project,
              thumbPath: _thumbFor(project),
              onTap: () => _openProject(project),
              onRename: () => _renameProjectFromList(project),
              onDelete: () => _confirmDelete(project),
            ),
      ],
    );
  }

  /// The Pass pill in the Home header: crown + the live trial
  /// status in short form; tapping it opens the Premium tab.
  Widget _buildPassPill() {
    return ListenableBuilder(
      listenable: PremiumController.instance,
      builder: (BuildContext context, Widget? _) {
        final PremiumController pc = PremiumController.instance;
        String label = 'Vydra Pass';
        if (pc.loaded) {
          final PremiumStatus st = pc.statusNow();
          label = switch (st.kind) {
            PremiumKind.premium => 'Vydra Pass',
            PremiumKind.trial => 'Trial · ${st.daysLeft ?? 0}d left',
            PremiumKind.blocked => st.tamper ? 'Vydra Pass' : 'Get Pass',
          };
        }
        return GestureDetector(
          onTap: () => setState(() => _shellTab = 2),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
            decoration: BoxDecoration(
              gradient: VydraColors.glassSheen,
              color: VydraColors.glassSurface,
              borderRadius: BorderRadius.circular(999),
              border: Border.all(color: VydraColors.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                const Icon(
                  Icons.workspace_premium,
                  size: 13,
                  color: Color(0xFFD9BB8E),
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(width: 2),
                const Icon(
                  Icons.chevron_right,
                  size: 12,
                  color: VydraColors.textSecondary,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// A small round glass button (the header gear).
  Widget _glassCircleButton(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 34,
        height: 34,
        decoration: BoxDecoration(
          gradient: VydraColors.glassSheen,
          color: VydraColors.glassSurface,
          shape: BoxShape.circle,
          border: Border.all(color: VydraColors.border),
        ),
        child: Icon(icon, size: 17, color: VydraColors.textPrimary),
      ),
    );
  }

  /// The Home empty state: chrome clapper hero + plain words.
  Widget _buildNoProjects() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 26, horizontal: 12),
      child: Column(
        children: <Widget>[
          const ChromeEmblem(kind: 'clapper', size: 92),
          const SizedBox(height: 16),
          const Text(
            'No projects yet',
            style: TextStyle(
              fontSize: 19,
              fontWeight: FontWeight.w600,
              color: VydraColors.textPrimary,
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Your edits will live here. Start one above and cut '
            'it by hand — or tell your AI what to make.',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: VydraColors.textSecondary,
            ),
          ),
        ],
      ),
    );
  }

  /// PROJECTS: the full list, with the create row on top.
  /// When the studio switcher landed here with a kind
  /// filter, the list shows only that studio's projects
  /// under a clearable gold chip.
  Widget _buildProjectsView() {
    final String? filter = _projectsKindFilter;
    final List<Project> shown = filter == null
        ? _projects
        : _projects
            .where((Project p) => p.kind == filter)
            .toList();
    final String filterLabel = switch (filter) {
      'photo' => 'Photo projects',
      'audio' => 'Audio projects',
      'video' => 'Video projects',
      _ => '',
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _viewHeader('Projects'),
        if (filter != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Row(
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  decoration: BoxDecoration(
                    color: VydraColors.accentSoft,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: VydraColors.silver),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        filterLabel,
                        style: const TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: VydraColors.silver,
                        ),
                      ),
                      const SizedBox(width: 6),
                      GestureDetector(
                        onTap: () =>
                            setState(() => _projectsKindFilter = null),
                        child: const Icon(
                          Icons.close,
                          size: 13,
                          color: VydraColors.silver,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
                  children: <Widget>[
                    _buildCreateOptions(),
                    const SizedBox(height: 18),
                    if (_projects.isEmpty)
                      _buildNoProjects()
                    else if (shown.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 24),
                        child: Text(
                          'No $filterLabel yet — create one above.',
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 13,
                            color: VydraColors.textSecondary,
                          ),
                        ),
                      )
                    else
                      for (final Project project in shown)
                        _ProjectCard(
                          project: project,
                          thumbPath: _thumbFor(project),
                          onTap: () => _openProject(project),
                          onRename: () =>
                              _renameProjectFromList(project),
                          onDelete: () => _confirmDelete(project),
                        ),
                  ],
                ),
        ),
      ],
    );
  }

  /// PREMIUM: the real Premium body (trial status, unlocks,
  /// plans, card redeem) inside the shell.
  Widget _buildPremiumView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _viewHeader('Premium'),
        const Expanded(
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: PremiumBody(),
          ),
        ),
      ],
    );
  }

  /// PROFILE: real app info only — version, the projects on
  /// this device, the live Pass status, and the touch-feedback
  /// setting. Nothing decorative pretending to be data.
  Widget _buildProfileView() {
    final int videos =
        _projects.where((Project p) => !p.isPhoto && !p.isAudio).length;
    final int photos = _projects.where((Project p) => p.isPhoto).length;
    final int audios = _projects.where((Project p) => p.isAudio).length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        _viewHeader('Profile'),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            children: <Widget>[
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  gradient: VydraColors.glassSheen,
                  color: VydraColors.glassSurface,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Row(
                  children: <Widget>[
                    VydraIconArt(size: 46),
                    SizedBox(width: 12),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        VydraWordmark(fontSize: 22),
                        Text(
                          'Version $kVydraVersionLabel',
                          style: TextStyle(
                            fontSize: 12,
                            color: VydraColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              _profileRow(
                Icons.folder_outlined,
                'Projects on this device',
                '${_projects.length} — $videos video · $photos photo · $audios audio',
              ),
              ListenableBuilder(
                listenable: PremiumController.instance,
                builder: (BuildContext context, Widget? _) {
                  final PremiumController pc =
                      PremiumController.instance;
                  return _profileRow(
                    Icons.workspace_premium_outlined,
                    'Vydra Pass',
                    pc.loaded
                        ? pc.statusNow().statusLine
                        : 'Checking…',
                  );
                },
              ),
              ListenableBuilder(
                listenable: AppSettings.instance,
                builder: (BuildContext context, Widget? _) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: VydraColors.border),
                    ),
                    child: SwitchListTile(
                      title: const Text(
                        'Touch feedback',
                        style: TextStyle(
                          fontSize: 14,
                          color: VydraColors.textPrimary,
                        ),
                      ),
                      subtitle: const Text(
                        'A small vibration on key actions — '
                        'tapping tools, splitting, applying, '
                        'exporting.',
                        style: TextStyle(
                          fontSize: 12,
                          color: VydraColors.textSecondary,
                        ),
                      ),
                      value: AppSettings.instance.hapticsOn,
                      onChanged: (bool v) =>
                          AppSettings.instance.setHapticsOn(v),
                    ),
                  );
                },
              ),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: VydraColors.surfaceFrosted,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Text(
                  'Vydra is a video, photo and audio editor that '
                  'respects your work: projects and media stay on '
                  'this device, the manual tools are free, and '
                  'Vydra Pass unlocks the AI door and the pro '
                  'audio tools. You can also connect your own AI '
                  'and let it drive the edit.',
                  style: TextStyle(
                    fontSize: 13,
                    height: 1.45,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _profileRow(IconData icon, String title, String value) {
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: VydraColors.surfaceFrosted,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: VydraColors.border),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 19, color: VydraColors.silver),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

}

/// One studio entry on Home (Premium Feel round, Sheroz's
/// reference): a glossy glass card with crafted chrome emblem
/// art, the studio's name and tagline, and a circular arrow
/// button. Square by default; [wide] makes the horizontal
/// variant (Audio Editor, under the two squares).
class _StudioCard extends StatelessWidget {
  const _StudioCard({
    required this.emblem,
    required this.name,
    required this.tagline,
    required this.onTap,
    this.wide = false,
  });

  final String emblem;
  final String name;
  final String tagline;
  final VoidCallback onTap;
  final bool wide;

  Widget _arrowButton() {
    return Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        gradient: VydraColors.glassSheen,
        color: VydraColors.glassSurface,
        shape: BoxShape.circle,
        border: Border.all(color: VydraColors.border),
      ),
      child: const Icon(
        Icons.arrow_forward,
        size: 16,
        color: VydraColors.silver,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Widget card = Container(
      decoration: BoxDecoration(
        gradient: VydraColors.glassSheen,
        color: VydraColors.glassSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: VydraColors.border),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: onTap,
          child: wide
              ? Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 18,
                    vertical: 14,
                  ),
                  child: Row(
                    children: <Widget>[
                      ChromeEmblem(kind: emblem, size: 58),
                      const SizedBox(width: 16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              name,
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w700,
                                color: VydraColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              tagline,
                              style: const TextStyle(
                                fontSize: 12,
                                color: VydraColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      _arrowButton(),
                    ],
                  ),
                )
              : LayoutBuilder(
                  builder:
                      (BuildContext context, BoxConstraints constraints) {
                    // Layout rescue: the emblem scales with
                    // the card's width and the whole column
                    // sits in a scale-down FittedBox, so the
                    // card's content can never overflow its
                    // AspectRatio height (it did by 27px at
                    // 360dp with the fixed 66px emblem).
                    final double emblemSize =
                        (constraints.maxWidth * 0.34).clamp(44.0, 58.0);
                    return Padding(
                      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            ChromeEmblem(kind: emblem, size: emblemSize),
                            const SizedBox(height: 8),
                            Text(
                              name,
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                                color: VydraColors.textPrimary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              tagline,
                              textAlign: TextAlign.center,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 11,
                                color: VydraColors.textSecondary,
                              ),
                            ),
                            const SizedBox(height: 8),
                            _arrowButton(),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
    return _Pressable(
      child: wide ? card : AspectRatio(aspectRatio: 0.92, child: card),
    );
  }
}

/// One of the two big square creation entries on Home: a large icon
/// over a label on a sheened raised surface. Square via [AspectRatio].
class _CreateOptionCard extends StatelessWidget {
  const _CreateOptionCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.emblem,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  /// When set, crafted chrome emblem art replaces the icon
  /// (Premium Feel round).
  final String? emblem;

  @override
  Widget build(BuildContext context) {
    return AspectRatio(
      aspectRatio: 1,
      child: Container(
        decoration: BoxDecoration(
          gradient: VydraColors.surfaceSheen,
          borderRadius: VydraRadii.cardRadius,
          border: Border.all(color: VydraColors.border),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: VydraRadii.cardRadius,
          child: InkWell(
            borderRadius: VydraRadii.cardRadius,
            onTap: onTap,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                if (emblem != null)
                  ChromeEmblem(kind: emblem!, size: 46)
                else
                  Icon(icon, size: 44, color: VydraColors.silver),
                const SizedBox(height: 12),
                Text(
                  label,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.silver,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Name prompt for a new project. Returns the chosen name, or null when
/// cancelled. Blank input falls back to "Untitled project".
class _NameProjectDialog extends StatefulWidget {
  const _NameProjectDialog();

  @override
  State<_NameProjectDialog> createState() => _NameProjectDialogState();
}

class _NameProjectDialogState extends State<_NameProjectDialog> {
  final TextEditingController _controller =
      TextEditingController(text: 'Untitled project');

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final String text = _controller.text.trim();
    Navigator.of(context).pop(text.isEmpty ? 'Untitled project' : text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New project'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: const InputDecoration(
          labelText: 'Project name',
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        SilverFilledButton(
          onPressed: _submit,
          child: const Text('Create'),
        ),
      ],
    );
  }
}

/// Content prompt for a text overlay: returns the entered text,
/// or null when cancelled. Blank input is returned as-is; the
/// caller decides what blank means (add: ignore; edit: delete).
class _TextContentDialog extends StatefulWidget {
  const _TextContentDialog({
    required this.title,
    this.initial = '',
    this.label = 'Text',
    this.hint = 'What should it say?',
  });

  final String title;
  final String initial;
  final String label;
  final String? hint;

  @override
  State<_TextContentDialog> createState() => _TextContentDialogState();
}

class _TextContentDialogState extends State<_TextContentDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    Navigator.of(context).pop(_controller.text);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
        decoration: InputDecoration(
          labelText: widget.label,
          hintText: widget.hint,
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        SilverFilledButton(
          onPressed: _submit,
          child: const Text('Done'),
        ),
      ],
    );
  }
}

/// One saved project row (Premium Feel round, Sheroz's Home
/// reference): a real thumbnail, the name, date and kind, a
/// circular play button, and a 3-dot menu (Open / Rename /
/// Delete). Long-press also deletes, as before.
class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.project,
    required this.thumbPath,
    required this.onTap,
    required this.onRename,
    required this.onDelete,
  });

  final Project project;
  final String? thumbPath;
  final VoidCallback onTap;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final String kindLine = project.isPhoto
        ? 'Photo'
        : project.isAudio
            ? 'Audio'
            : project.sourceVideoPath != null
                ? 'Video · Imported'
                : 'Video';
    final Widget thumb = thumbPath != null
        ? Image.file(
            File(thumbPath!),
            width: 92,
            height: 66,
            fit: BoxFit.cover,
            errorBuilder: (BuildContext context, Object error,
                StackTrace? stack) {
              return _thumbPlaceholder();
            },
          )
        : _thumbPlaceholder();
    return _Pressable(
      scale: 0.98,
      child: Container(
        margin: const EdgeInsets.only(bottom: 12),
        decoration: BoxDecoration(
          gradient: VydraColors.glassSheen,
          color: VydraColors.glassSurface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: VydraColors.border),
        ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          child: InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: onTap,
            onLongPress: onDelete,
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Row(
                children: <Widget>[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: SizedBox(width: 92, height: 66, child: thumb),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          project.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: VydraColors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Row(
                          children: <Widget>[
                            const Icon(
                              Icons.calendar_today_outlined,
                              size: 11,
                              color: VydraColors.textTertiary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              _formatDate(project.createdAt),
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: VydraColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Row(
                          children: <Widget>[
                            Icon(
                              project.isPhoto
                                  ? Icons.image_outlined
                                  : project.isAudio
                                      ? Icons.audiotrack
                                      : Icons.movie_outlined,
                              size: 11,
                              color: VydraColors.textTertiary,
                            ),
                            const SizedBox(width: 5),
                            Text(
                              kindLine,
                              style: const TextStyle(
                                fontSize: 11.5,
                                color: VydraColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  GestureDetector(
                    onTap: onTap,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        gradient: VydraColors.glassSheen,
                        color: VydraColors.glassSurface,
                        shape: BoxShape.circle,
                        border: Border.all(color: VydraColors.border),
                      ),
                      child: const Icon(
                        Icons.play_arrow,
                        size: 20,
                        color: VydraColors.silver,
                      ),
                    ),
                  ),
                  PopupMenuButton<String>(
                    icon: const Icon(
                      Icons.more_vert,
                      size: 20,
                      color: VydraColors.textSecondary,
                    ),
                    color: VydraColors.surfaceRaised,
                    onSelected: (String value) {
                      if (value == 'open') onTap();
                      if (value == 'rename') onRename();
                      if (value == 'delete') onDelete();
                    },
                    itemBuilder: (BuildContext context) =>
                        <PopupMenuEntry<String>>[
                      const PopupMenuItem<String>(
                        value: 'open',
                        child: Text('Open'),
                      ),
                      const PopupMenuItem<String>(
                        value: 'rename',
                        child: Text('Rename'),
                      ),
                      const PopupMenuItem<String>(
                        value: 'delete',
                        child: Text('Delete'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _thumbPlaceholder() {
    return Container(
      width: 92,
      height: 66,
      color: VydraColors.surfaceFrosted,
      child: Center(
        child: ChromeEmblem(
          kind: project.isPhoto
              ? 'photo'
              : project.isAudio
                  ? 'audio'
                  : 'clapper',
          size: 40,
        ),
      ),
    );
  }
}


/// One extra track's preview player (an overlay video track or
/// an extra audio track): the controller currently loaded for
/// the track, which entry of the track it belongs to, and
/// whether a load is in flight. The editor's sync logic (see
/// _EditorScreenState's _syncTrackPlayer) drives it from the
/// main transport.
/// One message in the Connect AI chat (Phase 8 revised).
/// [planJson] carries a plan extracted SILENTLY from the AI's
/// reply — the chat UI shows only the plain words plus an
/// "Apply this edit" button, never the JSON itself.
class _AiChatEntry {
  const _AiChatEntry({
    required this.fromUser,
    required this.text,
    this.planJson,
    this.isError = false,
  });

  final bool fromUser;
  final String text;
  final String? planJson;
  final bool isError;
}

class _TrackPlayer {
  VideoPlayerController? controller;

  /// Index into the track's entry list of the loaded entry, or -1
  /// when nothing is loaded / no entry is under the playhead.
  int activeIndex = -1;

  bool loading = false;
}

/// The editor shell: the six MODULES.md tabs in a floating glass
/// pill bar (the six-tab layout the user kept through the M2 slice 2
/// pill-bar detour, restyled as floating glass in the reference-look
/// pass). The center is the stage — project header, preview, open
/// space — and the tools live in ONE floating glass strip above the
/// tab bar, showing the selected tab's tools (CapCut-style; no tool
/// lists in the center). The Export & License tab adds its export
/// card to the stage. Leaving the editor is the platform back
/// button, back to the project list.
/// One timeline lane's build spec (see _EditorScreenState's
/// timeline builder): its header chip label, height,
/// mute-dimming flag, the track widget itself, and its tap /
/// long-press handlers. [muteControl] marks an AUDIO lane: its
/// header chip carries a speaker glyph (live / muted) and
/// [onHeaderTap] toggles that lane's own mute — there is no
/// global mute button anymore.
typedef _LaneSpec = ({
  String label,
  double height,
  bool muted,
  bool muteControl,
  Widget track,
  void Function(double fraction) onTap,
  void Function(double fraction) onTapUp,
  VoidCallback? onLongPress,
  VoidCallback? onHeaderTap
});

class EditorScreen extends StatefulWidget {
  const EditorScreen({
    super.key,
    required this.store,
    required this.project,
  });

  final ProjectStore store;
  final Project project;

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  /// Selected bottom-navigation tab: an index into [kEditorTabs]
  /// (0 = Edit … 5 = Export & License).
  int _tab = 0;

  /// Whether the trim sliders are expanded above the Edit tools dock.
  bool _trimOpen = false;

  /// Whether the speed panel is expanded above the Edit tools
  /// dock (the Speed tile's rate chips for one V1 clip).
  bool _speedOpen = false;

  /// Whether the text panel is expanded above the Edit tools
  /// dock (add / edit controls for the text overlays).
  bool _textOpen = false;

  /// The project's text overlays, mirrored from the project on
  /// load and persisted back on every change. Windows are on the
  /// EDIT clock; the stage draws the ones containing the
  /// playhead, and the export burns them into the file.
  List<TextItem> _texts = <TextItem>[];

  /// The text overlay selected on the stage (or just added), by
  /// id — the text panel edits this one. Null when none.
  String? _selectedTextId;

  /// The project's colour grade, mirrored from the project on
  /// load and persisted back on every change (M3, Color & Image
  /// tab). All-neutral means no grade anywhere: no LUT in the
  /// export, no graded still on the stage.
  GradeSettings _grade = const GradeSettings();

  /// Whether the Adjust panel (the grade sliders) is expanded
  /// above the Color & Image tools dock.
  bool _gradeOpen = false;

  /// The panel the user expanded with the panel shell's
  /// chevron, by slot id (panel layout round): the slot and
  /// the stage split the shared space by flex ratio, so an
  /// expanded panel takes ~75% and the stage keeps ~25% —
  /// and the split can never overflow, whatever the screen.
  String? _expandedPanelId;

  /// The Adjust panel group the panel last opened at (a Color
  /// tile can focus the panel on one group: 'light', 'color',
  /// 'tools' for Color Tools, 'effects' for Clarity & Sharpen,
  /// 'geometry' for Perspective). Each group header carries the
  /// matching key; opening with a focus scrolls it into view.
  String _gradeFocus = 'light';
  final Map<String, GlobalKey> _gradeGroupKeys = <String, GlobalKey>{
    'light': GlobalKey(),
    'color': GlobalKey(),
    'tools': GlobalKey(),
    'effects': GlobalKey(),
    'geometry': GlobalKey(),
  };

  /// The HSL band / tone-curve channel the Color Tools group is
  /// currently editing (indices into kHslBandNames /
  /// kCurveChannelNames).
  int _hslBand = 0;
  int _curveChannel = 0;

  /// The Color & Image sub-panel currently open above the strip
  /// besides Adjust: 'mask', 'scopes', 'motion', 'stabilize' or
  /// 'continuity'; null when none. One panel at a time, like the
  /// Edit tab's panels.
  String? _colorPanel;

  /// The project's mask-blur region, mirrored from the project
  /// on load and persisted back on every change; null = none.
  MaskBlurRegion? _maskBlur;

  /// Mask draw mode: while on, dragging on the stage sets the
  /// mask region (the drag's rectangle, in frame fractions).
  bool _maskDrawMode = false;

  /// The drag start, in frame fractions, while a mask drag is
  /// in flight on the stage.
  Offset? _maskDragStart;

  /// The playhead frame's colour scopes (Color Scopes panel),
  /// with their refresh state — throttled like the graded still.
  ScopesData? _scopes;
  String? _scopesKey;
  Timer? _scopesTimer;
  bool _scopesBusy = false;

  /// Whether the current scopes payload was read from the
  /// graded frame (post-grade) rather than the raw frame —
  /// the panel labels the reading with it (audit F9).
  bool _scopesGraded = false;

  /// The Motion Blur panel's shutter amount (0..100): how wide
  /// a window of neighbouring frames the pre-render blends.
  int _motionShutter = 50;

  /// Pre-render state (Motion Blur / LockSteady panels): true
  /// while a native pre-render runs, with its progress.
  bool _preRendering = false;
  double? _preRenderProgress;
  StreamSubscription<Map<Object?, Object?>>? _preRenderSub;

  /// Effects & Tracking tab state (Phase C): the open sub-panel
  /// ('follow', 'track', 'overlays', 'animation', 'cutout',
  /// 'particles', 'chroma', 'split'), the project's FX lists
  /// mirrored from the project on load, and the panels' working
  /// selections. Every tool on the tab is real; the panels edit
  /// the model and persist through the _persistFx* methods.
  String? _fxPanel;
  List<ImageOverlay> _imageOverlays = <ImageOverlay>[];
  List<ParticleLayer> _particles = <ParticleLayer>[];
  SplitScreenSpec? _splitScreen;
  List<TrackedPoint> _trackedPoints = <TrackedPoint>[];

  /// The image overlay the Overlays panel edits, by id.
  String? _selectedImageOverlayId;

  /// The particle layer the Particles panel edits, by id.
  String? _selectedParticleId;

  /// The Animation panel's target: 'text:<id>' or 'image:<id>'.
  String? _animTargetKey;

  /// The Chroma Key panel's target: 'video:<track>:<index>' for
  /// a video-track entry or 'image:<id>' for an image overlay.
  String? _chromaTargetKey;

  /// The keyed-still preview for the Chroma panel (Android's CPU
  /// still pipeline): the last rendered still's path and its
  /// refresh state.
  String? _keyedStillPath;
  bool _keyedStillBusy = false;

  /// The Auto Follow panel's aspect choice: '9:16', '1:1' or
  /// '16:9' (initialised from the export preset on load).
  String _followAspect = '9:16';

  /// The Cutout panel's mode ('subject' / 'background') and the
  /// subject mode's background colour.
  String _cutoutMode = 'subject';
  int _cutoutColor = 0xFF000000;

  /// Point-track mode: while true, the next tap on the stage is
  /// the point to track on the target clip (the 3D Track
  /// panel's flow). Also the tracking run's busy flag.
  bool _trackTapMode = false;
  bool _tracking = false;
  double? _trackProgress;
  StreamSubscription<Map<Object?, Object?>>? _trackSub;

  /// Smart Continuity state: true while the clips are being
  /// analysed; the last run's per-clip correction summary lines
  /// for the panel's list.
  bool _continuityBusy = false;
  List<String> _continuitySummary = <String>[];

  /// The graded still currently laid over the stage while the
  /// Color tab is active: the playhead frame (or the photo
  /// itself) run through the grade LUT natively. Null while no
  /// still is ready for the current playhead + grade.
  String? _gradedStillPath;

  /// The identity the graded still was produced for
  /// (source | position | grade signature); a refresh only
  /// replaces the still when its own key is still current.
  String? _gradedStillKey;

  /// Throttle for graded-still refreshes: slider drags and
  /// playback ticks schedule through here, and a refresh runs at
  /// most once per timer window (~150 ms).
  Timer? _gradeStillTimer;

  /// True while a graded-still refresh is in flight, so ticks
  /// don't pile native calls up behind it.
  bool _gradeStillBusy = false;

  /// Looks strip state: the ungraded source frame the thumbnails
  /// were rendered from, and look id -> thumbnail path. A new
  /// source (playhead moved to another frame) regenerates them.
  String? _lookSource;
  final Map<String, String> _lookThumbs = <String, String>{};
  bool _looksBusy = false;
  int _looksGen = 0;

  /// True while Auto Grade is analysing the playhead frame.
  bool _autoGrading = false;

  /// Graded filmstrip thumbnails: source frame path + grade
  /// signature → graded copy path, filled in batches through
  /// the same native LUT call as the stage still.
  final Map<String, String> _gradedFramePaths = <String, String>{};

  /// Frame paths whose graded copies are currently being made,
  /// keyed like [_gradedFramePaths], so a rebuild doesn't
  /// re-ask for the same batch.
  final Set<String> _gradedFrameLoading = <String>{};

  /// Undo/redo history: JSON snapshots of the project taken
  /// BEFORE each mutating edit (see [_pushHistory]). Undo
  /// restores the newest snapshot and moves the current state
  /// onto the redo stack; redo mirrors it. Capped at
  /// [_historyCap] entries; a fresh edit clears the redo stack.
  final List<String> _undoStack = <String>[];
  final List<String> _redoStack = <String>[];
  static const int _historyCap = 50;

  /// True while a snapshot restore is running, so the
  /// restore's own writes never push new history.
  bool _restoringHistory = false;

  /// The rates the Speed panel offers, slowest to fastest.
  static const List<double> _speedRates = <double>[
    0.25, 0.5, 0.75, 1.0, 1.5, 2.0, 4.0,
  ];

  /// The fixed frames of the platform export presets, by
  /// [Project.exportPreset] id. 'source' (and any unknown id)
  /// has no entry: the export keeps the first clip's own frame.
  static const Map<String, ({int width, int height})> _presetFrames =
      <String, ({int width, int height})>{
    'reels': (width: 1080, height: 1920),
    'youtube': (width: 1920, height: 1080),
    'square': (width: 1080, height: 1080),
  };
  final ImagePicker _picker = ImagePicker();
  final MobileVideoExporter _exporter = MobileVideoExporter();
  VideoPlayerController? _controller;
  bool _videoReady = false;
  bool _videoMissing = false;
  bool _importing = false;

  /// The V1 timeline — THE cut model since the multi-clip round.
  /// An ordered list of clips, each a kept range of its OWN source
  /// file, played back to back; the export is their concatenation.
  /// Empty until a source video has loaded — and empty again when
  /// the user deletes the last clip, which returns the project to
  /// the fresh no-video state. One clip is the old trim case; two
  /// or more is what used to be "parts mode" (split + delete on the
  /// timeline) — except clips may now come from different files,
  /// and there are no gaps: deleted material simply is not a clip.
  List<EditClip> _clips = <EditClip>[];

  /// Index into [_clips] of the clip the preview controller is
  /// currently showing. Playback swaps controllers at clip joins.
  int _currentClipIndex = 0;

  /// The source path the preview controller was loaded from (the
  /// current clip's source, or the exported file while previewing
  /// an export). Lets resets tell whether a reload is needed.
  String? _loadedSourcePath;

  /// True while a clip-boundary controller swap is in flight, so
  /// playback ticks from the outgoing controller don't double-act.
  bool _swappingClip = false;

  /// Index into [_clips] of the clip selected on the timeline, or
  /// null. The timeline's action row (Delete clip / Cancel) and
  /// the trim sliders (which bind to the selected clip) key off
  /// this.
  int? _selectedClip;

  /// The selected extra-track entry, when the selection is on an
  /// extra track rather than V1: which kind (video: true = an
  /// overlay track, false = an extra-audio track), which track
  /// of that kind (0 = V2/A2, 1 = V3/A3, …), and the entry's
  /// index in that track's clip list.
  ({bool video, int track, int index})? _selectedOverlay;

  /// The A1 audio-segment selection: (clip index, segment index
  /// into the clip's resolvedAudioSegs). A1 is a first-class
  /// AUDIO lane — selecting here targets the clip's SOUND only:
  /// split/delete/mute act on the audio segment, never the
  /// picture. Distinct from [_selectedClip] (the V1 part) and
  /// [_selectedOverlay] (extra-track entries); selecting any
  /// one clears the others. Always read it through
  /// [_validA1Sel] — edits can stale the indices.
  ({int clip, int seg})? _a1Sel;

  /// [_a1Sel], validated against the current clips and their
  /// segmentations; null when stale or unset.
  ({int clip, int seg})? get _validA1Sel {
    final ({int clip, int seg})? sel = _a1Sel;
    if (sel == null) return null;
    if (sel.clip < 0 || sel.clip >= _clips.length) return null;
    if (sel.seg < 0 ||
        sel.seg >= _clips[sel.clip].resolvedAudioSegs().length) {
      return null;
    }
    return sel;
  }

  /// Probed source durations (path → milliseconds) and frame sizes
  /// for every source the editor has loaded or probed this
  /// session. Trim clamping and Reset need a clip's FULL source
  /// duration, which the clips model deliberately does not store;
  /// probing a file once per session is cheap.
  final Map<String, int> _sourceDurations = <String, int>{};
  final Map<String, Size> _sourceSizes = <String, Size>{};

  /// The extra tracks, mirrored from the project on load and
  /// persisted back on every change: one clip list per track.
  /// Video tracks stack above V1 (index 0 is V2, index 1 is V3,
  /// …), audio tracks below A1 (index 0 is A2, …). Tracks are
  /// repeatable — added from the + chip in the lane-header
  /// column, removed by long-pressing their lane header while
  /// empty.
  List<List<OverlayClip>> _vTracks = <List<OverlayClip>>[];
  List<List<OverlayClip>> _aTracks = <List<OverlayClip>>[];

  /// Per-track mute for the extra AUDIO tracks, parallel to
  /// [_aTracks] (index 0 is A2's mute, …), mirrored from the
  /// project on load and persisted back on every change: a
  /// muted track is silent in the preview and left out of
  /// exports. A1's mute is the project's own [Project.muted]
  /// (A1 is V1's audio); the video tracks have no mute —
  /// overlay clips carry no audio in the preview or in exports.
  List<bool> _aTrackMuted = <bool>[];

  /// Extra audio track [track]'s mute flag, tolerating a short
  /// list (a project saved before per-track mute, or a list not
  /// yet fitted to the track count): missing means live.
  bool _aTrackMutedAt(int track) =>
      track >= 0 && track < _aTrackMuted.length && _aTrackMuted[track];

  /// One preview player per extra track, kept parallel to the
  /// track lists: each follows the main transport (play/pause
  /// edges, seek jumps, clip windows) so a video track shows as
  /// a picture-in-picture inset and an audio track's sound plays
  /// under the edit. None is drift-corrected — a long
  /// uninterrupted play can wander slightly; a pause or seek
  /// re-aligns it.
  List<_TrackPlayer> _vPlayers = <_TrackPlayer>[];
  List<_TrackPlayer> _aPlayers = <_TrackPlayer>[];

  /// Caps on the extra tracks: at most this many added video
  /// tracks (V2…V5) and this many added audio tracks (A2…A5).
  /// When a cap is reached the add-track menu says so instead of
  /// silently doing nothing.
  static const int _maxExtraVideoTracks = 4;
  static const int _maxExtraAudioTracks = 4;

  /// Whether the V1 lane is showing its frame-by-frame filmstrip
  /// (session-only; the metallic/colour choice persists on the
  /// project as [Project.filmstripColor]).
  bool _filmstripOpen = false;

  /// Extracted filmstrip frames, keyed by
  /// 'sourcePath|startMs|endMs|count': the frame JPEG paths in
  /// order, nulls where the engine could not grab a frame. A
  /// clip's entry appears only once its batch lands — until then
  /// the lane draws the neutral blocks, so nothing changes size
  /// while frames load.
  final Map<String, List<String?>> _filmstripFrames =
      <String, List<String?>>{};

  /// Filmstrip cache keys with a batch currently in flight, so a
  /// rebuild never asks twice for the same frames.
  final Set<String> _filmstripLoading = <String>{};

  /// The V1 lane's height while the filmstrip is open.
  static const double _filmstripLaneHeight = 48;

  /// Pixel height requested for extracted frames: twice the
  /// filmstrip lane height, so they stay sharp on dense screens.
  static const int _filmstripFrameHeightPx = 96;

  /// The metallic black-and-white matrix for filmstrip frames:
  /// the standard luminance weights with a slight contrast lift
  /// (×1.12 around mid-grey), which is what makes the grey read
  /// as polished chrome rather than flat grey.
  static const List<double> _metallicFrameMatrix = <double>[
    0.2381, 0.8010, 0.0809, 0.0, -15.3,
    0.2381, 0.8010, 0.0809, 0.0, -15.3,
    0.2381, 0.8010, 0.0809, 0.0, -15.3,
    0.0, 0.0, 0.0, 1.0, 0.0,
  ];

  /// The V1 lane's current height: taller while its filmstrip
  /// is open (and the edit, not an export, is on the timeline).
  double get _v1LaneHeight =>
      (_filmstripOpen && !_previewingExport)
          ? _filmstripLaneHeight
          : 34;

  /// Display label of the extra video track at [track] (V2, V3, …).
  String _videoTrackLabel(int track) => 'V${track + 2}';

  /// Display label of the extra audio track at [track] (A2, A3, …).
  String _audioTrackLabel(int track) => 'A${track + 2}';

  /// The shortest part a split may create, in milliseconds —
  /// 200, the long-stated spec (audit F6: the code had drifted
  /// to 250).
  static const int _minSegmentMs = 200;

  /// Export state for the Export tab's card.
  bool _exporting = false;
  double? _exportProgress;
  String? _exportedPath;
  int? _exportedSizeBytes;
  String? _exportError;

  /// Reverse render state (Speed & Reverse panel): true while
  /// the native reverse pass renders the panel's target clip,
  /// with the last progress fraction it reported.
  bool _reversing = false;
  double? _reverseProgress;
  StreamSubscription<Map<Object?, Object?>>? _reverseSub;

  /// True while the preview shows the exported file instead of the
  /// source clip.
  bool _previewingExport = false;

  StreamSubscription<Map<Object?, Object?>>? _progressSub;

  @override
  void initState() {
    super.initState();
    // Vydra Pass (M5): the editor re-reads the entitlement
    // state on its own route in — a second, independent load,
    // per the shield's scattered-verification design.
    PremiumController.instance.load();
    _timelinePps = widget.project.timelineZoom;
    _photoDoc = widget.project.photoDoc;
    _prepareAndLoad();
    _loadJobs();
    _loadAiConnection();
    // Simple Door (Phase 8): a vydra://plan link that launched
    // the app is waiting in the plugin's stash — take it once
    // the first frame is up; links that arrive while this
    // editor is open nudge through the handler instead. Either
    // way the link loads in AI Studio's plan preview.
    MobileVideoPublisher().setPlanLinkHandler(() {
      if (mounted) _takePendingPlanLink();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _takePendingPlanLink();
    });
  }

  /// The app's own media directory, <app documents>/media.
  /// Every imported file is COPIED here and the project stores
  /// the copy's path: a raw picker path (the picker's cache, or
  /// another app's storage) can be cleaned up or revoked at any
  /// time, which used to strand projects on the "file not found"
  /// screen even though the user never deleted anything.
  Future<Directory> _mediaDir() async {
    final Directory docs = await getApplicationDocumentsDirectory();
    final Directory dir = Directory('${docs.path}/media');
    await dir.create(recursive: true);
    return dir;
  }

  /// Copies [sourcePath] into the media directory under a stable
  /// per-project name (project id + a unique stamp + the original
  /// extension) and returns the copy's path. A file already in
  /// the media directory, a missing file, and any copy failure
  /// all return the original path — the hardening must never
  /// break an import or a load.
  Future<String> _copyIntoMediaDir(String sourcePath) async {
    try {
      final Directory dir = await _mediaDir();
      if (sourcePath.startsWith('${dir.path}/')) return sourcePath;
      final File source = File(sourcePath);
      if (!await source.exists()) return sourcePath;
      final String name = '${widget.project.id}_'
          '${DateTime.now().microsecondsSinceEpoch}'
          '${_extensionOf(sourcePath)}';
      final String target = '${dir.path}/$name';
      await source.copy(target);
      return target;
    } catch (_) {
      return sourcePath;
    }
  }

  /// The file extension (with dot, lowercased) of [path], or ''
  /// when it has none worth keeping.
  String _extensionOf(String path) {
    final int dot = path.lastIndexOf('.');
    final int slash = path.lastIndexOf('/');
    if (dot > slash && path.length - dot <= 6) {
      return path.substring(dot).toLowerCase();
    }
    return '';
  }

  /// Self-healing load: any stored media path that still points
  /// OUTSIDE the app's media directory (projects saved before
  /// import copying existed) is copied in and the project
  /// updated, so its media survives cache cleanups. A path whose
  /// file is already gone comes back unchanged — the existing
  /// not-found / re-import flow owns that case.
  Future<void> _prepareAndLoad() async {
    await _healMediaPaths();
    if (!mounted) return;
    if (widget.project.isPhoto) {
      // Photo projects never run the video load path whose
      // _initClipsFromProject mirrors the grade into the editor:
      // load it here, so a reopened photo project shows its
      // saved grade instead of neutral sliders.
      _grade = widget.project.grade;
      _maskBlur = widget.project.maskBlur;
      // Re-sync after healing (layer paths may have moved into
      // the media directory), then migrate: a photo project
      // saved before the layer editor has a source photo but no
      // document — it becomes a one-layer stack (the photo,
      // fitted to its own canvas), with the project's saved
      // grade riding as an adjustment layer when one is set.
      // The migration lives in memory until the first edit
      // persists it.
      _photoDoc = widget.project.photoDoc;
      if (_photoDoc == null &&
          widget.project.sourceVideoPath != null) {
        await _migratePhotoDoc();
      }
      if (_photoDoc != null) {
        _selectedLayerId ??= _photoDoc!.layers.isEmpty
            ? null
            : _photoDoc!.layers.last.id;
        _schedulePhotoPreview();
      }
    }
    final String? path = widget.project.sourceVideoPath;
    if (path == null) return;
    if (widget.project.isPhoto) {
      _checkPhotoExists(path);
    } else {
      _loadVideo(path);
    }
  }

  Future<void> _healMediaPaths() async {
    final Project project = widget.project;
    bool changed = false;
    Future<String> heal(String path) async {
      if (path.isEmpty) return path;
      final String healed = await _copyIntoMediaDir(path);
      if (healed != path) changed = true;
      return healed;
    }

    final String? source = project.sourceVideoPath;
    if (source != null) {
      project.sourceVideoPath = await heal(source);
    }
    final List<EditClip>? clips = project.clips;
    if (clips != null) {
      final List<EditClip> healedClips = <EditClip>[];
      for (final EditClip clip in clips) {
        EditClip healedClip =
            clip.copyWith(sourcePath: await heal(clip.sourcePath));
        final String? reversed = clip.reversedPath;
        if (reversed != null) {
          // The derived reversed file is born in the app cache,
          // which Android may purge: copy it into the media
          // directory too, so a reversed clip survives cleanups.
          healedClip =
              healedClip.copyWith(reversedPath: await heal(reversed));
        }
        final String? preRender = clip.preRenderPath;
        if (preRender != null) {
          // Same for the derived pre-render files (motion blur /
          // LockSteady): born in the cache, healed into the media
          // directory so they survive cleanups.
          healedClip =
              healedClip.copyWith(preRenderPath: await heal(preRender));
        }
        healedClips.add(healedClip);
      }
      project.clips = healedClips;
    }
    Future<List<OverlayClip>> healEntries(
      List<OverlayClip> entries,
    ) async {
      final List<OverlayClip> out = <OverlayClip>[];
      for (final OverlayClip entry in entries) {
        final String healed = await heal(entry.sourcePath);
        out.add(
          healed == entry.sourcePath
              ? entry
              : entry.copyWith(sourcePath: healed),
        );
      }
      return out;
    }

    if (project.vTracks != null) {
      project.vTracks = <List<OverlayClip>>[
        for (final List<OverlayClip> track in project.vTracks!)
          await healEntries(track),
      ];
    }
    if (project.aTracks != null) {
      project.aTracks = <List<OverlayClip>>[
        for (final List<OverlayClip> track in project.aTracks!)
          await healEntries(track),
      ];
    }
    if (project.v2Clips != null) {
      project.v2Clips = await healEntries(project.v2Clips!);
    }
    if (project.a2Clips != null) {
      project.a2Clips = await healEntries(project.a2Clips!);
    }
    // Photo layer images get the same hardening: a layer whose
    // file still lives in a picker cache is copied into the
    // media directory on load.
    final PhotoDoc? doc = project.photoDoc;
    if (doc != null) {
      final List<PhotoLayer> healedLayers = <PhotoLayer>[];
      for (final PhotoLayer layer in doc.layers) {
        final String? src = layer.sourcePath;
        if (src != null) {
          final String healed = await heal(src);
          healedLayers.add(healed == src
              ? layer
              : layer.copyWith(sourcePath: healed));
        } else {
          healedLayers.add(layer);
        }
      }
      project.photoDoc = doc.copyWith(layers: healedLayers);
    }
    if (changed) {
      await widget.store.update(project);
    }
  }

  /// Photo projects show a still, not a player — just verify the file
  /// is still there so the preview can show its missing state.
  Future<void> _checkPhotoExists(String path) async {
    final bool exists = await File(path).exists();
    if (!mounted) return;
    setState(() {
      _videoMissing = !exists;
    });
  }

  @override
  void dispose() {
    _progressSub?.cancel();
    _reverseSub?.cancel();
    _preRenderSub?.cancel();
    _trackSub?.cancel();
    _planTextController.dispose();
    _askAiController.dispose();
    _aiKeyController.dispose();
    _aiChatController.dispose();
    MobileVideoPublisher().setPlanLinkHandler(null);
    _timelineScroll.dispose();
    _gradeStillTimer?.cancel();
    _photoPreviewTimer?.cancel();
    _scopesTimer?.cancel();
    _controller?.dispose();
    for (final _TrackPlayer player in <_TrackPlayer>[
      ..._vPlayers,
      ..._aPlayers,
    ]) {
      player.controller?.dispose();
    }
    super.dispose();
  }

  /// Loads (or reloads) the preview player for [path].
  ///
  /// With [isExport] false (the source clip), a path that no longer
  /// exists on disk lands in the graceful missing-file state, and the
  /// trim sliders are (re)initialised from the project's saved range.
  /// With [isExport] true (the exported file), a load failure is
  /// reported on the Export card instead and the source preview stays.
  Future<void> _loadVideo(String path, {bool isExport = false}) async {
    final File file = File(path);
    if (!await file.exists()) {
      if (!mounted) return;
      setState(() {
        if (isExport) {
          _exportError = 'The exported file could not be found.';
        } else {
          _videoReady = false;
          _videoMissing = true;
        }
      });
      return;
    }
    final VideoPlayerController controller = VideoPlayerController.file(file);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      if (!mounted) return;
      setState(() {
        if (isExport) {
          _exportError = 'The exported file could not be played.';
        } else {
          _videoReady = false;
          _videoMissing = true;
        }
      });
      return;
    }
    controller.addListener(() => _onPlaybackTick(controller));
    // The project's persisted mute applies to every preview load,
    // source and export alike.
    await controller.setVolume(widget.project.muted ? 0.0 : 1.0);
    final VideoPlayerController? old = _controller;
    _controller = controller;
    _loadedSourcePath = path;
    await old?.dispose();
    if (!mounted) {
      await controller.dispose();
      _controller = null;
      return;
    }
    if (!isExport) {
      // Remember the source's real duration and frame size: trim
      // clamping, Reset and the export profile all need them.
      _sourceDurations[path] = controller.value.duration.inMilliseconds;
      _sourceSizes[path] = controller.value.size;
    }
    setState(() {
      _videoReady = true;
      _videoMissing = false;
      _previewingExport = isExport;
      if (!isExport) {
        _initClipsFromProject(controller.value.duration.inMilliseconds);
      }
    });
    if (!isExport) {
      // The load above set the volume from the project flag
      // alone; the first clip's per-part mute counts too — the
      // playhead starts inside it.
      _applyMainVolume();
    }
    if (!isExport && _clips.isNotEmpty) {
      // The first clip's rate applies from the very first frame
      // (export previews always play at normal speed).
      final double rate = _clips.first.speed;
      await controller.setPlaybackSpeed(rate > 0 ? rate : 1.0);
    }
    if (!isExport && _clips.isNotEmpty && _clips.first.isReversed) {
      // The controller above holds the ORIGINAL source; a
      // reversed first clip must show its derived file instead,
      // so swap to the clip load (which reads the effective
      // source).
      await _loadClipAt(0, _clips.first.startMs);
    }
  }

  /// Loads the preview player for `_clips[index]`, positioned at
  /// [sourcePositionMs] inside that clip's source, optionally
  /// playing as soon as it lands. This is how playback crosses a
  /// clip join and how a timeline tap on another clip shows it:
  /// one controller plays the CURRENT clip only, and crossing a
  /// boundary swaps the controller to the next clip's source.
  Future<void> _loadClipAt(
    int index,
    int sourcePositionMs, {
    bool playAfter = false,
  }) async {
    if (index < 0 || index >= _clips.length || _swappingClip) return;
    _swappingClip = true;
    final EditClip clip = _clips[index];
    // The file read is the clip's EFFECTIVE source (the derived
    // reversed file while reversed); [sourcePositionMs] is on
    // the clip's ORIGINAL source clock and is converted to the
    // effective clock at the seek below.
    final File file = File(clip.effectiveSourcePath);
    if (!await file.exists()) {
      _swappingClip = false;
      if (!mounted) return;
      setState(() {
        _videoReady = false;
        _videoMissing = true;
      });
      return;
    }
    final VideoPlayerController controller =
        VideoPlayerController.file(file);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      _swappingClip = false;
      if (!mounted) return;
      setState(() {
        _videoReady = false;
        _videoMissing = true;
      });
      return;
    }
    controller.addListener(() => _onPlaybackTick(controller));
    // The incoming clip's own sound: the project's A1 mute
    // silences it, and so does the clip's per-part mute — the
    // playhead is entering THIS clip, so its flag is the one
    // that counts.
    await controller.setVolume(
      (widget.project.muted || clip.muted) ? 0.0 : 1.0,
    );
    // The clip's own playback rate: the preview plays the source
    // at the clip's speed, exactly as the export will render it
    // (the player's rate also shifts the audio's pitch — the
    // export's Media3 speed processor pitch-corrects instead;
    // timing is identical either way).
    await controller.setPlaybackSpeed(clip.speed > 0 ? clip.speed : 1.0);
    // Durations and sizes are recorded under the EFFECTIVE path:
    // a reversed clip's controller measures the derived file
    // (span-long, possibly downscaled), which must not pollute
    // the original source's probed values that trim clamping
    // reads.
    _sourceDurations[clip.effectiveSourcePath] =
        controller.value.duration.inMilliseconds;
    _sourceSizes[clip.effectiveSourcePath] = controller.value.size;
    await controller.seekTo(
      Duration(milliseconds: clip.toEffectiveMs(sourcePositionMs)),
    );
    final VideoPlayerController? old = _controller;
    _controller = controller;
    _loadedSourcePath = clip.effectiveSourcePath;
    _currentClipIndex = index;
    await old?.dispose();
    _swappingClip = false;
    if (!mounted) {
      await controller.dispose();
      _controller = null;
      return;
    }
    if (playAfter) controller.play();
    setState(() {
      _videoReady = true;
      _videoMissing = false;
    });
    _syncOverlayPlayers();
  }

  /// Probes a media file's duration and frame size with a
  /// throwaway controller (the same pattern the main loads use),
  /// caching both for the session. Returns null when the file is
  /// missing or cannot be read as video.
  Future<({int durationMs, Size size})?> _probeFile(String path) async {
    final File file = File(path);
    if (!await file.exists()) return null;
    final VideoPlayerController controller =
        VideoPlayerController.file(file);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      return null;
    }
    final ({int durationMs, Size size}) result = (
      durationMs: controller.value.duration.inMilliseconds,
      size: controller.value.size,
    );
    _sourceDurations[path] = result.durationMs;
    _sourceSizes[path] = result.size;
    await controller.dispose();
    return result;
  }

  /// The full duration of the source at [path], when this session
  /// has loaded or probed it; the live controller answers for the
  /// current clip's source. Null when still unknown — callers
  /// either fall back to the clip's known end or probe first.
  int? _sourceDurationOf(String path) {
    final int? cached = _sourceDurations[path];
    if (cached != null) return cached;
    if (!_previewingExport &&
        _currentClipIndex < _clips.length &&
        _clips[_currentClipIndex].sourcePath == path &&
        _durationMs > 0) {
      return _durationMs;
    }
    return null;
  }

  /// Probes [path]'s duration if this session doesn't know it yet,
  /// rebuilding afterwards so trim clamps and Reset pick it up.
  Future<void> _probeSourceDuration(String path) async {
    if (_sourceDurationOf(path) != null) return;
    await _probeFile(path);
    if (mounted) setState(() {});
  }

  /// Builds the V1 clip list from the project when a source loads.
  ///
  /// The persisted [Project.clips] win when they are still valid.
  /// Otherwise this is THE migration for older projects, and it is
  /// lossless: every kept segment becomes one [EditClip] of the
  /// same source with the same range; a persisted trim range
  /// becomes one clip; an untouched project becomes one full-range
  /// clip. [durationMs] is the (first) source's real duration,
  /// which the legacy forms need for validation and for the
  /// full-range case. A migrated project is re-persisted in the
  /// new form immediately, and the legacy fields are cleared.
  void _initClipsFromProject(int durationMs) {
    final String? primaryPath = widget.project.sourceVideoPath;
    List<EditClip> clips = <EditClip>[];
    bool usedSavedClips = false;
    final List<EditClip>? saved = widget.project.clips;
    if (saved != null && saved.isNotEmpty) {
      bool valid = true;
      for (final EditClip clip in saved) {
        if (clip.sourcePath.isEmpty ||
            clip.startMs < 0 ||
            clip.endMs <= clip.startMs) {
          valid = false;
          break;
        }
        // Only the primary source's duration is known at this
        // point; clips of other sources are trusted as stored
        // (they were probed when added) and re-probed on demand.
        if (clip.sourcePath == primaryPath && clip.endMs > durationMs) {
          valid = false;
          break;
        }
      }
      if (valid) {
        clips = List<EditClip>.of(saved);
        usedSavedClips = true;
      }
    }
    if (clips.isEmpty && primaryPath != null) {
      // Migration from the legacy single-source forms.
      final List<ClipSegment>? savedSegments = widget.project.segments;
      if (savedSegments != null && savedSegments.isNotEmpty) {
        bool valid = true;
        int previousEnd = 0;
        for (final ClipSegment segment in savedSegments) {
          if (segment.startMs < previousEnd ||
              segment.endMs <= segment.startMs ||
              segment.endMs > durationMs) {
            valid = false;
            break;
          }
          previousEnd = segment.endMs;
        }
        if (valid) {
          clips = savedSegments
              .map(
                (ClipSegment s) => EditClip(
                  sourcePath: primaryPath,
                  startMs: s.startMs,
                  endMs: s.endMs,
                ),
              )
              .toList();
        }
      }
      if (clips.isEmpty) {
        final int? savedStart = widget.project.trimStartMs;
        final int? savedEnd = widget.project.trimEndMs;
        if (savedStart != null &&
            savedEnd != null &&
            savedStart >= 0 &&
            savedEnd > savedStart &&
            savedEnd <= durationMs) {
          clips = <EditClip>[
            EditClip(
              sourcePath: primaryPath,
              startMs: savedStart,
              endMs: savedEnd,
            ),
          ];
        } else {
          clips = <EditClip>[
            EditClip(
              sourcePath: primaryPath,
              startMs: 0,
              endMs: durationMs,
            ),
          ];
        }
      }
    }
    _clips = clips;
    _currentClipIndex = 0;
    _selectedClip = null;
    _selectedOverlay = null;
    // The tracks model: Project.fromJson has already migrated
    // the legacy single-track form (hasV2/v2Clips, hasA2/a2Clips)
    // into vTracks/aTracks, so this just takes deep copies and
    // builds a preview player per track.
    _vTracks = (widget.project.vTracks ?? const <List<OverlayClip>>[])
        .map((List<OverlayClip> t) => List<OverlayClip>.of(t))
        .toList();
    _aTracks = (widget.project.aTracks ?? const <List<OverlayClip>>[])
        .map((List<OverlayClip> t) => List<OverlayClip>.of(t))
        .toList();
    // The per-track mute list, fitted to the track count: a
    // saved list can be shorter (older projects) — the missing
    // tracks are live.
    _aTrackMuted = <bool>[
      for (int i = 0; i < _aTracks.length; i++)
        i < widget.project.aTrackMuted.length &&
            widget.project.aTrackMuted[i],
    ];
    _texts = List<TextItem>.of(widget.project.texts);
    _selectedTextId = null;
    // The Effects & Tracking model, mirrored like the texts.
    _imageOverlays = List<ImageOverlay>.of(widget.project.imageOverlays);
    _particles = List<ParticleLayer>.of(widget.project.particles);
    _splitScreen = widget.project.splitScreen;
    _trackedPoints = List<TrackedPoint>.of(widget.project.trackedPoints);
    _selectedImageOverlayId = null;
    _selectedParticleId = null;
    _animTargetKey = null;
    _chromaTargetKey = null;
    _keyedStillPath = null;
    // Auto Follow defaults to the export preset's aspect when
    // the project exports to a fixed frame; 'source' projects
    // default to 9:16 (the follow tool's home shape).
    _followAspect = switch (widget.project.exportPreset) {
      'reels' => '9:16',
      'square' => '1:1',
      'youtube' => '16:9',
      _ => '9:16',
    };
    _grade = widget.project.grade;
    _maskBlur = widget.project.maskBlur;
    _gradedStillPath = null;
    _gradedStillKey = null;
    _resetTrackPlayers();
    if (!usedSavedClips && clips.isNotEmpty) {
      // The project was just migrated (or its saved clips were
      // unusable): persist the new form and clear the legacy one.
      widget.project.clips = List<EditClip>.of(clips);
      widget.project.segments = null;
      widget.project.trimStartMs = null;
      widget.project.trimEndMs = null;
      widget.store.update(widget.project);
    }
  }

  // ------------------------------------------------------------------
  // Edit-clock mapping: the timeline runs on the EDIT's clock (the
  // clips back to back), the preview controller on its clip's
  // SOURCE clock. These helpers translate between the two.
  // ------------------------------------------------------------------

  /// Total duration of the edit: the clips' EDIT durations
  /// summed — each clip's source span divided by its speed.
  int get _editDurationMs {
    int total = 0;
    for (final EditClip clip in _clips) {
      total += clip.editDurationMs;
    }
    return total;
  }

  /// The edit-clock offset at which clip [index] begins.
  int _clipStartOffset(int index) {
    int offset = 0;
    for (int i = 0; i < index && i < _clips.length; i++) {
      offset += _clips[i].editDurationMs;
    }
    return offset;
  }

  /// The playhead's position on the EDIT's clock, given the
  /// current controller's SOURCE position: whole clips before the
  /// current one, plus how far into the current clip the playhead
  /// sits — the source distance from the clip's in-point divided
  /// by the clip's speed (clamped to the clip's edit span).
  int _editPositionMs(int sourcePositionMs) {
    if (_clips.isEmpty || _currentClipIndex >= _clips.length) {
      return sourcePositionMs;
    }
    final EditClip clip = _clips[_currentClipIndex];
    final double rate = clip.speed > 0 ? clip.speed : 1.0;
    // [sourcePositionMs] is the controller's position, which runs
    // on the EFFECTIVE source's clock (0-based for a reversed
    // clip's derived file).
    final int intoClip = ((sourcePositionMs - clip.effectiveStartMs) / rate)
        .round()
        .clamp(0, clip.editDurationMs)
        .toInt();
    return _clipStartOffset(_currentClipIndex) + intoClip;
  }

  /// Index of the clip containing edit-clock [editMs], or null
  /// when it falls outside the edit. An [editMs] exactly at the
  /// edit's end resolves to the last clip.
  int? _clipIndexAtEditMs(int editMs) {
    int offset = 0;
    for (int i = 0; i < _clips.length; i++) {
      final int duration = _clips[i].editDurationMs;
      if (editMs < offset + duration) return i;
      offset += duration;
    }
    return _clips.isEmpty ? null : _clips.length - 1;
  }

  /// Playback: while the SOURCE preview plays, the clips play back
  /// to back. The controller only ever shows the current clip, so
  /// reaching its out-point swaps the controller to the next
  /// clip's source at its in-point; reaching the end of the last
  /// clip pauses and rewinds to the very start of the edit, so
  /// tapping play again replays exactly what will be exported.
  /// The extra tracks' players are re-synced on every tick (they
  /// key off play state and the edit position, and no-op when
  /// nothing changed).
  void _onPlaybackTick(VideoPlayerController controller) {
    if (!mounted || _controller != controller) return;
    // On the Color tab the stage shows the graded still at the
    // playhead; playback/seek ticks keep it following (the
    // refresh itself is throttled inside the scheduler).
    if (_tab == 1) {
      _scheduleGradedStill();
      _scheduleScopes();
    }
    if (_previewingExport) return;
    if (_clips.isEmpty || _swappingClip) return;
    final VideoPlayerValue value = controller.value;
    if (!value.isInitialized) return;
    _syncOverlayPlayers();
    _applyMainVolume();
    if (!value.isPlaying) return;
    // The controller's position runs on the EFFECTIVE source's
    // clock, so the bounds are the effective in/out points (for
    // a reversed clip: 0 and the span length).
    final int positionMs = value.position.inMilliseconds;
    final EditClip clip = _clips[_currentClipIndex];
    if (positionMs >= clip.effectiveStartMs &&
        positionMs < clip.effectiveEndMs) {
      return;
    }
    if (positionMs >= clip.effectiveEndMs) {
      if (_currentClipIndex < _clips.length - 1) {
        final int next = _currentClipIndex + 1;
        _loadClipAt(next, _clips[next].startMs, playAfter: true);
      } else {
        controller.pause();
        _syncOverlayPlayers();
        if (_currentClipIndex == 0) {
          controller.seekTo(
            Duration(milliseconds: clip.effectiveStartMs),
          );
        } else {
          _loadClipAt(0, _clips[0].startMs);
        }
      }
      return;
    }
    // Parked before the current clip's in-point (a fresh load or a
    // trim drag can leave it there): nudge into the kept range.
    controller.seekTo(Duration(milliseconds: clip.effectiveStartMs));
  }

  // ------------------------------------------------------------------
  // Extra-track preview players (overlay video / extra audio).
  // ------------------------------------------------------------------

  /// Re-syncs every extra track's player with the main
  /// transport: each plays the entry whose window contains the
  /// playhead (the LAST such entry wins, matching the timeline's
  /// stacking), follows play/pause, and re-aligns after seek
  /// jumps. Called from the main controller's ticks and from
  /// transport actions; it is cheap when nothing changed.
  void _syncOverlayPlayers() {
    for (int i = 0; i < _vTracks.length; i++) {
      _syncTrackPlayer(_vPlayers[i], _vTracks[i], muted: true);
    }
    for (int i = 0; i < _aTracks.length; i++) {
      _syncTrackPlayer(_aPlayers[i], _aTracks[i], muted: _aTrackMutedAt(i));
    }
  }

  void _syncTrackPlayer(
    _TrackPlayer player,
    List<OverlayClip> entries, {
    required bool muted,
  }) {
    final VideoPlayerController? main = _controller;
    if (main == null ||
        !main.value.isInitialized ||
        _previewingExport ||
        _clips.isEmpty) {
      player.controller?.pause();
      return;
    }
    final int editMs = _editPositionMs(main.value.position.inMilliseconds);
    int active = -1;
    for (int i = 0; i < entries.length; i++) {
      if (editMs >= entries[i].startOffsetMs &&
          editMs < entries[i].endOffsetMs) {
        active = i;
      }
    }
    if (active < 0) {
      player.controller?.pause();
      player.activeIndex = -1;
      return;
    }
    if (player.activeIndex != active) {
      if (!player.loading) {
        // The load's volume input composes the TRACK mute (the
        // [muted] parameter) with the ENTRY's own per-part mute:
        // either one silences the entry's window.
        _loadTrackClip(
          player,
          entries[active],
          active,
          muted: muted || entries[active].muted,
        );
      }
      return;
    }
    final VideoPlayerController? controller = player.controller;
    if (controller == null || !controller.value.isInitialized) return;
    // Unrendered entry audio approximates live like the main
    // player's (see _previewClipGain); a clean render carries
    // its gain and plays at full volume.
    if (!muted) {
      final OverlayClip activeEntry = entries[active];
      double vol = 1.0;
      if (!activeEntry.hasAudioRender ||
          activeEntry.audioRenderDirty(widget.project.normalizeAudio)) {
        final int localMs = (editMs - activeEntry.startOffsetMs)
            .clamp(0, activeEntry.durationMs)
            .toInt();
        vol = activeEntry.audio
            .gainAt(localMs, activeEntry.durationMs, widget.project.beatGrid)
            .clamp(0.0, 1.0)
            .toDouble();
      }
      controller.setVolume(vol);
    }
    final bool mainPlaying = main.value.isPlaying;
    if (mainPlaying && !controller.value.isPlaying) {
      controller.play();
    } else if (!mainPlaying && controller.value.isPlaying) {
      controller.pause();
    }
    // Seek jumps (and pauses after one) re-align the entry: while
    // the main transport is paused, a follower parked more than
    // ~0.4s away from its mapped position is re-seeked. (Drift
    // DURING uninterrupted playback is deliberately not chased.)
    if (!mainPlaying) {
      final OverlayClip entry = entries[active];
      final int wantMs = entry.hasAudioRender
          ? (editMs - entry.startOffsetMs)
          : entry.sourceInMs + (editMs - entry.startOffsetMs);
      if ((controller.value.position.inMilliseconds - wantMs).abs() >
          400) {
        controller.seekTo(Duration(milliseconds: wantMs));
      }
    }
  }

  /// Loads [entry] into a track player: a fresh controller for the
  /// entry's source, positioned at the source offset matching the
  /// current playhead, playing if the main transport is playing.
  Future<void> _loadTrackClip(
    _TrackPlayer player,
    OverlayClip entry,
    int index, {
    required bool muted,
  }) async {
    player.loading = true;
    player.activeIndex = index;
    final VideoPlayerController? old = player.controller;
    player.controller = null;
    await old?.dispose();
    final File file = File(entry.effectiveAudioPath);
    if (!await file.exists()) {
      player.loading = false;
      player.activeIndex = -1;
      return;
    }
    final VideoPlayerController controller =
        VideoPlayerController.file(file);
    try {
      await controller.initialize();
    } catch (_) {
      await controller.dispose();
      player.loading = false;
      player.activeIndex = -1;
      return;
    }
    if (!mounted) {
      await controller.dispose();
      player.loading = false;
      player.activeIndex = -1;
      return;
    }
    // V2's picture is the point of the overlay, so its own audio
    // stays silent in the preview (muted: true); an audio track
    // plays unless its track mute or the entry's per-part mute
    // silences it (the caller composes the two into [muted]).
    await controller.setVolume(muted ? 0.0 : 1.0);
    final VideoPlayerController? main = _controller;
    if (main != null && main.value.isInitialized && !_previewingExport) {
      final int editMs =
          _editPositionMs(main.value.position.inMilliseconds);
      final int wantMs = entry.hasAudioRender
          ? (editMs - entry.startOffsetMs).clamp(0, entry.durationMs).toInt()
          : entry.sourceInMs +
              (editMs - entry.startOffsetMs)
                  .clamp(0, entry.durationMs)
                  .toInt();
      await controller.seekTo(Duration(milliseconds: wantMs));
      if (main.value.isPlaying) controller.play();
    }
    player.controller = controller;
    player.loading = false;
    if (mounted) setState(() {});
  }

  /// Gallery import: system photo picker on Android, so no media
  /// permission is needed. The picked path is persisted on the project.
  ///
  /// This is the REPLACE flow: the picked video becomes the whole
  /// V1 timeline (one full-range clip), invalidating the old cut
  /// model and any export. The extra tracks are the user's
  /// separate layers and survive a replace untouched.
  Future<void> _importVideo() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      final XFile? picked = await _picker.pickVideo(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      // The project stores the app's own copy, never the raw
      // picker path (see _copyIntoMediaDir).
      final String storedPath = await _copyIntoMediaDir(picked.path);
      // A new source invalidates the old clips, trim range, parts
      // and export. (History: this flow writes the project
      // directly, so the pre-import state is pushed explicitly.)
      _pushHistory();
      widget.project.sourceVideoPath = storedPath;
      widget.project.trimStartMs = null;
      widget.project.trimEndMs = null;
      widget.project.segments = null;
      widget.project.clips = null;
      setState(() {
        _clips = <EditClip>[];
        _currentClipIndex = 0;
        _selectedClip = null;
        _selectedOverlay = null;
        _exportedPath = null;
        _exportedSizeBytes = null;
        _exportError = null;
        _previewingExport = false;
      });
      await widget.store.update(widget.project);
      await _loadVideo(storedPath);
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  /// The Edit strip's Import tile: with no media yet it imports
  /// directly; with media it opens the import chooser — Replace
  /// the V1 timeline, append a clip to V1's end, or (for every
  /// extra track that exists) add a clip to that track at the
  /// playhead.
  Future<void> _onImportTileTap() async {
    if (widget.project.isPhoto) {
      _importPhoto();
      return;
    }
    final bool hasMedia =
        widget.project.sourceVideoPath != null && !_videoMissing;
    if (!hasMedia) {
      _importVideo();
      return;
    }
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: VydraColors.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(VydraRadii.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        void choose(Future<void> Function() action) {
          Navigator.of(sheetContext).pop();
          action();
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: VydraColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Import',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                _SettingsRow(
                  icon: Icons.file_upload_outlined,
                  label: 'Add clip to end (V1)',
                  onTap: () => choose(_addClipToV1),
                ),
                for (int t = 0; t < _vTracks.length; t++)
                  _SettingsRow(
                    icon: Icons.layers_outlined,
                    label: 'Add overlay clip (${_videoTrackLabel(t)})',
                    onTap: () => choose(
                      () => _addOverlayClip(video: true, track: t),
                    ),
                  ),
                for (int t = 0; t < _aTracks.length; t++)
                  _SettingsRow(
                    icon: Icons.audiotrack,
                    label: 'Add audio clip (${_audioTrackLabel(t)})',
                    onTap: () => choose(
                      () => _addOverlayClip(video: false, track: t),
                    ),
                  ),
                _SettingsRow(
                  icon: Icons.swap_horiz,
                  label: 'Replace current video',
                  onTap: () => choose(_importVideo),
                ),
                if (_aTracks.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  const Text(
                    'Audio tracks accept an audio file, or a '
                    'video file — for a video, its sound is what '
                    'plays.',
                    style: TextStyle(
                      fontSize: 12,
                      color: VydraColors.textTertiary,
                    ),
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  /// Appends a picked video to the END of the V1 timeline as a
  /// full-range clip. Its duration is probed first (a clip needs
  /// an out-point before it can join the timeline).
  Future<void> _addClipToV1() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      final XFile? picked = await _picker.pickVideo(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      // Copy first, then probe the copy: the project only ever
      // stores media-directory paths (see _copyIntoMediaDir).
      final String storedPath = await _copyIntoMediaDir(picked.path);
      final ({int durationMs, Size size})? probe =
          await _probeFile(storedPath);
      if (probe == null || probe.durationMs <= 0) {
        if (mounted) {
          _showSnack(context, 'That clip could not be read');
        }
        return;
      }
      final bool wasEmpty = _clips.isEmpty;
      setState(() {
        _clips = <EditClip>[
          ..._clips,
          EditClip(
            sourcePath: storedPath,
            startMs: 0,
            endMs: probe.durationMs,
          ),
        ];
        _selectedClip = null;
        _selectedOverlay = null;
        _exportedPath = null;
        _exportedSizeBytes = null;
        _exportError = null;
      });
      await _persistClips();
      if (wasEmpty) {
        // Nothing was loaded before: show the new first clip.
        await _loadVideo(storedPath);
      }
      if (mounted) _showSnack(context, 'Clip added to the end');
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  /// Asks where an A-track entry's sound comes from: an audio
  /// file (true), a video file whose sound plays (false), or
  /// nothing (null — the sheet was dismissed).
  Future<bool?> _pickAudioSourceKind() {
    return showModalBottomSheet<bool>(
      context: context,
      backgroundColor: VydraColors.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(VydraRadii.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: VydraColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Add audio',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                _SettingsRow(
                  icon: Icons.audiotrack,
                  label: 'Audio file',
                  onTap: () => Navigator.of(sheetContext).pop(true),
                ),
                _SettingsRow(
                  icon: Icons.movie_outlined,
                  label: 'Video file (use its sound)',
                  onTap: () => Navigator.of(sheetContext).pop(false),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Adds a picked file to one extra track at the playhead: an
  /// overlay clip on video track [track] (shown as
  /// picture-in-picture while the playhead is inside its window)
  /// or an audio clip on audio track [track] (the file's audio
  /// plays under the edit). The clip starts at the playhead's
  /// edit position and runs for its full source duration.
  ///
  /// Audio tracks take either kind of source (audit F1): an
  /// audio file picked directly, or a video file whose sound
  /// plays — the chooser asks which. The native side treats
  /// both the same (an A-track item is built with its video
  /// removed), and the probe reads an audio file's duration
  /// the same way the Audio Editor's import does.
  Future<void> _addOverlayClip({
    required bool video,
    required int track,
  }) async {
    if (_importing) return;
    bool audioFile = false;
    if (!video) {
      final bool? pickedAudio = await _pickAudioSourceKind();
      if (pickedAudio == null || !mounted) return;
      audioFile = pickedAudio;
    }
    setState(() {
      _importing = true;
    });
    try {
      final String? pickedPath;
      if (audioFile) {
        final FilePickerResult? result = await FilePicker.platform
            .pickFiles(type: FileType.audio);
        pickedPath =
            result == null || result.files.isEmpty
                ? null
                : result.files.single.path;
      } else {
        final XFile? picked = await _picker.pickVideo(
          source: ImageSource.gallery,
        );
        pickedPath = picked?.path;
      }
      if (pickedPath == null) return;
      // Copy first, then probe the copy (see _copyIntoMediaDir).
      final String storedPath = await _copyIntoMediaDir(pickedPath);
      final ({int durationMs, Size size})? probe =
          await _probeFile(storedPath);
      if (probe == null || probe.durationMs <= 0) {
        if (mounted) {
          _showSnack(context, 'That clip could not be read');
        }
        return;
      }
      final VideoPlayerController? controller = _controller;
      final int offsetMs = (!_previewingExport &&
              controller != null &&
              controller.value.isInitialized &&
              _clips.isNotEmpty)
          ? _editPositionMs(controller.value.position.inMilliseconds)
          : 0;
      final OverlayClip entry = OverlayClip(
        sourcePath: storedPath,
        startOffsetMs: offsetMs,
        durationMs: probe.durationMs,
        sourceInMs: 0,
      );
      setState(() {
        if (video) {
          _vTracks[track] = <OverlayClip>[..._vTracks[track], entry];
        } else {
          _aTracks[track] = <OverlayClip>[..._aTracks[track], entry];
        }
        _exportedPath = null;
        _exportedSizeBytes = null;
        _exportError = null;
      });
      await _persistOverlays();
      _syncOverlayPlayers();
      if (mounted) {
        _showSnack(
          context,
          video
              ? 'Overlay clip added to ${_videoTrackLabel(track)} '
                  'at the playhead'
              : 'Audio clip added to ${_audioTrackLabel(track)} '
                  'at the playhead',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  /// Gallery import for photo projects: a single still via the system
  /// photo picker. The path persists in the project's source media
  /// field, exactly like a video import.
  Future<void> _importPhoto() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      // The project stores the app's own copy (see
      // _copyIntoMediaDir). (History: direct-write flow — the
      // pre-import state is pushed explicitly.)
      _pushHistory();
      widget.project.sourceVideoPath =
          await _copyIntoMediaDir(picked.path);
      widget.project.trimStartMs = null;
      widget.project.trimEndMs = null;
      widget.project.segments = null;
      widget.project.clips = null;
      // A fresh import starts a fresh one-layer document at
      // the photo's own size.
      final Size? size =
          await _probeImageSize(widget.project.sourceVideoPath!);
      final PhotoLayer base = PhotoLayer(
        id: _newPhotoLayerId(),
        name: 'Photo',
        type: 'image',
        sourcePath: widget.project.sourceVideoPath,
        sizeA: 1.0,
      );
      _photoDoc = PhotoDoc(
        canvasWidth: (size?.width ?? 1024).round(),
        canvasHeight: (size?.height ?? 1024).round(),
        layers: <PhotoLayer>[base],
      );
      widget.project.photoDoc = _photoDoc;
      _selectedLayerId = base.id;
      _photoPreviewKey = null;
      setState(() {
        _clips = <EditClip>[];
        _selectedClip = null;
        _selectedOverlay = null;
        _videoMissing = false;
        _exportedPath = null;
        _exportedSizeBytes = null;
        _exportError = null;
      });
      await widget.store.update(widget.project);
      _schedulePhotoPreview();
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  void _togglePlay() {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isPlaying) {
      controller.pause();
      _syncOverlayPlayers();
      return;
    }
    // Source preview: play means "play the clips back to back".
    // Parked outside the current clip's kept range, play first
    // snaps into it — and parked at the very end of the edit, it
    // restarts the whole edit from the first clip.
    if (!_previewingExport && _clips.isNotEmpty) {
      final EditClip clip = _clips[_currentClipIndex];
      // The controller's clock is the EFFECTIVE source's clock.
      final int positionMs = controller.value.position.inMilliseconds;
      if (positionMs < clip.effectiveStartMs ||
          positionMs >= clip.effectiveEndMs) {
        final bool atEditEnd = _currentClipIndex == _clips.length - 1 &&
            positionMs >= clip.effectiveEndMs;
        if (atEditEnd) {
          _loadClipAt(0, _clips[0].startMs, playAfter: true);
          return;
        }
        controller.seekTo(
          Duration(milliseconds: clip.effectiveStartMs),
        );
      }
      controller.play();
      _syncOverlayPlayers();
      return;
    }
    // Replay from the start when parked on the last frame.
    if (controller.value.position >= controller.value.duration) {
      controller.seekTo(Duration.zero);
    }
    controller.play();
  }


  /// A1's mute toggle (the A1 lane's header chip — there is no
  /// global mute button): flips the project's persisted muted
  /// flag, applies it to the live player immediately, and
  /// saves. Exports read the same flag: a muted project renders
  /// its MAIN track silent — extra audio tracks still render,
  /// exactly as they still play in the preview; each of those
  /// has its own mute (see [_toggleTrackMute]).
  void _toggleMute() {
    final bool muted = !widget.project.muted;
    _pushHistory();
    setState(() {
      widget.project.muted = muted;
    });
    _applyMainVolume();
    widget.store.update(widget.project);
  }

  /// One extra audio track's mute toggle (that track's lane
  /// header chip): flips the track's persisted flag, applies it
  /// to the track's live preview player immediately, and saves.
  /// A muted track is also left out of exports entirely (see
  /// the export builder). Mirrors [_toggleMute]'s shape,
  /// including the explicit history push.
  void _toggleTrackMute(int track) {
    if (track < 0 || track >= _aTracks.length) return;
    final bool muted = !_aTrackMutedAt(track);
    _pushHistory();
    setState(() {
      // Rebuild the list fitted to the track count, so the
      // persisted form is always parallel to the tracks.
      _aTrackMuted = <bool>[
        for (int i = 0; i < _aTracks.length; i++)
          i == track ? muted : _aTrackMutedAt(i),
      ];
      widget.project.aTrackMuted = List<bool>.of(_aTrackMuted);
    });
    if (track < _aPlayers.length) {
      _aPlayers[track].controller?.setVolume(muted ? 0.0 : 1.0);
    }
    widget.store.update(widget.project);
  }

  /// The main preview player's effective volume: A1's track
  /// mute (the project flag) silences everything; otherwise the
  /// CURRENT clip's per-part mute silences just its own span —
  /// the playhead entering a muted part drops the sound, and
  /// leaving it brings the sound back. The export preview plays
  /// the rendered file (the mutes are already baked into it),
  /// so no part mute applies there.
  double get _effectiveMainVolume {
    if (widget.project.muted) return 0.0;
    if (_previewingExport) return 1.0;
    if (_currentClipIndex >= 0 &&
        _currentClipIndex < _clips.length &&
        _clips[_currentClipIndex].muted) {
      return 0.0;
    }
    // A1 segments: a muted segment silences its own span of
    // the current clip. Live approximation — the main player's
    // volume drops while the playhead is inside the segment
    // (position-tick precision); the export render zeroes the
    // range exactly. A clean audio render already carries the
    // mutes, and this check agrees with it.
    if (_currentClipIndex >= 0 &&
        _currentClipIndex < _clips.length &&
        _controller != null) {
      final EditClip clip = _clips[_currentClipIndex];
      if (clip.hasAudioSegMutes) {
        final int spanMs = (_controller!.value.position.inMilliseconds -
                clip.effectiveStartMs)
            .clamp(0, clip.durationMs)
            .toInt();
        if (clip.audioSegMutedAt(spanMs)) return 0.0;
      }
    }
    // Unrendered/dirty audio settings approximate live: the
    // clip's gain at the playhead (clamped to full volume —
    // gains above 1.0 preview at 1.0; export renders the true
    // level). A clean render already carries its gain.
    return _previewClipGain();
  }

  /// Applies [_effectiveMainVolume] to the live main player.
  /// Called wherever its inputs change: a source load (the
  /// playhead starts in a part), either A1/part mute toggle, a
  /// history restore. Clip loads apply it themselves (see
  /// [_loadClipAt], which knows the incoming clip).
  void _applyMainVolume() {
    _controller?.setVolume(_effectiveMainVolume);
  }

  /// Per-part mute for the SELECTED V1 clip (the action row's
  /// speaker button): flips just that clip's flag — the rest of
  /// the track keeps playing, and A1's track mute still
  /// overrides everything. Persisted through [_persistClips],
  /// so it lands in the undo history like every other clip
  /// edit.
  void _toggleSelectedClipMuted() {
    final int? index = _validSelectedClip;
    if (index == null) return;
    final EditClip clip = _clips[index];
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == index ? clip.copyWith(muted: !clip.muted) : _clips[i],
      ];
    });
    // The playhead may be inside the toggled clip: its sound
    // changes right away.
    if (index == _currentClipIndex) _applyMainVolume();
    _persistClips();
  }

  /// Per-part mute for the SELECTED extra-audio entry (the
  /// action row's speaker button — audio entries only; overlay
  /// video carries no sound to mute): flips just that entry's
  /// flag. The track keeps playing outside the entry's window,
  /// and the track's own mute still overrides the whole track.
  /// Persisted through [_persistOverlays] (undo history).
  void _toggleSelectedOverlayMuted() {
    final ({bool video, int track, int index})? selection =
        _selectedOverlay;
    if (selection == null || selection.video) return;
    if (selection.track < 0 || selection.track >= _aTracks.length) {
      return;
    }
    final List<OverlayClip> entries = _aTracks[selection.track];
    if (selection.index < 0 || selection.index >= entries.length) {
      return;
    }
    final OverlayClip entry = entries[selection.index];
    final bool nowMuted = !entry.muted;
    setState(() {
      _aTracks = <List<OverlayClip>>[
        for (int t = 0; t < _aTracks.length; t++)
          t == selection.track
              ? <OverlayClip>[
                  for (int i = 0; i < entries.length; i++)
                    i == selection.index
                        ? entry.copyWith(muted: nowMuted)
                        : entries[i],
                ]
              : _aTracks[t],
      ];
    });
    // If this entry is the one its track's player is holding,
    // its sound changes right away (the track mute still wins).
    if (selection.track < _aPlayers.length &&
        _aPlayers[selection.track].activeIndex == selection.index) {
      _aPlayers[selection.track].controller?.setVolume(
            (_aTrackMutedAt(selection.track) || nowMuted) ? 0.0 : 1.0,
          );
    }
    _persistOverlays();
  }

  // ------------------------------------------------------------------
  // Trim (Edit tab).
  // ------------------------------------------------------------------

  /// The current controller's own duration: the FULL length of
  /// the source the preview is showing right now (the current
  /// clip's source, or the exported file). The timeline itself
  /// runs on the edit's clock — see [_editDurationMs].
  int get _durationMs => _controller?.value.duration.inMilliseconds ?? 0;

  /// True when the edit holds more than one clip — what used to be
  /// called "parts mode" when the clips were ranges of one source.
  bool get _partsMode => _clips.length > 1;

  /// True when anything is cut away: several clips, or a single
  /// clip narrower than its full source (judged against the
  /// probed source duration when this session knows it).
  bool get _hasCuts {
    if (_clips.length > 1) return true;
    if (_clips.length != 1) return false;
    final EditClip only = _clips.first;
    if (only.startMs > 0) return true;
    if (only.isReversed) return true;
    final int? sourceDuration = _sourceDurationOf(only.sourcePath);
    return sourceDuration != null && only.endMs < sourceDuration;
  }

  /// The trim sliders' start handle. Which clip it edits follows
  /// the selection: a selected clip's in-point, or — with nothing
  /// selected — the FIRST clip's in-point (the whole edit's outer
  /// start). The clip can narrow to [_minSegmentMs] but never
  /// vanish or cross its own out-point.
  void _onTrimStartChanged(double value) {
    if (_clips.isEmpty) return;
    final int targetIndex = _validSelectedClip ?? 0;
    final EditClip target = _clips[targetIndex];
    // Trimming a REVERSED clip un-reverses it: the derived file
    // spans the old range exactly, so any range change clears
    // the reverse (the clip can be re-reversed afterwards).
    final bool wasReversed = target.isReversed;
    final double upper = (target.endMs - _minSegmentMs).toDouble();
    double clamped =
        value.clamp(0.0, upper < 0 ? 0.0 : upper).toDouble();
    // Beat snapping on the start edge (edit clock, 90 ms).
    final BeatGrid? grid = widget.project.beatGrid;
    if (widget.project.snapToBeat &&
        grid != null &&
        !target.hasDerived &&
        target.speed == 1.0) {
      final int editMs =
          _clipStartOffset(targetIndex) + clamped.round() - target.startMs;
      clamped = (target.startMs + grid.snap(editMs) -
              _clipStartOffset(targetIndex))
          .toDouble()
          .clamp(0.0, upper < 0 ? 0.0 : upper)
          .toDouble();
    }
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == targetIndex
              ? target.copyWith(
                  startMs: clamped.round(),
                  // A1 segments are span-relative: a start
                  // trim shifts the span, so the segmentation
                  // is cleared rather than silently misaligned
                  // (the same honesty as the render clears).
                  audioSegs: const <AudioSeg>[],
                  clearReversedPath: true,
                  clearPreRender: true,
                  clearAudioRender: true,
                )
              : _clips[i],
      ];
    });
    // The preview follows the start handle when the edited clip
    // is the one on screen, so the cut point is visible. A clip
    // that was reversed reloads from its original source (the
    // controller still holds the derived file).
    if (targetIndex == _currentClipIndex && !_previewingExport) {
      if (wasReversed) {
        _loadClipAt(targetIndex, clamped.round());
      } else {
        _controller?.seekTo(Duration(milliseconds: clamped.round()));
      }
    }
  }

  /// The trim sliders' end handle: a selected clip's out-point, or
  /// the LAST clip's out-point with nothing selected. Bounded by
  /// the clip's own start plus the minimum length, and by its
  /// source's full duration when known.
  void _onTrimEndChanged(double value) {
    if (_clips.isEmpty) return;
    final int targetIndex = _validSelectedClip ?? _clips.length - 1;
    final EditClip target = _clips[targetIndex];
    // Same rule as the start handle: a range change clears a
    // reverse (see _onTrimStartChanged).
    final bool wasReversed = target.isReversed;
    final double lower = (target.startMs + _minSegmentMs).toDouble();
    final int? sourceDuration = _sourceDurationOf(target.sourcePath);
    final double upper =
        (sourceDuration ?? target.endMs).toDouble();
    double clamped =
        lower >= upper ? upper : value.clamp(lower, upper).toDouble();
    // Beat snapping on the end edge (edit clock, 90 ms).
    final BeatGrid? grid = widget.project.beatGrid;
    if (widget.project.snapToBeat &&
        grid != null &&
        !target.hasDerived &&
        target.speed == 1.0) {
      final int editMs =
          _clipStartOffset(targetIndex) + clamped.round() - target.startMs;
      clamped = (target.startMs + grid.snap(editMs) -
              _clipStartOffset(targetIndex))
          .toDouble()
          .clamp(lower, upper)
          .toDouble();
    }
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == targetIndex
              ? target.copyWith(
                  endMs: clamped.round(),
                  // An end trim can only shorten the span: the
                  // resolver clamps segment ends to it, so the
                  // segmentation stays aligned (no clear here).
                  clearReversedPath: true,
                  clearPreRender: true,
                  clearAudioRender: true,
                )
              : _clips[i],
      ];
    });
    if (wasReversed &&
        targetIndex == _currentClipIndex &&
        !_previewingExport) {
      _loadClipAt(targetIndex, target.startMs);
    }
  }

  /// The selected V1 clip's index when the selection is still
  /// valid, else null.
  int? get _validSelectedClip {
    final int? selected = _selectedClip;
    if (selected == null || selected < 0 || selected >= _clips.length) {
      return null;
    }
    return selected;
  }

  /// Identity for the async-apply guards: two clip values are
  /// "the same clip" when they name the same range of the same
  /// source at the same speed. A long native pass (pre-render,
  /// audio render, continuity analysis, DJ blend) resolves its
  /// target BEFORE awaiting; the user can switch to the Edit tab
  /// and change the timeline meanwhile, so the apply step checks
  /// the target still identifies the same clip/entry and drops
  /// its result when it does not — never stamps one clip's
  /// render onto another.
  bool _sameClip(EditClip a, EditClip b) =>
      a.sourcePath == b.sourcePath &&
      a.startMs == b.startMs &&
      a.endMs == b.endMs &&
      a.speed == b.speed;

  bool _sameEntry(OverlayClip a, OverlayClip b) =>
      a.sourcePath == b.sourcePath &&
      a.startOffsetMs == b.startOffsetMs &&
      a.durationMs == b.durationMs &&
      a.sourceInMs == b.sourceInMs;

  /// True when the (track, index) an async audio op resolved
  /// before its await still holds the same entry.
  bool _entryStillCurrent(
    ({int track, int index, OverlayClip entry}) r,
  ) =>
      r.track >= 0 &&
      r.track < _aTracks.length &&
      r.index >= 0 &&
      r.index < _aTracks[r.track].length &&
      _sameEntry(_aTracks[r.track][r.index], r.entry);

  /// Persists the V1 clips on the project — always in the new
  /// form: the clips list is written, the legacy trim/segments
  /// fields are cleared, and [Project.sourceVideoPath] is kept
  /// mirroring the first clip's source. An emptied timeline
  /// clears the mirror too (video projects only — a photo
  /// project's source IS its photo): with no source stored, a
  /// reload opens exactly like a fresh project instead of the
  /// load path resurrecting a full-range clip from the old
  /// primary source.
  Future<void> _persistClips() async {
    _pushHistory();
    widget.project.clips = List<EditClip>.of(_clips);
    widget.project.segments = null;
    widget.project.trimStartMs = null;
    widget.project.trimEndMs = null;
    if (_clips.isNotEmpty) {
      widget.project.sourceVideoPath = _clips.first.sourcePath;
    } else if (!widget.project.isPhoto) {
      widget.project.sourceVideoPath = null;
    }
    await widget.store.update(widget.project);
  }

  /// Rebuilds the per-track preview players to run parallel to
  /// the track lists (used on load; add/remove keep them in step
  /// by hand).
  void _resetTrackPlayers() {
    for (final _TrackPlayer player in <_TrackPlayer>[
      ..._vPlayers,
      ..._aPlayers,
    ]) {
      player.controller?.dispose();
    }
    _vPlayers = <_TrackPlayer>[
      for (int i = 0; i < _vTracks.length; i++) _TrackPlayer(),
    ];
    _aPlayers = <_TrackPlayer>[
      for (int i = 0; i < _aTracks.length; i++) _TrackPlayer(),
    ];
  }

  /// Persists the text overlays on the project.
  Future<void> _persistTexts() async {
    _pushHistory();
    widget.project.texts = List<TextItem>.of(_texts);
    await widget.store.update(widget.project);
  }

  // ------------------------------------------------------------------
  // Effects & Tracking tab (Phase C): persists for the FX model.
  // Each routes through _pushHistory like _persistTexts, so
  // undo/redo captures every FX edit.
  // ------------------------------------------------------------------

  /// Persists the image overlays on the project.
  Future<void> _persistImageOverlays() async {
    _pushHistory();
    widget.project.imageOverlays = List<ImageOverlay>.of(_imageOverlays);
    await widget.store.update(widget.project);
  }

  /// Persists the particle layers on the project.
  Future<void> _persistParticles() async {
    _pushHistory();
    widget.project.particles = List<ParticleLayer>.of(_particles);
    await widget.store.update(widget.project);
  }

  /// Persists the split-screen setting on the project.
  Future<void> _persistSplitScreen() async {
    _pushHistory();
    widget.project.splitScreen = _splitScreen;
    await widget.store.update(widget.project);
  }

  /// Persists the tracked points on the project.
  Future<void> _persistTrackedPoints() async {
    _pushHistory();
    widget.project.trackedPoints = List<TrackedPoint>.of(_trackedPoints);
    await widget.store.update(widget.project);
  }

  /// Opens (or closes) one of the Effects & Tracking sub-panels.
  /// Every tool on the tab works on video projects.
  void _toggleFxPanel(String panel) {
    if (widget.project.isPhoto) {
      _showSnack(context, 'This tool works on video projects');
      return;
    }
    if (widget.project.sourceVideoPath == null || _videoMissing) {
      _showSnack(context, 'Import media first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _fxPanel = _fxPanel == panel ? null : panel;
      if (_fxPanel != 'track') _trackTapMode = false;
    });
    if (_fxPanel == 'chroma') {
      // Pre-resolve the panel's default target so the keyed
      // still can render on open, before any chip is tapped.
      if (_chromaTargetKey == null) {
        if (_vTracks.any((List<OverlayClip> t) => t.isNotEmpty)) {
          final int t =
              _vTracks.indexWhere((List<OverlayClip> t) => t.isNotEmpty);
          _chromaTargetKey = 'video:$t:0';
        } else if (_imageOverlays.isNotEmpty) {
          _chromaTargetKey = 'image:${_imageOverlays.first.id}';
        }
      }
      _refreshKeyedStill();
    }
  }

  /// The selected image overlay, or null.
  ImageOverlay? get _selectedImageOverlay {
    for (final ImageOverlay o in _imageOverlays) {
      if (o.id == _selectedImageOverlayId) return o;
    }
    return null;
  }

  /// Replaces the image overlay [id] with [update]'s result;
  /// persists unless [persist] is false (stage drags persist
  /// once at the end, like texts).
  void _updateImageOverlay(
    String id,
    ImageOverlay Function(ImageOverlay) update, {
    bool persist = true,
  }) {
    setState(() {
      _imageOverlays = <ImageOverlay>[
        for (final ImageOverlay o in _imageOverlays)
          o.id == id ? update(o) : o,
      ];
    });
    if (persist) _persistImageOverlays();
  }

  /// Imports one still image as a new image overlay: the picker
  /// route is the same as the photo import's, and the file is
  /// copied into the project's media dir (the import-hardening
  /// pattern) before the project ever references it.
  Future<void> _addImageOverlay() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      final String path = await _copyIntoMediaDir(picked.path);
      final int editDuration = _editDurationMs;
      final int playhead = _controller == null
          ? 0
          : _editPositionMs(_controller!.value.position.inMilliseconds);
      final int start = editDuration <= 0
          ? 0
          : playhead.clamp(0, editDuration).toInt();
      final int end = editDuration <= 0
          ? 5000
          : (start + 5000).clamp(start + 250, editDuration).toInt();
      final ImageOverlay overlay = ImageOverlay(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        sourcePath: path,
        startMs: start,
        endMs: end <= start ? start + 250 : end,
      );
      setState(() {
        _imageOverlays = <ImageOverlay>[..._imageOverlays, overlay];
        _selectedImageOverlayId = overlay.id;
      });
      await _persistImageOverlays();
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  void _deleteSelectedImageOverlay() {
    final ImageOverlay? selected = _selectedImageOverlay;
    if (selected == null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _imageOverlays = _imageOverlays
          .where((ImageOverlay o) => o.id != selected.id)
          .toList();
      _selectedImageOverlayId = null;
    });
    _persistImageOverlays();
  }

  /// The tracked point with [id], or null.
  TrackedPoint? _trackedPointById(String? id) {
    if (id == null) return null;
    for (final TrackedPoint t in _trackedPoints) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// The effective centre of an overlay attached to a tracked
  /// point at EDIT time [editMs]: its authored centre plus the
  /// path offset, where the path's clip clock maps to the edit
  /// clock through the tracked clip's position and speed. When
  /// the tracked clip is no longer on the timeline the authored
  /// centre stands (the attachment is stale, not fatal).
  ({double x, double y}) _trackedCentre(
    String? trackId,
    double x,
    double y,
    int editMs,
  ) {
    final TrackedPoint? tp = _trackedPointById(trackId);
    if (tp == null) return (x: x, y: y);
    int cursor = 0;
    for (final EditClip clip in _clips) {
      final int editDur = clip.editDurationMs;
      if (clip.sourcePath == tp.clipSourcePath &&
          clip.startMs == tp.clipStartMs) {
        final int clipMs = ((editMs - cursor) * clip.speed).round();
        final TrackPoint off = tp.offsetAt(clipMs);
        return (x: x + off.dx, y: y + off.dy);
      }
      cursor += editDur;
    }
    return (x: x, y: y);
  }

  /// The split-screen partner under EDIT time [editMs]: the
  /// (track, entry) the split is set on when its window contains
  /// the playhead, else null. Used by the stage (the split
  /// layout replaces the PiP inset in that window) and by the
  /// export (the partner's index in the composite list).
  ({int track, OverlayClip entry})? _splitPartnerAt(int editMs) {
    final SplitScreenSpec? split = _splitScreen;
    if (split == null) return null;
    if (split.trackIndex < 0 || split.trackIndex >= _vTracks.length) {
      return null;
    }
    for (final OverlayClip entry in _vTracks[split.trackIndex]) {
      if (split.matches(split.trackIndex, entry) &&
          editMs >= entry.startOffsetMs &&
          editMs < entry.endOffsetMs) {
        return (track: split.trackIndex, entry: entry);
      }
    }
    return null;
  }

  /// Runs the native point track for the target clip from the
  /// stage tap at frame fractions ([fx], [fy]): the pass tracks
  /// a template around the point across the clip's effective
  /// span; on success the path is stored as a [TrackedPoint].
  /// A lost track surfaces the native message — no path is
  /// stored.
  Future<void> _runPointTrack(double fx, double fy) async {
    if (_tracking) return;
    final int target = _speedTargetIndex;
    if (target < 0 || target >= _clips.length) return;
    final EditClip clip = _clips[target];
    final int spanMs = clip.effectiveEndMs - clip.effectiveStartMs;
    if (spanMs > 60000) {
      _showSnack(
        context,
        'Tracking works on up to 1 minute of video — this clip '
        'uses ${_formatDuration(Duration(milliseconds: spanMs))}. '
        'Trim it first.',
      );
      return;
    }
    HapticFeedback.selectionClick();
    final String operationId =
        'trk-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _tracking = true;
      _trackProgress = null;
      _trackTapMode = false;
    });
    _trackSub = _exporter.progressEvents.listen(
      (Map<Object?, Object?> event) {
        if (event['phase'] != 'track' || event['jobId'] != operationId) {
          return;
        }
        final Object? progress = event['progress'];
        if (progress is num && mounted) {
          setState(() {
            _trackProgress = progress.toDouble();
          });
        }
      },
      onError: (Object _) {},
    );
    try {
      final List<Map<String, Object?>> raw =
          await MobileVideoNative.trackPoint(
        sourcePath: clip.effectiveSourcePath,
        startMs: clip.effectiveStartMs,
        endMs: clip.effectiveEndMs,
        pointX: fx,
        pointY: fy,
        operationId: operationId,
      );
      if (!mounted) return;
      final TrackedPoint tp = TrackedPoint(
        id: '${DateTime.now().microsecondsSinceEpoch}',
        clipSourcePath: clip.sourcePath,
        clipStartMs: clip.startMs,
        pointX: fx,
        pointY: fy,
        path: <TrackPoint>[
          for (final Map<String, Object?> p in raw)
            TrackPoint(
              tMs: (p['tMs'] as num?)?.toInt() ?? 0,
              dx: (p['dx'] as num?)?.toDouble() ?? 0,
              dy: (p['dy'] as num?)?.toDouble() ?? 0,
            ),
        ],
      );
      setState(() {
        _trackedPoints = <TrackedPoint>[..._trackedPoints, tp];
      });
      await _persistTrackedPoints();
      if (mounted) {
        _showSnack(
          context,
          'Point tracked — attach an image overlay or a text to '
          'it from this panel',
        );
      }
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(context, 'Tracking failed: ${err.message ?? err.code}');
      }
    } catch (err) {
      if (mounted) {
        _showSnack(context, 'Tracking failed: $err');
      }
    } finally {
      await _trackSub?.cancel();
      _trackSub = null;
      if (mounted) {
        setState(() {
          _tracking = false;
          _trackProgress = null;
        });
      }
    }
  }

  /// Decodes the bundled Finder model (shipped as the base64
  /// text asset custom_subject_finder.onnx.b64) into the cache
  /// (once) and returns its path — the native cutout pass loads
  /// the model from a file.
  Future<String> _finderModelPath() async {
    final Directory dir = await getApplicationCacheDirectory();
    final Directory modelsDir = Directory('${dir.path}/models');
    final File file = File('${modelsDir.path}/custom_subject_finder.onnx');
    if (await file.exists() && await file.length() == 1611139) {
      return file.path;
    }
    final String encoded = await rootBundle
        .loadString('assets/models/custom_subject_finder.onnx.b64');
    final List<int> bytes =
        base64Decode(encoded.replaceAll(RegExp(r'\s'), ''));
    if (bytes.length != 1611139) {
      throw StateError(
        'Finder model decode failed: expected 1611139 bytes, '
        'got ${bytes.length}',
      );
    }
    await modelsDir.create(recursive: true);
    await file.writeAsBytes(bytes);
    return file.path;
  }

  /// Refreshes the Chroma panel's keyed still for the current
  /// target at the playhead (Android only — the still pipeline
  /// is native; on iOS the panel says the preview is Android
  /// only and the key still applies in Android exports).
  Future<void> _refreshKeyedStill() async {
    if (!Platform.isAndroid || _keyedStillBusy) return;
    final String? key = _chromaTargetKey;
    if (key == null) return;
    // Resolve the target's source, key and window position.
    String? overlayPath;
    int? keyColor;
    int tolerance = 50;
    int overlayTimeMs = 0;
    if (key.startsWith('image:')) {
      final String id = key.substring(6);
      for (final ImageOverlay o in _imageOverlays) {
        if (o.id == id) {
          overlayPath = o.sourcePath;
          keyColor = o.keyColorArgb;
          tolerance = o.keyTolerance;
          overlayTimeMs = 0;
        }
      }
    } else if (key.startsWith('video:')) {
      final List<String> parts = key.split(':');
      if (parts.length == 3) {
        final int t = int.tryParse(parts[1]) ?? -1;
        final int i = int.tryParse(parts[2]) ?? -1;
        if (t >= 0 && t < _vTracks.length && i >= 0 && i < _vTracks[t].length) {
          final OverlayClip e = _vTracks[t][i];
          overlayPath = e.sourcePath;
          keyColor = e.keyColorArgb;
          tolerance = e.keyTolerance;
          final int editMs = _controller == null
              ? e.startOffsetMs
              : _editPositionMs(
                  _controller!.value.position.inMilliseconds,
                );
          final int inside = (editMs - e.startOffsetMs)
              .clamp(0, e.durationMs)
              .toInt();
          overlayTimeMs = e.sourceInMs + inside;
        }
      }
    }
    if (overlayPath == null || keyColor == null) {
      setState(() {
        _keyedStillPath = null;
      });
      return;
    }
    final EditClip? baseClip = _playheadClip;
    if (baseClip == null) return;
    final int baseTimeMs = baseClip.effectiveStartMs +
        (_controller == null
            ? 0
            : (_controller!.value.position.inMilliseconds -
                    baseClip.effectiveStartMs)
                .clamp(0, baseClip.effectiveEndMs - baseClip.effectiveStartMs)
                .toInt());
    // The still is the base frame at exactly 720 px tall; the
    // PiP rect (35% of the frame width, bottom-right, stepped
    // per track) scales by 720 / frame height.
    final Size frameSize = _previewFrameSize();
    if (frameSize.height <= 0) return;
    final double s = 720 / frameSize.height;
    final double w = frameSize.width * 0.35 * s;
    Size? overlaySize = _sourceSizes[overlayPath];
    if (overlaySize == null) {
      final ({int durationMs, Size size})? probe =
          await _probeFile(overlayPath);
      overlaySize = probe?.size;
    }
    final double aspect = (overlaySize != null && overlaySize.height > 0)
        ? overlaySize.width / overlaySize.height
        : 16 / 9;
    final double h = w / aspect;
    final int trackIndex = key.startsWith('video:')
        ? (int.tryParse(key.split(':')[1]) ?? 0)
        : 0;
    final double margin = (10.0 + trackIndex * 12) * s;
    setState(() {
      _keyedStillBusy = true;
    });
    try {
      final String path = await MobileVideoNative.keyedStillPreview(
        basePath: baseClip.effectiveSourcePath,
        baseTimeMs: baseTimeMs,
        overlayPath: overlayPath,
        overlayTimeMs: overlayTimeMs,
        keyColorArgb: keyColor,
        keyTolerance: tolerance,
        x: frameSize.width * s - w - margin,
        y: 720 - h - margin,
        width: w,
        height: h,
      );
      if (mounted) {
        setState(() {
          _keyedStillPath = path.isEmpty ? null : path;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _keyedStillPath = null;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _keyedStillBusy = false;
        });
      }
    }
  }

  /// The frame size the preview/export geometry uses for the
  /// current edit: the export preset's fixed frame when one is
  /// chosen, else the first clip's own size (probed, else the
  /// player size).
  Size _previewFrameSize() {
    final ({int width, int height})? preset =
        _presetFrames[widget.project.exportPreset];
    if (preset != null) {
      return Size(preset.width.toDouble(), preset.height.toDouble());
    }
    if (_clips.isNotEmpty) {
      final EditClip first = _clips.first;
      final Size? size =
          _sourceSizes[first.effectiveSourcePath] ??
              _sourceSizes[first.sourcePath];
      if (size != null) return size;
    }
    final VideoPlayerController? c = _controller;
    if (c != null && c.value.isInitialized) return c.value.size;
    return const Size(1280, 720);
  }

  /// Persists the colour grade on the project.
  Future<void> _persistGrade() async {
    _pushHistory();
    widget.project.grade = _grade;
    await widget.store.update(widget.project);
  }

  /// Persists the mask-blur region on the project.
  Future<void> _persistMaskBlur() async {
    _pushHistory();
    widget.project.maskBlur = _maskBlur;
    await widget.store.update(widget.project);
  }

  /// True when anything on the Color tab changes the picture:
  /// a non-neutral grade (LUT, spatial, or geometry) or a mask
  /// region. The graded still runs while this holds.
  bool get _gradeActive => !_grade.isNeutral || _maskBlur != null;

  /// The clip under the playhead (video projects), or null.
  EditClip? get _playheadClip {
    if (widget.project.isPhoto || _clips.isEmpty) return null;
    if (_currentClipIndex < 0 || _currentClipIndex >= _clips.length) {
      return null;
    }
    return _clips[_currentClipIndex];
  }

  /// The playhead clip's Smart Continuity correction, when it
  /// carries a non-neutral one.
  GradeSettings? get _playheadClipGrade {
    final GradeSettings? g = _playheadClip?.grade;
    return (g != null && !g.isNeutral) ? g : null;
  }

  /// True when the stage should show a graded still: any grade
  /// effect, a mask, or a correction on the playhead clip.
  bool get _stillNeeded => _gradeActive || _playheadClipGrade != null;

  /// The LUT for the preview still at the playhead: the
  /// composed cube (project grade, then the playhead clip's
  /// correction) when the clip is corrected, else the project's
  /// own cube.
  List<int> _previewLut() => _lutForGrade(_grade);

  /// The preview LUT as if [g] were the project grade (the
  /// playhead clip's correction still composes on top).
  List<int> _lutForGrade(GradeSettings g) {
    final GradeSettings? clipGrade = _playheadClipGrade;
    if (clipGrade != null) {
      return buildComposedGradeLut(g, clipGrade);
    }
    return buildGradeLut(g);
  }

  /// Renders the Looks thumbnails for the frame at the playhead
  /// (once per source frame): the ungraded frame plus one graded
  /// copy per preset, through the same native LUT route as the
  /// preview still — so a thumbnail is exactly what applying the
  /// look produces. Stale generations are discarded.
  Future<void> _ensureLookThumbs() async {
    if (_looksBusy) return;
    final String? source = await _currentStillSourcePath();
    if (!mounted || source == null) return;
    if (source == _lookSource && _lookThumbs.isNotEmpty) return;
    _looksBusy = true;
    final int gen = ++_looksGen;
    try {
      final Map<String, String> made = <String, String>{};
      for (final GradeLook look in kGradeLooks) {
        if (look.id == 'original') continue;
        try {
          final List<String?> out =
              await MobileVideoGrade.applyLutToImages(
                imagePaths: <String>[source],
                lutCube: _lutForGrade(look.grade),
                lutSize: kGradeLutSize,
              );
          final String? first = out.isNotEmpty ? out.first : null;
          if (first != null) made[look.id] = first;
        } on PlatformException {
          // One look failing leaves its tile as a placeholder;
          // the rest still render.
        }
      }
      if (!mounted || gen != _looksGen) return;
      setState(() {
        _lookSource = source;
        _lookThumbs
          ..clear()
          ..addAll(made);
      });
    } finally {
      _looksBusy = false;
    }
  }

  /// Applies a preset look as ONE undoable step (the same
  /// push-then-persist shape as every other grade change).
  void _applyLook(GradeLook look) {
    if (_grade.signature == look.grade.signature) return;
    HapticFeedback.selectionClick();
    _setGrade(look.grade);
    _persistGrade();
    _showSnack(context, 'Look applied: ${look.name}');
  }

  /// The spatial spec for the preview still: the project's
  /// spatial/geometry parameters plus its mask region, or null
  /// when nothing spatial is active.
  GradeSpatial? get _previewSpatial =>
      GradeSpatial.fromMap(_grade.spatialParams(_maskBlur));

  /// The current project state as a history snapshot: the
  /// project's own JSON form, which round-trips losslessly.
  String _historySnapshot() => jsonEncode(widget.project.toJson());

  /// Pushes the PRE-edit project state onto the undo stack.
  ///
  /// Called at the top of every persist that commits a user
  /// edit — each persist writes only its own slice of the
  /// project, so at that moment the project still holds the
  /// pre-edit state — and explicitly before the flows that
  /// write the project directly (mute toggle, the imports).
  /// Consecutive identical snapshots collapse into one entry,
  /// the stack is capped at [_historyCap], and every push
  /// clears the redo stack (a new edit invalidates the undone
  /// future).
  void _pushHistory() {
    if (_restoringHistory) return;
    final String snap = _historySnapshot();
    if (_undoStack.isNotEmpty && _undoStack.last == snap) return;
    _undoStack.add(snap);
    if (_undoStack.length > _historyCap) {
      _undoStack.removeAt(0);
    }
    _redoStack.clear();
    // The undo/redo buttons read the stacks in build; ensure a
    // rebuild follows even when this push was the tail of a
    // gesture (a slider's change-end persist has no setState
    // of its own after it).
    Future.microtask(() {
      if (mounted) setState(() {});
    });
  }

  /// Undo: restore the newest snapshot, moving the current
  /// state onto the redo stack.
  Future<void> _undo() async {
    if (_undoStack.isEmpty || _restoringHistory) return;
    if (_previewingExport) {
      _showSnack(context, 'Switch back to the source to undo');
      return;
    }
    final String current = _historySnapshot();
    final String snap = _undoStack.removeLast();
    _redoStack.add(current);
    await _restoreSnapshot(snap);
  }

  /// Redo: reapply the newest undone snapshot, moving the
  /// current state back onto the undo stack.
  Future<void> _redo() async {
    if (_redoStack.isEmpty || _restoringHistory) return;
    if (_previewingExport) {
      _showSnack(context, 'Switch back to the source to redo');
      return;
    }
    final String current = _historySnapshot();
    final String snap = _redoStack.removeLast();
    _undoStack.add(current);
    await _restoreSnapshot(snap);
  }

  /// Restores one history snapshot: the project's fields are
  /// replaced from the snapshot, the editor state re-syncs from
  /// it through the same routine the load path uses, the
  /// player reloads with the playhead clamped into the
  /// restored edit, and the restored state persists. The
  /// selection does not survive a restore.
  Future<void> _restoreSnapshot(String snap) async {
    _restoringHistory = true;
    try {
      final Project restored = Project.fromJson(
        jsonDecode(snap) as Map<String, dynamic>,
      );
      final Project p = widget.project;
      final VideoPlayerController? controller = _controller;
      final int oldEditMs = (!p.isPhoto &&
              controller != null &&
              controller.value.isInitialized &&
              _clips.isNotEmpty)
          ? _editPositionMs(controller.value.position.inMilliseconds)
          : 0;
      p.name = restored.name;
      p.sourceVideoPath = restored.sourceVideoPath;
      p.thumbnailPath = restored.thumbnailPath;
      p.photoDoc = restored.photoDoc;
      p.trimStartMs = restored.trimStartMs;
      p.trimEndMs = restored.trimEndMs;
      p.segments = restored.segments;
      p.muted = restored.muted;
      p.clips = restored.clips;
      p.hasV2 = restored.hasV2;
      p.hasA2 = restored.hasA2;
      p.v2Clips = restored.v2Clips;
      p.a2Clips = restored.a2Clips;
      p.vTracks = restored.vTracks;
      p.aTracks = restored.aTracks;
      p.aTrackMuted = restored.aTrackMuted;
      p.filmstripColor = restored.filmstripColor;
      p.texts = restored.texts;
      p.exportPreset = restored.exportPreset;
      p.grade = restored.grade;
      p.maskBlur = restored.maskBlur;
      p.imageOverlays = restored.imageOverlays;
      p.particles = restored.particles;
      p.splitScreen = restored.splitScreen;
      p.trackedPoints = restored.trackedPoints;
      p.normalizeAudio = restored.normalizeAudio;
      p.beatGrid = restored.beatGrid;
      p.snapToBeat = restored.snapToBeat;
      if (p.isPhoto) {
        // Photo projects carry no player or timeline: the
        // grade mirror is the only editor state to re-sync.
        _grade = restored.grade;
        _maskBlur = restored.maskBlur;
        _gradedStillPath = null;
        _gradedStillKey = null;
        // The layer document rides the same snapshot: re-sync
        // the mirror, keep the selection if the layer still
        // exists, and re-render the composite.
        _photoDoc = restored.photoDoc;
        if (_photoDoc != null &&
            !_photoDoc!.layers
                .any((PhotoLayer l) => l.id == _selectedLayerId)) {
          _selectedLayerId = _photoDoc!.layers.isEmpty
              ? null
              : _photoDoc!.layers.last.id;
        }
        _photoPreviewKey = null;
        _schedulePhotoPreview();
      } else if (p.sourceVideoPath == null) {
        // The edit itself is gone (undoing the first import):
        // unload the player and reset the edit state to empty.
        _controller?.pause();
        _controller?.dispose();
        _controller = null;
        _loadedSourcePath = null;
        _videoReady = false;
        _videoMissing = false;
        _clips = <EditClip>[];
        _currentClipIndex = 0;
        _selectedClip = null;
        _selectedOverlay = null;
        _vTracks = <List<OverlayClip>>[];
        _aTracks = <List<OverlayClip>>[];
        _aTrackMuted = <bool>[];
        _texts = <TextItem>[];
        _selectedTextId = null;
        _imageOverlays = <ImageOverlay>[];
        _particles = <ParticleLayer>[];
        _splitScreen = null;
        _trackedPoints = <TrackedPoint>[];
        _grade = restored.grade;
        _maskBlur = restored.maskBlur;
        _gradedStillPath = null;
        _gradedStillKey = null;
        _resetTrackPlayers();
      } else {
        // The duration the clip validation needs: the known
        // probe if we have it, a fresh probe, and as a last
        // resort the clips' own furthest end (they were probed
        // when added, so they validate against it).
        int durationMs = _sourceDurationOf(p.sourceVideoPath!) ?? 0;
        if (durationMs <= 0) {
          final ({int durationMs, Size size})? probe =
              await _probeFile(p.sourceVideoPath!);
          durationMs = probe?.durationMs ?? 0;
        }
        if (durationMs <= 0 && restored.clips != null) {
          for (final EditClip c in restored.clips!) {
            if (c.endMs > durationMs) durationMs = c.endMs;
          }
        }
        _initClipsFromProject(durationMs);
        if (_clips.isNotEmpty) {
          await _loadClipAt(0, _clips.first.startMs);
          _applyMainVolume();
          if (oldEditMs > 0) {
            _seekToEditMs(oldEditMs.clamp(0, _editDurationMs).toInt());
          }
          _syncOverlayPlayers();
        }
      }
      await widget.store.update(widget.project);
    } finally {
      _restoringHistory = false;
    }
    if (mounted) setState(() {});
  }

  /// Applies one slider change to the grade: the state updates
  /// live (and the graded still re-renders, throttled); the
  /// caller persists on slider release, like the trim sliders.
  void _setGrade(GradeSettings next) {
    setState(() {
      _grade = next;
    });
    _scheduleGradedStill();
  }

  /// Master reset (the strip's Reset tile and the panel's own):
  /// every parameter back to neutral, persisted at once.
  void _resetGrade() {
    if (_grade.isNeutral) return;
    setState(() {
      _grade = const GradeSettings();
    });
    _persistGrade();
    _scheduleGradedStill();
  }

  /// The Adjust tile: opens/closes the grade slider panel.
  /// Needs media to grade — the panel is a project property,
  /// but with nothing imported there is nothing to preview.
  void _toggleGradePanel() {
    if (widget.project.sourceVideoPath == null || _videoMissing) {
      _showSnack(context, 'Import media first');
      return;
    }
    setState(() {
      _gradeOpen = !_gradeOpen;
      if (_gradeOpen) _colorPanel = null;
    });
    if (_gradeOpen) {
      _scheduleGradedStill();
      _ensureLookThumbs();
    }
  }

  /// Opens the Adjust panel focused on one group (the Clarity &
  /// Sharpen, Perspective and Color Tools tiles land here):
  /// the panel opens and the group scrolls into view.
  void _openGradePanelAt(String focus) {
    if (widget.project.sourceVideoPath == null || _videoMissing) {
      _showSnack(context, 'Import media first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _gradeOpen = true;
      _gradeFocus = focus;
      _colorPanel = null;
      _maskDrawMode = false;
    });
    _scheduleGradedStill();
    _ensureLookThumbs();
    _scrollToGradeGroup(focus);
  }

  /// Scrolls the Adjust panel so [group]'s header is visible.
  void _scrollToGradeGroup(String group) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final BuildContext? ctx = _gradeGroupKeys[group]?.currentContext;
      if (ctx != null && ctx.mounted) {
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 300),
          alignment: 0.05,
        );
      }
    });
  }

  /// Opens (or closes) one of the Color sub-panels — Mask Blur,
  /// Color Scopes, Motion Blur, LockSteady, Smart Continuity.
  /// Opening one closes Adjust and the others.
  void _toggleColorPanel(String panel) {
    if (widget.project.sourceVideoPath == null || _videoMissing) {
      _showSnack(context, 'Import media first');
      return;
    }
    if (panel != 'mask' && panel != 'scopes' && widget.project.isPhoto) {
      _showSnack(context, 'This tool works on video projects');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _colorPanel = _colorPanel == panel ? null : panel;
      if (_colorPanel != null) _gradeOpen = false;
      if (_colorPanel != 'mask') _maskDrawMode = false;
    });
    if (_colorPanel == 'scopes') _scheduleScopes();
    if (_colorPanel != null) _scheduleGradedStill();
  }

  /// Auto Grade: analyse the frame at the playhead natively and
  /// apply the heuristic's suggestion as the new grade — a
  /// starting point the sliders can then refine, and Reset
  /// undoes in one tap. Android only: the still pipeline (and
  /// the graded export) lives in the Android build for now.
  Future<void> _applyAutoGrade() async {
    if (_autoGrading) return;
    if (!Platform.isAndroid) {
      _showSnack(context, 'Auto Grade is not available in the iOS build yet');
      return;
    }
    final String? stillPath = await _currentStillSourcePath();
    if (!mounted) return;
    if (stillPath == null) {
      _showSnack(context, 'Import media first');
      return;
    }
    setState(() {
      _autoGrading = true;
    });
    try {
      final FrameAnalysis? analysis =
          await MobileVideoGrade.analyzeImage(stillPath);
      if (!mounted) return;
      if (analysis == null) {
        _showSnack(context, 'Auto Grade could not read this frame');
        return;
      }
      setState(() {
        _grade = autoGradeFromAnalysis(analysis);
        _gradeOpen = true;
        // Panel exclusivity (panel addendum, 2026-12-05):
        // opening Adjust closes any Color sub-panel — this
        // was the one path that could stack two panels
        // (Auto Grade with Smart Continuity open).
        _colorPanel = null;
        _maskDrawMode = false;
      });
      await _persistGrade();
      _scheduleGradedStill();
      if (mounted) {
        _showSnack(context, 'Auto grade applied — Reset undoes it');
      }
    } on PlatformException {
      if (mounted) {
        _showSnack(context, 'Auto Grade is not available on this build');
      }
    } finally {
      if (mounted) {
        setState(() {
          _autoGrading = false;
        });
      }
    }
  }

  /// The still the grade preview works on right now: for a
  /// photo project the photo itself (it IS the still); for a
  /// video, a freshly extracted frame at the playhead. Returns
  /// the frame's path, or null when there is nothing to grade.
  Future<String?> _currentStillSourcePath() async {
    final String? source = widget.project.sourceVideoPath;
    if (widget.project.isPhoto) {
      return (source != null && !_videoMissing) ? source : null;
    }
    final VideoPlayerController? controller = _controller;
    if (controller == null ||
        !controller.value.isInitialized ||
        _previewingExport ||
        _clips.isEmpty ||
        _currentClipIndex >= _clips.length) {
      return null;
    }
    final EditClip clip = _clips[_currentClipIndex];
    if (clip.effectiveEndMs <= clip.effectiveStartMs) return null;
    final int tsMs = controller.value.position.inMilliseconds.clamp(
      clip.effectiveStartMs,
      clip.effectiveEndMs - 1,
    );
    try {
      final List<String?> frames = await MobileVideoFrames.extractFrames(
        clip.effectiveSourcePath,
        <int>[tsMs],
        heightPx: 720,
      );
      return frames.isEmpty ? null : frames.first;
    } on PlatformException {
      return null;
    }
  }

  /// The identity of the still the stage should show graded:
  /// source + playhead + grade signature for video, source +
  /// signature for a photo. Null when no graded still applies
  /// (no grade, wrong tab, no media).
  String? _gradedStillKeyFor(String sourcePath) {
    final String maskPart = _maskBlur?.signature ?? '-';
    final String clipPart = _playheadClipGrade?.signature ?? '-';
    if (widget.project.isPhoto) {
      return 'photo|$sourcePath|${_grade.signature}|$maskPart';
    }
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return null;
    }
    final int tsMs = controller.value.position.inMilliseconds;
    return 'video|$sourcePath|$tsMs|${_grade.signature}|$maskPart'
        '|$clipPart|$_currentClipIndex';
  }

  /// Schedules a graded-still refresh, throttled: the first
  /// call arms a ~150 ms timer; calls inside the window are
  /// coalesced, so a slider drag or a scrub refreshes shortly
  /// after it settles instead of on every tick.
  void _scheduleGradedStill() {
    if (_tab != 1 || !_stillNeeded) {
      if (_gradedStillPath != null && mounted) {
        setState(() {
          _gradedStillPath = null;
          _gradedStillKey = null;
        });
      }
      return;
    }
    if (_gradeStillTimer != null) return;
    _gradeStillTimer = Timer(const Duration(milliseconds: 150), () {
      _gradeStillTimer = null;
      _refreshGradedStill();
    });
  }

  /// Produces the graded still for the current playhead + grade
  /// through the native LUT call and lays it over the stage.
  /// Results that land after the playhead or grade moved on are
  /// discarded by key.
  Future<void> _refreshGradedStill() async {
    if (!mounted || _tab != 1 || !_stillNeeded || _gradeStillBusy) {
      return;
    }
    final VideoPlayerController? controller = _controller;
    if (!widget.project.isPhoto &&
        controller != null &&
        controller.value.isPlaying) {
      // A still cannot chase a moving playhead; it lands when
      // playback pauses (the pause tick re-schedules it).
      return;
    }
    _gradeStillBusy = true;
    try {
      final String? sourcePath = await _currentStillSourcePath();
      if (!mounted || sourcePath == null) return;
      final String? key = _gradedStillKeyFor(sourcePath);
      if (key == null || key == _gradedStillKey) return;
      final List<String?> graded = await MobileVideoGrade.applyLutToImages(
        imagePaths: <String>[sourcePath],
        lutCube: _previewLut(),
        lutSize: kGradeLutSize,
        spatial: _previewSpatial,
      );
      if (!mounted) return;
      final String? path = graded.isEmpty ? null : graded.first;
      // The playhead or grade may have moved while the native
      // call ran; only keep the still if it is still the one
      // the stage needs (recompute the key from live state).
      final String? currentKey = _gradedStillKeyFor(sourcePath);
      if (path != null && currentKey == key) {
        setState(() {
          _gradedStillPath = path;
          _gradedStillKey = key;
        });
      } else if (currentKey != key) {
        _scheduleGradedStill();
      }
    } on PlatformException {
      // No grade pipeline on this build (iOS): the stage simply
      // keeps showing the live video.
    } finally {
      _gradeStillBusy = false;
    }
  }

  /// Schedules a scopes refresh, throttled like the graded
  /// still: only while the Color Scopes panel is open.
  void _scheduleScopes() {
    if (_tab != 1 || _colorPanel != 'scopes') return;
    if (_scopesTimer != null) return;
    _scopesTimer = Timer(const Duration(milliseconds: 200), () {
      _scopesTimer = null;
      _refreshScopes();
    });
  }

  /// Computes the scopes payload for the playhead frame through
  /// the native analysis call. Results that land after the
  /// playhead moved on are discarded by key, like the still's.
  ///
  /// The scopes read the frame the way the export will show
  /// it (audit F9): while a grade applies at the playhead, the
  /// still is first run through the same LUT + spatial pass
  /// the graded-still preview uses, and the scopes analyse
  /// THAT — a post-grade reading. With no grade active they
  /// read the raw frame. [_scopesGraded] records which, and
  /// the panel labels it.
  Future<void> _refreshScopes() async {
    if (!mounted || _tab != 1 || _colorPanel != 'scopes' || _scopesBusy) {
      return;
    }
    final VideoPlayerController? controller = _controller;
    if (!widget.project.isPhoto &&
        controller != null &&
        controller.value.isPlaying) {
      return;
    }
    _scopesBusy = true;
    try {
      final String? sourcePath = await _currentStillSourcePath();
      if (!mounted || sourcePath == null) return;
      final String? gradeKey = _gradedStillKeyFor(sourcePath);
      final String key = '$sourcePath|${gradeKey ?? 'raw'}';
      if (key == _scopesKey) return;
      String analyzePath = sourcePath;
      bool graded = false;
      if (_stillNeeded && gradeKey != null) {
        final List<String?> gradedStills =
            await MobileVideoGrade.applyLutToImages(
          imagePaths: <String>[sourcePath],
          lutCube: _previewLut(),
          lutSize: kGradeLutSize,
          spatial: _previewSpatial,
        );
        final String? gradedPath =
            gradedStills.isEmpty ? null : gradedStills.first;
        if (gradedPath != null) {
          analyzePath = gradedPath;
          graded = true;
        }
      }
      final ScopesData? data =
          await MobileVideoGrade.analyzeScopes(analyzePath);
      if (!mounted) return;
      setState(() {
        _scopes = data;
        _scopesKey = key;
        _scopesGraded = graded;
      });
    } on PlatformException {
      // No scopes pipeline on this build (iOS): the panel says
      // so instead of showing stale data.
      if (mounted) {
        setState(() {
          _scopes = null;
        });
      }
    } finally {
      _scopesBusy = false;
    }
  }

  /// Grades the already-extracted filmstrip frames in one batch
  /// through the same native LUT call as the stage still, so
  /// the thumbnails show the grade too. Keyed by frame path +
  /// grade signature; a grade change re-grades under the new
  /// key and the cells fall back to the raw frame meanwhile.
  void _ensureGradedFilmstripFrames(List<String?> frames) {
    if (_grade.isNeutral || !Platform.isAndroid) return;
    final String signature = _grade.signature;
    final List<String> pending = <String>[];
    for (final String? path in frames) {
      if (path == null) continue;
      final String key = '$path|$signature';
      if (!_gradedFramePaths.containsKey(key) &&
          !_gradedFrameLoading.contains(key)) {
        _gradedFrameLoading.add(key);
        pending.add(path);
      }
    }
    if (pending.isEmpty) return;
    MobileVideoGrade.applyLutToImages(
      imagePaths: pending,
      lutCube: buildGradeLut(_grade),
      lutSize: kGradeLutSize,
    ).then((List<String?> graded) {
      for (int i = 0; i < pending.length; i++) {
        final String key = '${pending[i]}|$signature';
        _gradedFrameLoading.remove(key);
        final String? path = i < graded.length ? graded[i] : null;
        if (path != null) _gradedFramePaths[key] = path;
      }
      if (mounted) setState(() {});
    }).catchError((Object _) {
      for (final String path in pending) {
        _gradedFrameLoading.remove('$path|$signature');
      }
    });
  }

  /// The selected text overlay, or null when the selection is
  /// empty or stale.
  TextItem? get _selectedText {
    final String? id = _selectedTextId;
    if (id == null) return null;
    for (final TextItem item in _texts) {
      if (item.id == id) return item;
    }
    return null;
  }

  /// Persists the extra tracks (every track's clip list). The
  /// legacy single-track fields are kept as mirrors of the FIRST
  /// track of each kind, so a project opened by an older build
  /// still shows its V2/A2.
  Future<void> _persistOverlays() async {
    _pushHistory();
    widget.project.vTracks = _vTracks
        .map((List<OverlayClip> t) => List<OverlayClip>.of(t))
        .toList();
    widget.project.aTracks = _aTracks
        .map((List<OverlayClip> t) => List<OverlayClip>.of(t))
        .toList();
    widget.project.aTrackMuted = List<bool>.of(_aTrackMuted);
    widget.project.hasV2 = _vTracks.isNotEmpty;
    widget.project.hasA2 = _aTracks.isNotEmpty;
    widget.project.v2Clips =
        _vTracks.isEmpty ? null : List<OverlayClip>.of(_vTracks.first);
    widget.project.a2Clips =
        _aTracks.isEmpty ? null : List<OverlayClip>.of(_aTracks.first);
    await widget.store.update(widget.project);
  }

  /// The trim card's Reset. With a clip selected it widens THAT
  /// clip back to its source's full range; with nothing selected
  /// it is the full timeline Reset (see [_resetClips]).
  Future<void> _resetTrim() async {
    final int? selected = _validSelectedClip;
    if (selected == null) {
      await _resetClips();
      return;
    }
    final EditClip clip = _clips[selected];
    await _probeSourceDuration(clip.sourcePath);
    final int duration = _sourceDurationOf(clip.sourcePath) ?? clip.endMs;
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == selected
              ? EditClip(
                  sourcePath: clip.sourcePath,
                  startMs: 0,
                  endMs: duration,
                  // Reset widens the RANGE; the clip's speed is a
                  // separate control (the Speed panel's 1x chip),
                  // and so is its per-part mute.
                  speed: clip.speed,
                  muted: clip.muted,
                )
              : _clips[i],
      ];
    });
    if (selected == _currentClipIndex) {
      if (clip.isReversed) {
        // Reset un-reverses (the fresh clip above carries no
        // reversedPath): reload the original source, since the
        // controller still holds the derived file.
        await _loadClipAt(selected, 0);
      } else {
        _controller?.seekTo(Duration.zero);
      }
    }
    await _persistClips();
  }

  // ------------------------------------------------------------------
  // Split + delete parts (Edit tab, timeline).
  // ------------------------------------------------------------------

  /// Splits the clip under the playhead at the playhead position.
  /// The playhead always sits inside the CURRENT clip (the one the
  /// preview is showing), so that is the clip that splits; both
  /// halves must stay at least [_minSegmentMs] long.
  void _splitAtPlayhead() {
    // With an A1 audio segment selected, Split means the
    // AUDIO split — the video is not cut (see
    // _splitAudioSegAtPlayhead). With a V1 clip selected the
    // linked behaviour below stands: picture and sound split
    // together.
    if (_validA1Sel != null) {
      _splitAudioSegAtPlayhead();
      return;
    }
    if (widget.project.isPhoto ||
        !_videoReady ||
        _videoMissing ||
        _controller == null) {
      _showSnack(context, 'Import a video first');
      return;
    }
    if (_previewingExport) {
      _showSnack(context, 'Switch back to the source to split it');
      return;
    }
    if (_clips.isEmpty) return;
    if (_clips[_currentClipIndex].isReversed ||
        _clips[_currentClipIndex].hasPreRender) {
      // A reversed or pre-rendered clip's halves would each
      // need their own derived file; rather than fake the
      // split, refuse it honestly — removing the derived render
      // restores splitting.
      _showSnack(
        context,
        _clips[_currentClipIndex].isReversed
            ? 'Un-reverse the clip to split it — a reversed clip '
                'cannot be split'
            : 'Remove the clip\'s pre-render (Motion Blur / '
                'LockSteady) to split it',
      );
      return;
    }
    int positionMs = _controller!.value.position.inMilliseconds;
    final EditClip clip = _clips[_currentClipIndex];
    // Beat snapping: with a grid and snapping on, the split
    // point snaps to a beat within 90 ms (snap_to_beat). The
    // position is on the effective clock; the grid is on the
    // edit clock — for an unspeeded, underived clip they agree,
    // and snapping is skipped when they cannot.
    final BeatGrid? grid = widget.project.beatGrid;
    if (widget.project.snapToBeat &&
        grid != null &&
        !clip.hasDerived &&
        clip.speed == 1.0) {
      positionMs = grid.snap(_editPositionMs(positionMs)) +
          clip.startMs -
          _clipStartOffset(_currentClipIndex);
    }
    if (positionMs > clip.startMs + _minSegmentMs &&
        positionMs < clip.endMs - _minSegmentMs) {
      VydraHaptics.action();
      // The A1 segmentation divides with the clip: boundaries
      // before the cut stay with the first half; the segment
      // the cut lands in divides; later boundaries re-base
      // onto the second half. (A linked split — an AUDIO-only
      // split never reaches here; see _splitAudioSegAtPlayhead.)
      final int cutSpan = positionMs - clip.startMs;
      final List<({int startMs, int endMs, bool muted})> resolved =
          clip.resolvedAudioSegs();
      final List<AudioSeg> leftSegs = <AudioSeg>[
        for (final ({int startMs, int endMs, bool muted}) s in resolved)
          if (s.endMs <= cutSpan)
            AudioSeg(endMs: s.endMs, muted: s.muted)
          else if (s.startMs < cutSpan)
            AudioSeg(endMs: cutSpan, muted: s.muted),
      ];
      final List<AudioSeg> rightSegs = <AudioSeg>[
        for (final ({int startMs, int endMs, bool muted}) s in resolved)
          if (s.endMs > cutSpan)
            AudioSeg(endMs: s.endMs - cutSpan, muted: s.muted),
      ];
      setState(() {
        _clips = <EditClip>[
          ..._clips.sublist(0, _currentClipIndex),
          EditClip(
            sourcePath: clip.sourcePath,
            startMs: clip.startMs,
            endMs: positionMs,
            audioSegs: leftSegs,
            // Both halves keep the clip's rate: a split divides
            // the source range, not the speed. They keep its
            // per-part mute too — both halves are the same part.
            // Audio settings carry over with the envelope split
            // at the cut (points after it re-base onto the
            // second half; the pump copies to both). Neither
            // half keeps the audio render: it no longer matches
            // either range.
            speed: clip.speed,
            muted: clip.muted,
            audio: clip.audio.copyWith(
              envelope: <EnvelopePoint>[
                for (final EnvelopePoint pt in clip.audio.envelope)
                  if (pt.tMs <
                      ((positionMs - clip.startMs) /
                              (clip.speed > 0 ? clip.speed : 1.0))
                          .round())
                    pt,
              ],
            ),
          ),
          EditClip(
            sourcePath: clip.sourcePath,
            startMs: positionMs,
            endMs: clip.endMs,
            audioSegs: rightSegs,
            speed: clip.speed,
            muted: clip.muted,
            audio: clip.audio.copyWith(
              envelope: <EnvelopePoint>[
                for (final EnvelopePoint pt in clip.audio.envelope)
                  if (pt.tMs >=
                      ((positionMs - clip.startMs) /
                              (clip.speed > 0 ? clip.speed : 1.0))
                          .round())
                    EnvelopePoint(
                      tMs: pt.tMs -
                          ((positionMs - clip.startMs) /
                                  (clip.speed > 0 ? clip.speed : 1.0))
                              .round(),
                      db: pt.db,
                    ),
              ],
            ),
          ),
          ..._clips.sublist(_currentClipIndex + 1),
        ];
        _selectedClip = null;
        _selectedOverlay = null;
      });
      HapticFeedback.selectionClick();
      _persistClips();
      return;
    }
    _showSnack(
      context,
      'Playhead must sit inside a clip, away from its edges, to split it',
    );
  }

  /// Deletes the timeline-selected V1 clip — including the
  /// last one: deleting it returns the project to the true
  /// empty state a new project starts in (see
  /// [_teardownToEmptyTimeline]). Deleting the clip on screen
  /// loads the one that takes its place; deleting one before
  /// it just shifts the current index. The clip's A1 audio
  /// segments ride on the clip itself, so they go with it, and
  /// the A1 selection clears with the other selections.
  void _deleteSelectedClip() {
    final int? index = _validSelectedClip;
    if (index == null) return;
    final bool wasPlaying = _controller?.value.isPlaying ?? false;
    setState(() {
      _clips = <EditClip>[
        ..._clips.sublist(0, index),
        ..._clips.sublist(index + 1),
      ];
      _selectedClip = null;
      _selectedOverlay = null;
      _a1Sel = null;
    });
    if (_clips.isEmpty) {
      _teardownToEmptyTimeline();
    } else if (index < _currentClipIndex) {
      _currentClipIndex -= 1;
    } else if (index == _currentClipIndex) {
      final int nextIndex =
          index < _clips.length ? index : _clips.length - 1;
      _loadClipAt(
        nextIndex,
        _clips[nextIndex].startMs,
        playAfter: wasPlaying,
      );
    }
    _persistClips();
  }

  /// Unloads the player and closes every clip-scoped surface
  /// after the last V1 clip leaves the timeline, landing the
  /// editor in the same state a fresh project opens in: no
  /// controller, the stage offers Import, the timeline stays
  /// hidden until media returns. The extra tracks, texts and
  /// overlays stay — deleting a clip never touched them, and
  /// their lanes return with the next import. (The undo path's
  /// empty branch in _restoreSnapshot does the same teardown
  /// for a project whose source is gone entirely.)
  void _teardownToEmptyTimeline() {
    final VideoPlayerController? controller = _controller;
    _controller = null;
    _loadedSourcePath = null;
    controller?.pause();
    controller?.dispose();
    _currentClipIndex = 0;
    setState(() {
      _videoReady = false;
      _videoMissing = false;
      _trimOpen = false;
      _speedOpen = false;
      _textOpen = false;
      _gradeOpen = false;
      _colorPanel = null;
      _audioPanel = null;
      _fxPanel = null;
      _aiPanel = null;
      _filmstripOpen = false;
      _maskDrawMode = false;
      _trackTapMode = false;
      _gradedStillPath = null;
      _gradedStillKey = null;
    });
  }

  /// Deletes the timeline-selected extra-track entry and resets
  /// that track's preview player (its loaded entry no longer
  /// exists).
  void _deleteSelectedOverlay() {
    final ({bool video, int track, int index})? selection =
        _selectedOverlay;
    if (selection == null) return;
    final List<List<OverlayClip>> tracks =
        selection.video ? _vTracks : _aTracks;
    if (selection.track < 0 || selection.track >= tracks.length) {
      setState(() {
        _selectedOverlay = null;
      });
      return;
    }
    final List<OverlayClip> entries = tracks[selection.track];
    if (selection.index < 0 || selection.index >= entries.length) {
      setState(() {
        _selectedOverlay = null;
      });
      return;
    }
    final _TrackPlayer player =
        (selection.video ? _vPlayers : _aPlayers)[selection.track];
    player.controller?.dispose();
    player.controller = null;
    player.activeIndex = -1;
    setState(() {
      tracks[selection.track] = <OverlayClip>[
        ...entries.sublist(0, selection.index),
        ...entries.sublist(selection.index + 1),
      ];
      _selectedOverlay = null;
    });
    _persistOverlays();
  }

  /// The timeline Reset. When the whole edit still draws on ONE
  /// source, Reset restores that source's full range as a single
  /// clip — the project's original state. With several sources
  /// there is no single original to restore, so Reset instead
  /// clears every clip's trim back to its own source's full range,
  /// keeping the clips and their order.
  Future<void> _resetClips() async {
    if (_clips.isEmpty) return;
    final Set<String> sources =
        _clips.map<String>((EditClip c) => c.sourcePath).toSet();
    for (final String source in sources) {
      await _probeSourceDuration(source);
    }
    if (!mounted) return;
    if (sources.length == 1) {
      final String source = sources.first;
      final int duration =
          _sourceDurationOf(source) ?? _clips.first.endMs;
      final bool needsReload = _currentClipIndex != 0 ||
          _loadedSourcePath != source ||
          _previewingExport;
      setState(() {
        _clips = <EditClip>[
          EditClip(
            sourcePath: source,
            startMs: 0,
            endMs: duration,
            // The range resets; the speed is kept from the first
            // clip (a merge into one clip cannot keep several
            // rates — the Speed panel's 1x chip resets it fully).
            // The per-part mute follows the same compromise.
            speed: _clips.first.speed,
            muted: _clips.first.muted,
          ),
        ];
        _selectedClip = null;
        _selectedOverlay = null;
      });
      // Persist BEFORE any reload: _loadVideo rebuilds the clip
      // list from the project, so the reset form must already be
      // the saved form (this also drops a reversed first clip's
      // derived file from the model before the source reloads).
      await _persistClips();
      if (needsReload) {
        await _loadVideo(source);
      } else {
        _currentClipIndex = 0;
        _controller?.seekTo(Duration.zero);
      }
    } else {
      final bool currentWasReversed =
          _currentClipIndex < _clips.length &&
              _clips[_currentClipIndex].isReversed;
      setState(() {
        _clips = _clips
            .map(
              (EditClip c) => EditClip(
                sourcePath: c.sourcePath,
                startMs: 0,
                endMs: _sourceDurationOf(c.sourcePath) ?? c.endMs,
                speed: c.speed,
                muted: c.muted,
              ),
            )
            .toList();
        _selectedClip = null;
        _selectedOverlay = null;
      });
      if (currentWasReversed) {
        // The widened clips carry no reverse: reload the current
        // clip from its original source.
        await _loadClipAt(
          _currentClipIndex,
          _clips[_currentClipIndex].startMs,
        );
      }
    }
    await _persistClips();
  }

  // ------------------------------------------------------------------
  // Export (Export tab).
  // ------------------------------------------------------------------

  /// An export profile matching the source's own frame, so a trim does
  /// not silently rescale the picture: source size (long side capped at
  /// 1920, dimensions rounded down to even), 30 fps, bitrate scaled to
  /// the frame and clamped to the plugin's valid range.
  ExportProfile _profileForSource(Size size) {
    int width = size.width.round();
    int height = size.height.round();
    if (width <= 0 || height <= 0) return ExportProfiles.landscape1080;
    final int longSide = width > height ? width : height;
    if (longSide > 1920) {
      final double scale = 1920 / longSide;
      width = (width * scale).round();
      height = (height * scale).round();
    }
    int even(int v) => v < 2 ? 2 : (v.isEven ? v : v - 1);
    width = even(width);
    height = even(height);
    final int bitrate = (width * height * 4).clamp(2000000, 16000000).toInt();
    return ExportProfile(
      id: 'source_match',
      label: 'Source size',
      width: width,
      height: height,
      frameRate: 30,
      videoBitrate: bitrate,
    );
  }

  /// Exports the edit — the V1 clips joined back to back — through
  /// the mobile_video_pro engine into
  /// documents/exports/<projectId>.mp4.
  ///
  /// Routing is consistent: an untouched single clip (one clip,
  /// full source range, not reversed) is a plain export with no
  /// edit keys, which every platform honours; ANY real edit goes
  /// out as a clips export (one clipped item per clip, each from
  /// its own EFFECTIVE source — a reversed clip contributes its
  /// derived file — concatenated). Extra audio tracks mix into
  /// the same Media3 composition. When overlay VIDEO tracks hold
  /// clips (Android), the Media3 export renders to an intermediate
  /// file and the native composite pass draws the overlays into
  /// the final file — the two passes share the one progress bar
  /// (export 0–70%, composite 70–100%).
  Future<void> _exportTrimmed({bool asJob = false}) async {
    final String? sourcePath = widget.project.sourceVideoPath;
    final VideoPlayerController? controller = _controller;
    if (_exporting) return;
    if (sourcePath == null || controller == null || _clips.isEmpty) {
      // Nothing on the timeline: refuse plainly rather than
      // silently doing nothing (the background-export button
      // stays visible on an emptied project).
      if (mounted) {
        _showSnack(context, 'Add a clip first — there is nothing to export');
      }
      return;
    }
    // Re-exporting overwrites the file the preview may be playing;
    // step back to the source first so nothing holds it open.
    if (_previewingExport) {
      await _loadVideo(sourcePath);
      if (!mounted) return;
    }
    final VideoPlayerController? active = _controller;
    if (active == null) return;
    // Shield (M5 P5): a scattered verification moment — before
    // an export, re-observe the build's signature.
    unawaited(PremiumController.instance.runShieldCheck());
    VydraHaptics.action();
    setState(() {
      _exporting = true;
      _exportProgress = null;
      _exportError = null;
    });
    // Background job (M4 Phase 3): with [asJob], the record +
    // foreground service wrap this same export; the outcome
    // locals feed the finally block, which finalizes the record
    // whatever happens — mounted or not.
    String? jobError;
    String? jobOutPath;
    if (asJob) {
      _activeJob = await _startExportJob();
    }
    // The pass-1 intermediate (overlay exports only), declared
    // out here so the finally block can always clean it up.
    String? intermediatePath;
    // The grade pass's intermediate (when the composite pass
    // still has to run after it), cleaned up the same way.
    String? gradedIntermediatePath;
    try {
      final Directory docs = await getApplicationDocumentsDirectory();
      final Directory outDir = Directory('${docs.path}/exports');
      await outDir.create(recursive: true);
      final String finalOutputPath =
          '${outDir.path}/${widget.project.id}.mp4';
      // Audio renders join the pipeline here: any clip/entry
      // whose audio settings are unrendered or dirty is rendered
      // natively BEFORE anything is written. A failed render
      // throws and the export fails with that error — an
      // approximation is never exported silently.
      await _ensureAudioRenders();
      if (!mounted) return;
      // The frame comes from the FIRST clip: the profile matches
      // its size (probed when it was added or loaded), and the
      // engine scales any later, differently-sized clips to fit.
      // A reversed first clip exports its derived file, so the
      // derived file's size wins when known.
      final EditClip firstClip = _clips.first;
      final Size profileSize =
          _sourceSizes[firstClip.effectiveSourcePath] ??
              _sourceSizes[firstClip.sourcePath] ??
              active.value.size;
      final int? firstSourceDuration =
          _sourceDurationOf(firstClip.sourcePath);
      // The text overlays for the export, clamped to the edit's
      // span (a text can outlive the edit after clips shrink);
      // windows that end up empty drop out. Any text at all
      // forces the clips route — the plain single-item path
      // carries no overlays.
      final int editDuration = _editDurationMs;
      // A tracked text's path for the export: the tracked
      // point's clip-clock samples converted onto the EDIT
      // clock through the tracked clip's position and speed,
      // bounded to ≤24 samples (the native text stepper cuts at
      // each sample, so the count is the step budget). A track
      // whose clip has left the timeline exports no path — the
      // text sits at its authored centre.
      List<Map<String, Object?>>? exportTrackPath(TextItem item) {
        final TrackedPoint? tp = _trackedPointById(item.trackId);
        if (tp == null || tp.path.isEmpty) return null;
        int cursor = 0;
        for (final EditClip clip in _clips) {
          if (clip.sourcePath == tp.clipSourcePath &&
              clip.startMs == tp.clipStartMs) {
            final int stride =
                (tp.path.length / 24).ceil().clamp(1, 1 << 30).toInt();
            return <Map<String, Object?>>[
              for (int i = 0; i < tp.path.length; i += stride)
                <String, Object?>{
                  'tMs': cursor +
                      (tp.path[i].tMs / clip.speed).round(),
                  'dx': tp.path[i].dx,
                  'dy': tp.path[i].dy,
                },
            ];
          }
          cursor += clip.editDurationMs;
        }
        return null;
      }

      final List<ExportText> exportTexts = <ExportText>[
        for (final TextItem item in _texts)
          if (item.endMs > 0 && item.startMs < editDuration)
            ExportText(
              text: item.text,
              start: Duration(
                milliseconds: item.startMs.clamp(0, editDuration).toInt(),
              ),
              end: Duration(
                milliseconds: item.endMs.clamp(0, editDuration).toInt(),
              ),
              x: item.x,
              y: item.y,
              sizeScale: item.size,
              colorArgb: item.colorArgb,
              bold: item.bold,
              animPreset: item.anim.preset,
              animDurationMs: item.anim.durationMs,
              trackPath: exportTrackPath(item),
            ),
      ].where((ExportText t) => t.end > t.start).toList();
      // The extra audio tracks for the export: each A-track's
      // entries, clamped to the edit's span (an entry can
      // outlive the edit after clips shrink; its tail is cut,
      // and an entry starting past the end drops out). Tracks
      // that end up empty are not sent — and neither is a MUTED
      // track: its own mute (see _toggleTrackMute) leaves it out
      // of the composition entirely, so it contributes nothing.
      // A muted ENTRY is skipped the same way (per-part mute):
      // the sequence builder places the remaining entries by
      // their absolute offsets, so the gap where the muted
      // entry sat keeps its timing. Any audio track at all
      // forces the clips route — the plain single-item path is
      // a one-sequence export.
      final List<ExportAudioTrack> exportAudioTracks =
          <ExportAudioTrack>[
        for (int t = 0; t < _aTracks.length; t++)
          if (!_aTrackMutedAt(t) &&
              _aTracks[t].any(
                (OverlayClip e) =>
                    !e.muted && e.startOffsetMs < editDuration,
              ))
            ExportAudioTrack(
              clips: <ExportAudioClip>[
                for (final OverlayClip e in _aTracks[t])
                  if (!e.muted && e.startOffsetMs < editDuration)
                    ExportAudioClip(
                      sourcePath: e.effectiveAudioPath,
                      startOffset:
                          Duration(milliseconds: e.startOffsetMs),
                      duration: Duration(
                        milliseconds: (e.startOffsetMs + e.durationMs >
                                    editDuration
                                ? editDuration - e.startOffsetMs
                                : e.durationMs)
                            .toInt(),
                      ),
                      sourceIn: Duration(
                        milliseconds: e.hasAudioRender ? 0 : e.sourceInMs,
                      ),
                    ),
              ],
            ),
      ];
      // The overlay VIDEO entries for the composite pass: every
      // V-track entry that starts inside the edit, lowest track
      // first (the composite draws in list order, so the highest
      // track ends up on top — the preview's stacking). Android
      // only: on iOS the pass does not exist and overlays stay
      // preview-only, as the Export card says there.
      final List<({OverlayClip entry, int track})> overlayEntries =
          <({OverlayClip entry, int track})>[];
      if (Platform.isAndroid) {
        for (int t = 0; t < _vTracks.length; t++) {
          for (final OverlayClip e in _vTracks[t]) {
            if (e.startOffsetMs < editDuration) {
              overlayEntries.add((entry: e, track: t));
            }
          }
        }
      }
      // Phase C: the composite pass also runs for image
      // overlays, particle layers and split screen, even with
      // no video overlays at all (the native pass accepts an
      // empty overlay list when particles or a split are set).
      final bool fxCompositeNeeded = Platform.isAndroid &&
          (_imageOverlays.any(
                (ImageOverlay o) =>
                    o.startMs < editDuration && o.endMs > 0,
              ) ||
              _particles.any(
                (ParticleLayer p) =>
                    p.startMs < editDuration && p.endMs > 0,
              ) ||
              _splitScreen != null);
      final bool compositeNeeded =
          overlayEntries.isNotEmpty || fxCompositeNeeded;
      // The spatial grade pass (grade round 2): when any spatial
      // op, perspective tilt, or the mask is active, a native GL
      // grade pass runs AFTER the Media3 pass and BEFORE the
      // composite pass. Android only — on iOS the spatial fields
      // cannot render (the still pipeline refuses there too), and
      // the Export card's note says the effects are Android-only
      // rather than silently dropping them... in practice the
      // iOS build is parked, so the pass simply does not run.
      final GradeSpatial? exportSpatial =
          Platform.isAndroid ? _previewSpatial : null;
      final bool gradePassNeeded = exportSpatial != null;
      // With overlays or a grade pass, pass 1 renders the
      // intermediate; the last pass writes the final path.
      final String outputPath = (compositeNeeded || gradePassNeeded)
          ? '${outDir.path}/${widget.project.id}.base.mp4'
          : finalOutputPath;
      if (compositeNeeded || gradePassNeeded) {
        intermediatePath = outputPath;
      }
      // Where the grade pass writes: the final path, unless the
      // composite pass still has to consume its output.
      final String gradeOutputPath = compositeNeeded
          ? '${outDir.path}/${widget.project.id}.graded.mp4'
          : finalOutputPath;
      if (gradePassNeeded && compositeNeeded) {
        gradedIntermediatePath = gradeOutputPath;
      }
      final bool untouchedSingle = _clips.length == 1 &&
          firstClip.startMs == 0 &&
          firstClip.reversedPath == null &&
          firstClip.speed == 1.0 &&
          // A per-clip grade (Smart Continuity) must take the
          // clips route: only there does its item get its own
          // LUT — the plain path knows only the project LUT.
          firstClip.grade == null &&
          // A per-part muted single clip must take the clips
          // route: only there does its item get the audio
          // removed — the plain path knows only the global mute.
          !firstClip.muted &&
          exportTexts.isEmpty &&
          exportAudioTracks.isEmpty &&
          firstSourceDuration != null &&
          firstClip.endMs >= firstSourceDuration;
      // The platform preset: 'source' renders at the first
      // clip's own frame; a named preset renders into its fixed
      // frame (crop-to-fill in the engine), with the profile —
      // and so the bitrate — matched to the TARGET frame.
      final ({int width, int height})? presetFrame =
          _presetFrames[widget.project.exportPreset];
      // The colour grade (M3): a non-neutral grade becomes a
      // 3D LUT that the engine applies to the whole V1
      // composition in the Media3 pass — every clip, ahead of
      // the text overlays and of the overlay composite pass,
      // composing with speed, presets and the extra tracks
      // (every timeline shape funnels through the same item
      // builder natively). Neutral sends nothing, so ungraded
      // exports are exactly what they were before.
      final List<int>? gradeLut =
          _grade.isNeutral ? null : buildGradeLut(_grade);
      final ExportConfig config = ExportConfig(
        inputPath: firstClip.effectiveSourcePath,
        outputPath: outputPath,
        profile: _profileForSource(
          presetFrame == null
              ? profileSize
              : Size(
                  presetFrame.width.toDouble(),
                  presetFrame.height.toDouble(),
                ),
        ),
        targetWidth: presetFrame?.width,
        targetHeight: presetFrame?.height,
        clips: untouchedSingle
            ? null
            : _clips
                .map<ExportClip>(
                  (EditClip c) {
                    // This clip's Smart Continuity correction,
                    // composed into a single cube with the
                    // project grade (project first, correction
                    // second) when it carries one; the native
                    // item builder then uses this cube instead
                    // of the project-wide one for this clip.
                    final GradeSettings? correction =
                        (c.grade != null && !c.grade!.isNeutral)
                            ? c.grade
                            : null;
                    return ExportClip(
                      // The EFFECTIVE source and range: a reversed
                      // clip exports its derived file, whose own
                      // clock is the span, 0-based.
                      sourcePath: c.effectiveSourcePath,
                      start: Duration(milliseconds: c.effectiveStartMs),
                      end: Duration(milliseconds: c.effectiveEndMs),
                      speed: c.speed,
                      // Per-part mute: the engine builds this
                      // clip's item with its audio removed.
                      muted: c.muted,
                      lutCube: correction == null
                          ? null
                          : buildComposedGradeLut(_grade, correction),
                      lutSize: correction == null ? null : kGradeLutSize,
                    );
                  },
                )
                .toList(),
        texts: exportTexts.isEmpty ? null : exportTexts,
        audioTracks: exportAudioTracks.isEmpty ? null : exportAudioTracks,
        lutCube: gradeLut,
        lutSize: gradeLut == null ? null : kGradeLutSize,
        // The project's mute reaches the rendered file too: a
        // muted project exports with no audio track.
        muteAudio: widget.project.muted,
      );
      // The composite pass's overlay specs, in the FINAL file's
      // pixels, mirroring the preview's geometry exactly: each
      // inset is 35% of the frame width, its height follows the
      // overlay's own aspect, and it sits in the bottom-right
      // corner stepped 10px + 12px per track index from the
      // corner — the same numbers _buildPreviewContent uses.
      final List<CompositeOverlay> compositeSpecs =
          <CompositeOverlay>[];
      // The Phase C composite extras, built alongside the specs:
      // particle layers in composite form, and the split spec
      // (its partnerIndex addresses compositeSpecs, so it is
      // resolved while the video overlays are appended).
      final List<Map<String, Object?>> compositeParticles =
          <Map<String, Object?>>[];
      Map<String, Object?>? compositeSplit;
      if (compositeNeeded) {
        final int baseW = presetFrame?.width ?? config.profile.width;
        final int baseH = presetFrame?.height ?? config.profile.height;
        for (final ({OverlayClip entry, int track}) item
            in overlayEntries) {
          Size? size = _sourceSizes[item.entry.sourcePath];
          if (size == null) {
            final ({int durationMs, Size size})? probe =
                await _probeFile(item.entry.sourcePath);
            size = probe?.size;
          }
          final double aspect =
              (size != null && size.height > 0)
                  ? size.width / size.height
                  : 16 / 9;
          final double w = baseW * 0.35;
          final double h = w / aspect;
          final double margin = 10.0 + item.track * 12;
          final int clampedDuration =
              item.entry.startOffsetMs + item.entry.durationMs >
                      editDuration
                  ? editDuration - item.entry.startOffsetMs
                  : item.entry.durationMs;
          compositeSpecs.add(
            CompositeOverlay(
              sourcePath: item.entry.sourcePath,
              startOffset:
                  Duration(milliseconds: item.entry.startOffsetMs),
              duration: Duration(milliseconds: clampedDuration),
              sourceIn: Duration(milliseconds: item.entry.sourceInMs),
              x: baseW - w - margin,
              y: baseH - h - margin,
              width: w,
              height: h,
              // The entry's chroma key, when the Chroma Key
              // panel enabled one.
              keyColorArgb: item.entry.keyColorArgb,
              keyTolerance: item.entry.keyTolerance,
            ),
          );
          // The split partner's index in this list, resolved
          // while its spec is the one just appended.
          if (_splitScreen != null &&
              _splitScreen!.matches(item.track, item.entry)) {
            compositeSplit = <String, Object?>{
              'layout': _splitScreen!.layout,
              'partnerIndex': compositeSpecs.length - 1,
            };
          }
        }
        // Image overlays, in list order AFTER the video
        // overlays — the preview's stacking (images over PiP,
        // under texts). Their geometry is centre-fraction
        // based; the native pass resolves the aspect from the
        // bitmap itself. A tracked image carries its FULL path
        // (clip-clock samples mapped onto the base clock
        // through the tracked clip's edit position and speed —
        // the GL pass evaluates it per frame, exactly).
        for (final ImageOverlay o in _imageOverlays) {
          if (o.startMs >= editDuration || o.endMs <= 0) continue;
          final int start = o.startMs.clamp(0, editDuration).toInt();
          final int end = o.endMs.clamp(0, editDuration).toInt();
          if (end <= start) continue;
          List<Map<String, Object?>>? imageTrackPath;
          final TrackedPoint? tp = _trackedPointById(o.trackId);
          if (tp != null && tp.path.isNotEmpty) {
            int cursor = 0;
            for (final EditClip clip in _clips) {
              if (clip.sourcePath == tp.clipSourcePath &&
                  clip.startMs == tp.clipStartMs) {
                imageTrackPath = <Map<String, Object?>>[
                  for (final TrackPoint p in tp.path)
                    <String, Object?>{
                      'tMs': cursor + (p.tMs / clip.speed).round(),
                      'dx': p.dx,
                      'dy': p.dy,
                    },
                ];
                break;
              }
              cursor += clip.editDurationMs;
            }
          }
          compositeSpecs.add(
            CompositeOverlay(
              kind: 'image',
              sourcePath: o.sourcePath,
              startOffset: Duration(milliseconds: start),
              duration: Duration(milliseconds: end - start),
              sourceIn: Duration.zero,
              x: o.x,
              y: o.y,
              width: o.scale,
              height: 0,
              rotationDeg: o.rotationDeg,
              opacity: o.opacity,
              keyColorArgb: o.keyColorArgb,
              keyTolerance: o.keyTolerance,
              animPreset: o.anim.preset,
              animDurationMs: o.anim.durationMs,
              trackPath: imageTrackPath,
            ),
          );
        }
        // Particle layers in composite form (windows clamped
        // to the edit like the overlays').
        for (final ParticleLayer p in _particles) {
          if (p.startMs >= editDuration || p.endMs <= 0) continue;
          final int start = p.startMs.clamp(0, editDuration).toInt();
          final int end = p.endMs.clamp(0, editDuration).toInt();
          if (end <= start) continue;
          compositeParticles.add(<String, Object?>{
            'preset': p.preset,
            'startOffsetMs': start,
            'durationMs': end - start,
            'intensity': p.intensity,
          });
        }
      }
      // One progress bar across the passes this export runs:
      // the Media3 export (its events carry no phase) fills the
      // first share, the grade pass (phase 'grade') the next,
      // the composite pass (phase 'composite') the rest.
      final double mediaShare = gradePassNeeded
          ? (compositeNeeded ? 0.5 : 0.6)
          : (compositeNeeded ? 0.7 : 1.0);
      final double gradeShare =
          gradePassNeeded ? (compositeNeeded ? 0.3 : 0.4) : 0.0;
      _progressSub = _exporter.progressEvents.listen(
        (Map<Object?, Object?> event) {
          final Object? progress = event['progress'];
          if (progress is! num || !mounted) return;
          final double p = progress.toDouble();
          setState(() {
            if (event['phase'] == 'grade') {
              _exportProgress = mediaShare + gradeShare * p;
            } else if (event['phase'] == 'composite') {
              _exportProgress =
                  mediaShare + gradeShare + (1 - mediaShare - gradeShare) * p;
            } else {
              _exportProgress = mediaShare * p;
            }
          });
          // Background job: mirror progress into the record and
          // the service's notification, throttled to ~1.5 s.
          final JobRecord? job = _activeJob;
          if (job != null) {
            final double jp = _exportProgress ?? 0;
            job.progress = jp;
            final int now = DateTime.now().millisecondsSinceEpoch;
            if (now - _jobProgressStamp > 1500) {
              _jobProgressStamp = now;
              MobileVideoJobs.update(
                text: 'Exporting your edit…',
                progress: jp,
              ).catchError((Object _) {});
              _saveJobs();
            }
          }
        },
        onError: (Object _) {},
      );
      final ExportResult result = await _exporter.export(config);
      String exportedPath = result.outputPath;
      if (gradePassNeeded) {
        // Pass 2 (of 3 when overlays follow): the native GL
        // grade pass renders the spatial grade (Effects,
        // Geometry, mask blur) over the Media3 output; its
        // audio is copied through untouched. 8-bit SDR, like
        // the composite pass — the Export card says so.
        await MobileVideoNative.gradeVideo(
          inputPath: exportedPath,
          outputPath: gradeOutputPath,
          spatial: exportSpatial!,
          operationId:
              'grd-${DateTime.now().microsecondsSinceEpoch}',
        );
        exportedPath = gradeOutputPath;
      }
      if (compositeNeeded) {
        // Final pass: the native composite draws the overlay
        // videos into the final file; the base's audio (already
        // mixed by pass 1) is copied through untouched.
        await MobileVideoNative.compositeOverlays(
          basePath: exportedPath,
          outputPath: finalOutputPath,
          overlays: compositeSpecs,
          operationId:
              'cmp-${DateTime.now().microsecondsSinceEpoch}',
          particles: compositeParticles,
          split: compositeSplit,
        );
        exportedPath = finalOutputPath;
      }
      final File outFile = File(exportedPath);
      int sizeBytes = 0;
      if (await outFile.exists()) {
        sizeBytes = await outFile.length();
      }
      if (!mounted) return;
      setState(() {
        _exportedPath = exportedPath;
        _exportedSizeBytes = sizeBytes;
        _exportError = null;
      });
      jobOutPath = exportedPath;
      _showSnack(context, 'Export ready');
    } on ExportValidationException catch (err) {
      if (mounted) {
        setState(() {
          _exportError =
              err.issues.map((ExportIssue i) => i.message).join(' ');
        });
        jobError = _exportError;
      }
    } on PlatformException catch (err) {
      if (mounted) {
        setState(() {
          _exportError = err.message ?? 'Export failed (${err.code}).';
        });
        jobError = _exportError;
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _exportError = 'Export failed: $err';
        });
        jobError = _exportError;
      }
    } finally {
      // The pass-1 intermediate never outlives the export: on
      // success the composite consumed it, on failure it is not
      // the promised output.
      final String? intermediate = intermediatePath;
      if (intermediate != null) {
        try {
          await File(intermediate).delete();
        } catch (_) {}
      }
      final String? gradedIntermediate = gradedIntermediatePath;
      if (gradedIntermediate != null) {
        try {
          await File(gradedIntermediate).delete();
        } catch (_) {}
      }
      await _progressSub?.cancel();
      _progressSub = null;
      // Background job: finalize the record + completion
      // notification regardless of mounted — the user may be
      // looking at another app right now, which is the point.
      final JobRecord? job = _activeJob;
      if (job != null) {
        _activeJob = null;
        if (jobOutPath != null) {
          await _finishExportJob(
            job,
            success: true,
            outputPath: jobOutPath,
          );
        } else if (jobError != null) {
          await _finishExportJob(
            job,
            success: false,
            error: jobError,
          );
        } else {
          // Neither a finished file nor a reported error: the
          // editor went away mid-export, so the job was
          // interrupted — the record says so, and the service
          // is still stopped with an honest notification text.
          job.status = 'interrupted';
          job.finishedAtMs = DateTime.now().millisecondsSinceEpoch;
          await _saveJobs();
          try {
            await MobileVideoJobs.finish(
              success: false,
              text: 'Stopped — the project was closed.',
            );
          } catch (_) {}
          if (mounted) setState(() {});
        }
      }
      if (mounted) {
        setState(() {
          _exporting = false;
          _exportProgress = null;
        });
      }
    }
  }

  /// Switches the preview between the source clip and the exported file.
  Future<void> _toggleExportPreview() async {
    if (_exporting) return;
    // The extra tracks belong to the edit, not the file: park
    // their players either way (the export preview's ticks don't
    // drive the sync, and returning to the source re-syncs them).
    for (final _TrackPlayer player in <_TrackPlayer>[
      ..._vPlayers,
      ..._aPlayers,
    ]) {
      player.controller?.pause();
    }
    // Show the result in the preview — switch to Edit, its home tab.
    if (_tab != 0) {
      setState(() {
        _tab = 0;
      });
    }
    if (_previewingExport) {
      final String? sourcePath = widget.project.sourceVideoPath;
      if (sourcePath != null) await _loadVideo(sourcePath);
    } else {
      final String? exportedPath = _exportedPath;
      if (exportedPath != null) {
        await _loadVideo(exportedPath, isExport: true);
      }
    }
  }

  /// Publishes the finished video export into the device
  /// Movies library (audit F2) — the same publisher call the
  /// photo export's "Save to gallery" makes; the native side
  /// routes video files to MediaStore Movies.
  Future<void> _saveExportToGallery() async {
    final String? path = _exportedPath;
    if (path == null) return;
    try {
      await MobileVideoPublisher().publishToGallery(path);
      if (mounted) {
        _showSnack(context, 'Saved to your gallery');
      }
    } catch (e) {
      if (mounted) {
        _showSnack(context, 'Gallery save failed: $e');
      }
    }
  }

  /// Opens the platform share sheet for the finished video
  /// export (audit F2), like the photo export's Share button.
  Future<void> _shareExport() async {
    final String? path = _exportedPath;
    if (path == null) return;
    try {
      await MobileVideoPublisher().shareFile(path);
    } catch (e) {
      if (mounted) {
        _showSnack(context, 'Share failed: $e');
      }
    }
  }

  String get _importStateLabel {
    if (widget.project.isPhoto) {
      if (_videoMissing) return 'Photo file not found';
      if (widget.project.sourceVideoPath != null) return 'Photo imported';
      return 'No photo yet';
    }
    if (_videoMissing) return 'Video file not found';
    if (widget.project.sourceVideoPath != null) return 'Video imported';
    return 'No video yet';
  }

  Color get _importStateColor {
    if (_videoMissing) return VydraColors.error;
    if (widget.project.sourceVideoPath != null) return VydraColors.accent;
    return VydraColors.textTertiary;
  }

  /// The editor responds to orientation. PORTRAIT is the layout
  /// the app was designed in: header and stage over the timeline,
  /// the tools strip, and the floating tab bar. LANDSCAPE splits
  /// into two columns — header + stage on the LEFT; the timeline
  /// block, the tools strip and the (still horizontal) tab bar
  /// stacked on the RIGHT, its middle scrolling when the phone
  /// is short. Same components, same behaviour, rearranged
  /// only. The Home screen does not do this.
  @override
  Widget build(BuildContext context) {
    // Vydra Pass (M5): the editor independently re-checks the
    // entitlement state (scattered verification) — a blocked
    // state replaces the editor with the block screen, exactly
    // as on the home screen. The project on disk is untouched.
    return ListenableBuilder(
      listenable: PremiumController.instance,
      builder: (BuildContext context, Widget? _) {
        final PremiumController pc = PremiumController.instance;
        if (pc.loaded && pc.statusNow().isBlocked) {
          return BlockedScreen(tamper: pc.statusNow().tamper);
        }
        return OrientationBuilder(
          builder: (BuildContext context, Orientation orientation) {
            if (orientation == Orientation.landscape) {
              return _buildLandscapeScaffold();
            }
            return _buildPortraitScaffold();
          },
        );
      },
    );
  }

  Widget _buildPortraitScaffold() {
    return Scaffold(
      extendBody: true,
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
          ),
        ),
        // bottom: false is load-bearing: the system bottom inset
        // must NOT lift the body column, or the floating glass
        // bars (tools strip, tab bar) sit that far short of the
        // screen's bottom edge over a dead band. With extendBody
        // the column runs to the true bottom edge and the bars
        // float over the page background at their set margins.
        child: SafeArea(
          bottom: false,
          child: Column(
            children: <Widget>[
              // No AnimatedSwitcher here either: the tabs' center
              // sections have different shapes (the Export tab's
              // layout differs from the editing tabs'), and a
              // cross-fade/slide between them made the stage jump
              // mid-swap. The keyed center section swaps instantly
              // — a tab change changes content with zero visible
              // shake anywhere on screen.
              Expanded(child: _buildCenterSection()),
              // Export & License swaps the strip OUT (Sheroz,
              // 2026-12-05): the export card is that tab's whole
              // working surface, so while it is up the strip
              // hides and the card's scrolling area takes the
              // strip's place, open all the way down to the tab
              // bar. Only the strip's own 96px tab-bar clearance
              // stays, as a spacer, so the card's end never
              // slides under the floating bar. The swap is
              // instant, like the center section's tab swap
              // above: the two states have different heights, so
              // the strip's internal cross-fade would resize the
              // column mid-animation and shake the stage.
              // Leaving the tab brings the strip back.
              if (_tab == 5)
                const SizedBox(height: 96)
              else
                _buildToolsStrip(),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _buildNavBar(),
    );
  }

  /// The LANDSCAPE arrangement: two columns under the same page
  /// gradient. Left: the project header and the stage, filling
  /// the height. Right: the tab's side content (the export card
  /// on the Export tab; the open tool panels + the timeline
  /// block on Edit), then the tools strip, then the tab bar —
  /// horizontal, at the bottom of the right column. The strip
  /// drops its portrait clearance here because the tab bar sits
  /// in the column flow instead of floating over the body.
  /// The landscape WORKSTATION layout (Premium Feel round,
  /// from Sheroz's desktop Aura reference): header on top;
  /// centre-left the stage; RIGHT a docked inspector column
  /// (~300-340dp) where the active tool panel lives as a
  /// full-height scrolling rail; the tools strip riding above
  /// the timeline (the cleaner option — the left edge stays
  /// the stage's, and the strip keeps its full-width row);
  /// BOTTOM the timeline spanning the full width; the glass
  /// tab bar under everything. Portrait keeps its bottom-panel
  /// system unchanged.
  Widget _buildLandscapeScaffold() {
    final double inspectorWidth =
        (MediaQuery.sizeOf(context).width * 0.34).clamp(300.0, 340.0);
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
          ),
        ),
        child: SafeArea(
          bottom: false,
          child: Column(
            children: <Widget>[
              _buildEditorHeader(),
              _buildStudioSwitcher(),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    Expanded(
                      child: Column(
                        children: <Widget>[
                          _buildStageNameRow(),
                          Expanded(child: _buildPreview(fill: true)),
                          _buildStageMetaRow(),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: inspectorWidth,
                      child: _buildInspector(),
                    ),
                  ],
                ),
              ),
              // Same Export & License swap as portrait: no
              // strip while the export card is up.
              if (_tab != 5) _buildToolsStrip(reserveNavSpace: false),
              // The timeline follows the same rule as
              // everywhere else (_showTimeline: the Edit tab
              // with a ready clip) — here it spans the width
              // under the stage, transport header included, as
              // the settled transport rule keeps it.
              if (_showTimeline) _buildTimeline(),
              _buildNavBar(),
            ],
          ),
        ),
      ),
    );
  }

  /// The docked inspector: the ONE active panel (the same
  /// _activePanel resolver as portrait — exclusivity by
  /// construction) as a full-height scrolling column in a
  /// glass dock; the colour panel reads as a grading rail
  /// there (looks, dials, wheels, sliders in one scroll). The
  /// Export tab docks its card area here instead. With no
  /// panel open, a plain hint sits in the dock — never a fake
  /// panel. The column scrolls internally, so the no-overflow
  /// rule holds in landscape too.
  Widget _buildInspector() {
    if (_tab == 5) {
      return _buildExportStage();
    }
    final ({String id, Widget panel})? active = _activePanel();
    return Container(
      margin: const EdgeInsets.fromLTRB(0, 12, 16, 4),
      decoration: BoxDecoration(
        gradient: VydraColors.glassSheen,
        color: VydraColors.glassSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: VydraColors.border),
      ),
      child: active == null
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'Pick a tool below — its panel docks here.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ),
            )
          : SingleChildScrollView(
              padding: const EdgeInsets.all(8),
              child: active.panel,
            ),
    );
  }

  /// The center section, the same on every tab: project header and
  /// the preview stage. No tool lists live here — the tools are in
  /// the strip at the bottom. On the editing tabs the stage FILLS
  /// the space down to the strip (no dead black slab under a short
  /// frame); on Edit the trim sliders pin under the stage when Trim
  /// is open. Export & License keeps its original layout — the
  /// aspect-shaped preview over the scrolling export card.
  /// The ONE tool panel to render, as (slot id, widget) —
  /// panel exclusivity BY CONSTRUCTION (panel addendum,
  /// 2026-12-05): the open-state flags are separate variables
  /// (an Adjust bool, a Color sub-panel string, three Edit-tab
  /// bools…), and however they combine, this resolver returns
  /// at most one panel, so two panels can never stack on
  /// screen. The toggle functions ALSO close their siblings
  /// (and Auto Grade, the one path that didn't, was fixed) —
  /// this is the structural backstop that makes stacking
  /// impossible even if a future toggle forgets.
  ({String id, Widget panel})? _activePanel() {
    if (_photoMode && _photoPanel != null) {
      return (id: 'photo-$_photoPanel', panel: _buildPhotoPanel());
    }
    if (_tab == 0 && _canTrim) {
      if (_trimOpen) return (id: 'trim', panel: _buildTrimCard());
      if (_speedOpen) return (id: 'speed', panel: _buildSpeedCard());
      if (_textOpen) return (id: 'text', panel: _buildTextCard());
    }
    if (_tab == 1) {
      if (_colorPanel != null) {
        return (id: 'color-$_colorPanel', panel: _buildColorPanel());
      }
      if (_gradeOpen) return (id: 'grade', panel: _buildGradeCard());
    }
    if (_tab == 2 && _fxPanel != null) {
      return (id: 'fx-$_fxPanel', panel: _buildFxPanel());
    }
    if (_tab == 3 && _audioPanel != null) {
      return (id: 'audio-$_audioPanel', panel: _buildAudioPanel());
    }
    if (_tab == 4 && _aiPanel != null) {
      return (id: 'ai-$_aiPanel', panel: _buildAiPanel());
    }
    return null;
  }

  /// Whether any tool panel is open — the flag-only mirror
  /// of [_activePanel] (builds no widgets), for layout
  /// budgeting in [_buildCenterSection].
  bool get _panelOpenCheap {
    if (_photoMode) return _photoPanel != null;
    if (_tab == 0 && _canTrim) {
      return _trimOpen || _speedOpen || _textOpen;
    }
    if (_tab == 1) return _colorPanel != null || _gradeOpen;
    if (_tab == 2) return _fxPanel != null;
    if (_tab == 3) return _audioPanel != null;
    if (_tab == 4) return _aiPanel != null;
    return false;
  }

  /// The portrait timeline's total height under the layout
  /// budget tiers, mirroring [_buildTimeline]'s own maths
  /// (lane heights by tier, the lane-scale guard included) —
  /// the center section uses it to decide whether the quick
  /// dock's cards fit under the protected stage share.
  double _timelineEstimate({required bool slim, required bool mini}) {
    final double v1 = (_filmstripOpen && !_previewingExport)
        ? (mini ? 40 : (slim ? 44 : 48))
        : (mini ? 32 : 34);
    final double text = mini ? 24 : (slim ? 27 : 30);
    final double a1 = mini ? 30 : (slim ? 32 : 34);
    final double extra = mini ? 30 : (slim ? 32 : 34);
    final double gap = (mini || slim) ? 3 : 4;
    double lanes = v1 + a1;
    int laneCount = 2;
    if (!_previewingExport) {
      lanes += text + extra * (_vTracks.length + _aTracks.length);
      laneCount += 1 + _vTracks.length + _aTracks.length;
    }
    lanes += gap * (laneCount - 1);
    final double allowance =
        MediaQuery.sizeOf(context).longestSide * 0.40;
    if (lanes > allowance) lanes = allowance;
    return (mini ? 10 : 12) + 46 + lanes + (mini ? 26 : 28);
  }

  /// One open tool panel in its shell, sized by FLEX SHARE
  /// (panel layout round + addendum, 2026-12-05): the slot
  /// and the stage split the space above the timeline by
  /// ratio — 9:11 collapsed (panel ≈45%), 3:1 expanded
  /// (panel ≈75%) — so the panel is height-bounded with
  /// internal scrolling and a RenderFlex overflow is
  /// structurally impossible: flex shares always sum to
  /// exactly the available space, on any screen. The fit is
  /// loose, so a short panel still shrink-wraps and hands
  /// the unused space back to the stage.
  Widget _panelSlot(String id, Widget panel, bool expanded) {
    return Flexible(
      flex: expanded ? 3 : 9,
      fit: FlexFit.loose,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: _PanelShell(
          key: ValueKey<String>('panel-$id'),
          expanded: expanded,
          onToggleExpand: () {
            setState(() {
              _expandedPanelId = expanded ? null : id;
            });
          },
          child: panel,
        ),
      ),
    );
  }

  Widget _buildCenterSection() {
    if (_tab == 5) {
      return Column(
        key: ValueKey<String>('tab-$_tab'),
        children: <Widget>[
          _buildEditorHeader(),
          _buildStudioSwitcher(),
          _buildPreview(),
          _buildStageInfoRow(),
          Expanded(child: _buildExportStage()),
        ],
      );
    }
    // THE LAYOUT BUDGET (layout rescue, 2026-12-05): every
    // zone in the portrait column has a fixed, known height
    // except the stage, which takes what is left — and the
    // budget protects it. The quick dock's cards are the
    // flexible zone: they render only when, after every fixed
    // zone is paid for, the stage still keeps at least ~28%
    // of the body height; otherwise the dock collapses to its
    // icon row and the stage takes the difference. Height
    // tiers (by screen height): slim under 790, mini under
    // 690 — the header, switcher, lanes and dock all slim
    // themselves on the same tiers.
    final double screenH = MediaQuery.sizeOf(context).height;
    final double bodyH = screenH - MediaQuery.paddingOf(context).top;
    final bool mini = screenH < 690;
    final bool slim = screenH < 790;
    final bool dockWanted = _tab == 0 &&
        _showTimeline &&
        !_previewingExport &&
        !_panelOpenCheap;
    double cardsHeight = 0;
    if (dockWanted) {
      final double headerH = mini ? 43 : 47;
      final double switcherH = mini ? 33 : (slim ? 37 : 41);
      const double infoH = 20;
      const double stripH = 170; // 6 gap + 68 bar + 96 nav clearance
      final double dockIconH = mini ? 45 : 47;
      final double fixed = headerH +
          switcherH +
          infoH +
          stripH +
          dockIconH +
          _timelineEstimate(slim: slim, mini: mini);
      // The cards grow the dock by 125 (5 gap + 120 cards);
      // they show only if the stage keeps its protected
      // share after paying for them.
      if (bodyH - fixed - 125 >= bodyH * 0.28) {
        cardsHeight = 120;
      }
    }
    return Column(
      key: ValueKey<String>('tab-$_tab'),
      children: <Widget>[
        _buildEditorHeader(),
        _buildStudioSwitcher(),
        Expanded(
          child: Builder(
            builder: (BuildContext context) {
              // Exactly one panel renders (exclusivity by
              // construction), and it shares the space with
              // the stage by flex ratio — the column below
              // cannot overflow in any panel state.
              final ({String id, Widget panel})? active = _activePanel();
              final bool panelExpanded =
                  active != null && _expandedPanelId == active.id;
              return Column(
                children: <Widget>[
                  Expanded(
                    flex: panelExpanded ? 1 : 11,
                    child: _buildPreview(fill: true),
                  ),
                  _buildStageInfoRow(),
                  if (active != null)
                    _panelSlot(active.id, active.panel, panelExpanded),
                  if (_showTimeline)
                    _buildTimeline(slim: slim, mini: mini),
                  if (dockWanted && active == null)
                    _buildQuickDock(cardsHeight: cardsHeight),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  /// The Export & License tab's scrolling card area under the
  /// preview.
  Widget _buildExportStage() {
    if (_photoMode) {
      // Photo workspace: the composite export card is the whole
      // surface (the video export card and the background-jobs
      // card are video machinery).
      return ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
        children: <Widget>[
          _buildPassBanner(),
          const SizedBox(height: 12),
          _buildPhotoExportCard(),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: <Widget>[
        _buildPassBanner(),
        const SizedBox(height: 12),
        _buildExportCard(),
        const SizedBox(height: 12),
        _buildBackgroundExportCard(),
      ],
    );
  }

  /// The Vydra Pass banner on the Export & License surface:
  /// the live entitlement status in plain words, one tap to
  /// the Premium screen.
  Widget _buildPassBanner() {
    return ListenableBuilder(
      listenable: PremiumController.instance,
      builder: (BuildContext context, Widget? _) {
        final PremiumController pc = PremiumController.instance;
        return InkWell(
          borderRadius: VydraRadii.cardRadius,
          onTap: () => openPremiumScreen(context),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            decoration: BoxDecoration(
              gradient: VydraColors.glassSheen,
              color: VydraColors.glassSurface,
              borderRadius: VydraRadii.cardRadius,
              border: Border.all(color: VydraColors.border),
            ),
            child: Row(
              children: <Widget>[
                const Icon(
                  Icons.workspace_premium_outlined,
                  size: 22,
                  // Vydra Pass gold — its signature colour.
                  color: Color(0xFFD9BB8E),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    pc.loaded ? pc.statusNow().statusLine : 'Vydra Pass',
                    style: const TextStyle(
                      color: VydraColors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Icon(
                  Icons.chevron_right,
                  size: 20,
                  color: VydraColors.textTertiary,
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The bottom bar as a floating glass pill (reference look): a
  /// rounded translucent bar with side and bottom margins, floating
  /// over the page (the body extends beneath it). Inside, the six
  /// MODULES.md tabs in a row — icon over always-visible label,
  /// hairline dividers between them, and the selected tab wrapped
  /// in a lighter rounded pill.
  ///
  /// Bar geometry: 6px container padding + item (6px vertical
  /// padding + 21px icon + 3px gap + up to two 10.5px label lines
  /// at 1.15 ≈ 24px + the 8px caption line) ≈ 86px, plus the
  /// 10px bottom margin — an ~96px zone at the screen's bottom
  /// edge, which the tools strip's 104px clearance covers (see
  /// _buildToolsStrip).
  Widget _buildNavBar() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: Container(
            decoration: BoxDecoration(
              gradient: VydraColors.glassSheen,
              borderRadius: BorderRadius.circular(28),
              border: Border.all(color: VydraColors.border),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: <Widget>[
                for (int i = 0; i < _activeTabs.length; i++) ...<Widget>[
                  if (i > 0)
                    Container(
                      width: 1,
                      height: 38,
                      color: VydraColors.glassDivider,
                    ),
                  Expanded(child: _buildTabItem(i)),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// One tab in the glass bar (VYDRA STUDIO round): a slim
  /// GOLD line icon over a two-line label — the tab's name,
  /// then its tiny caption (see [kTabCaptions]) — the
  /// selected one on a light pill. Unselected icons wear the
  /// ramp's deep bronze so the bar reads gold-on-black at
  /// rest, brightening to full champagne when selected; the
  /// caption sits in muted gold under the name.
  Widget _buildTabItem(int index) {
    final EditorTab tab = _activeTabs[index];
    final bool selected = index == _tab;
    final Color foreground =
        selected ? VydraColors.accent : VydraColors.textSecondary;
    final Color iconColor = selected
        ? VydraColors.accent
        : const Color(0xFFA68B63);
    final String? caption = kTabCaptions[tab.label];
    return Semantics(
      button: true,
      selected: selected,
      label: tab.label,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => _onTabSelected(index),
        child: Container(
          decoration: BoxDecoration(
            color: selected ? VydraColors.glassSelected : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(tab.icon, size: 21, color: iconColor),
              const SizedBox(height: 3),
              Text(
                tab.label,
                maxLines: 2,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10.5,
                  height: 1.15,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: foreground,
                ),
              ),
              if (caption != null) ...<Widget>[
                const SizedBox(height: 1),
                Text(
                  caption,
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 8,
                    height: 1.1,
                    fontWeight: FontWeight.w500,
                    color: selected
                        ? VydraColors.silver
                        : VydraColors.textTertiary,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _onTabSelected(int index) {
    if (index == _tab) return;
    HapticFeedback.selectionClick();
    // Don't leave audio running behind a tab switch.
    if (index != 0) _controller?.pause();
    setState(() {
      _tab = index;
      _expandedPanelId = null;
    });
    if (index == 1) {
      // Entering the Color tab: bring the graded still up for
      // the current playhead, and grade any filmstrip frames
      // already extracted so the thumbnails match too.
      _scheduleGradedStill();
      for (final List<String?> frames in _filmstripFrames.values) {
        _ensureGradedFilmstripFrames(frames);
      }
    }
  }

  bool get _canTrim =>
      !widget.project.isPhoto &&
      _videoReady &&
      !_videoMissing &&
      _clips.isNotEmpty &&
      _durationMs > 0;

  void _toggleTrim() {
    if (!_canTrim) {
      _showSnack(context, 'Import a video first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _trimOpen = !_trimOpen;
      // One panel at a time above the strip.
      if (_trimOpen) {
        _speedOpen = false;
        _textOpen = false;
      }
    });
    if (_trimOpen && !_previewingExport && _clips.isNotEmpty) {
      // Show the clip the sliders will edit: the selected clip if
      // there is one, else the first clip — at its in-point.
      final int target = _validSelectedClip ?? 0;
      final EditClip clip = _clips[target];
      _probeSourceDuration(clip.sourcePath);
      if (target == _currentClipIndex) {
        // The live controller runs on the effective clock (a
        // reversed clip's derived file is 0-based).
        _controller?.seekTo(
          Duration(milliseconds: clip.toEffectiveMs(clip.startMs)),
        );
      } else {
        _loadClipAt(target, clip.startMs);
      }
    }
  }

  Widget _buildTrimCard() {
    // One trim card for every shape of edit. The sliders bind to
    // the SELECTED clip when one is selected (its own in/out,
    // clamped to its own source); otherwise they bind to the
    // OUTER edges of the whole edit — the first clip's start and
    // the last clip's end — so Trim keeps working on any edit.
    // The card reads the clips directly; the change handlers write
    // them, so the sliders, timeline, playback and export all read
    // the same model.
    final int? selected = _validSelectedClip;
    final EditClip startClip =
        selected != null ? _clips[selected] : _clips.first;
    final EditClip endClip =
        selected != null ? _clips[selected] : _clips.last;
    // The sliders' maxima are the target clips' SOURCE durations
    // (probed on selection/open); until a probe lands, the clip's
    // known end is the max — it can narrow, just not widen yet.
    final int startMax =
        _sourceDurationOf(startClip.sourcePath) ?? startClip.endMs;
    final int endMax =
        _sourceDurationOf(endClip.sourcePath) ?? endClip.endMs;
    return _TrimCard(
      durationMs: startMax,
      endMaxMs: endMax,
      startMs: startClip.startMs.toDouble(),
      endMs: endClip.endMs.toDouble(),
      enabled: !_previewingExport,
      onStartChanged: _onTrimStartChanged,
      onEndChanged: _onTrimEndChanged,
      onChangeEnd: _persistClips,
      onReset: _resetTrim,
      note: selected != null
          ? 'Trimming clip ${selected + 1} of ${_clips.length} — '
              'Cancel the selection to trim the whole edit.'
          : _partsMode
              ? 'Trimming the start and end of your whole edit — '
                  'tap a clip on the timeline to trim just that clip.'
              : null,
      exportedDuration: (_partsMode || selected != null)
          ? Duration(milliseconds: _editDurationMs)
          : null,
    );
  }

  /// The clip the Speed panel edits: the timeline-selected clip
  /// when there is one, else the clip under the playhead (the one
  /// the preview is showing) — the same targeting Trim uses.
  int get _speedTargetIndex {
    final int? selected = _validSelectedClip;
    if (selected != null) return selected;
    if (_currentClipIndex >= 0 && _currentClipIndex < _clips.length) {
      return _currentClipIndex;
    }
    return 0;
  }

  // ------------------------------------------------------------------
  // Audio tab (DJ engine round): every tile is real. The target
  // is the selected A-track entry when one is selected, else the
  // selected / playhead V1 clip. Settings live on the model
  // (AudioSettings); the native processAudio pass bakes them
  // into a derived render. Preview approximates unrendered
  // settings live (gain at the playhead, clamped to full
  // volume); export auto-renders anything dirty and fails
  // honestly if a render fails.
  // ------------------------------------------------------------------

  String? _audioPanel;
  bool _audioBusy = false;

  /// AI Studio (M4): which AI panel is open ('session', 'match',
  /// 'thumb', 'jobs'), the plan text being edited, and the last
  /// whole-plan check — a plan only applies from a clean check.
  String? _aiPanel;
  final TextEditingController _planTextController =
      TextEditingController();
  PlanCheck? _planCheck;
  PlanEnvironment? _planEnv;
  bool _planBusy = false;
  String? _planNote;

  /// Simple Door (Phase 8): when a plan arrives from a Quick
  /// Edit card or a vydra:// link, the paste box hides and this
  /// carries its plain-words title instead — the JSON never
  /// reaches the screen in those flows.
  String? _simplePlanTitle;

  /// The Describe-your-edit box (Phase 8): the user's own
  /// words, shared to their AI app with a fixed instruction.
  final TextEditingController _askAiController =
      TextEditingController();

  /// Connect AI (Phase 8 revised): the connector-style BYOK
  /// state. The key itself is NEVER held in a field — it lives
  /// in the plugin's Keystore store and inside [_aiProvider]
  /// (which needs it to sign requests); it is never written
  /// to the project, prefs or logs.
  bool _aiConnected = false;
  bool _aiConnectBusy = false;
  String? _aiConnectNote;
  AiProvider? _aiProvider;

  /// Connect AI (Phase 8T): which provider the connect
  /// screen is set up for ('gemini' or 'openrouter'), and
  /// the OpenRouter model picked there. The ACTIVE provider
  /// once connected is [_aiProvider] itself.
  String _aiChoice = 'gemini';
  String _orModelId = OpenRouterProvider.models.first.id;
  final TextEditingController _aiKeyController =
      TextEditingController();
  final TextEditingController _aiChatController =
      TextEditingController();
  final List<_AiChatEntry> _aiChat = <_AiChatEntry>[];
  bool _aiChatBusy = false;

  // ------------------------------------------------------------------
  // Photo Editor (Phase 6): the layer document mirror, the
  // selected layer, the open photo panel, and the composite
  // preview state. The preview is rendered by the SAME native
  // compositor as the full-res export, at a small canvas size.
  // ------------------------------------------------------------------

  /// The live photo document (photo projects with a stack).
  PhotoDoc? _photoDoc;

  /// The selected layer's id (Layers panel + stage gestures).
  String? _selectedLayerId;

  /// Which photo panel is open: 'layers' | 'adjust' | 'mask' |
  /// 'text' | 'canvas' | 'double' — the panels render under the
  /// stage on the tab that owns them.
  String? _photoPanel;

  /// The last rendered composite preview file + its signature
  /// (a render only re-runs when the signature changes).
  String? _photoPreviewPath;
  String? _photoPreviewKey;
  bool _photoPreviewBusy = false;
  Timer? _photoPreviewTimer;
  int _photoRenderSeq = 0;

  /// Photo export state (Export tab).
  bool _photoExporting = false;
  String _photoExportFormat = 'jpg';
  int _photoExportQuality = 92;
  String? _photoExportedPath;
  String? _photoExportError;

  /// Mask painting (Phase 6b): the brush settings and the
  /// stroke currently being painted on the stage.
  double _maskBrushSize = 0.15;
  double _maskBrushSoftness = 0.5;
  double _maskBrushOpacity = 1.0;
  bool _maskErase = false;
  bool _showMask = false;
  List<double>? _maskStrokePoints;

  /// Double Exposure (Phase 6c): the layer the guided flow is
  /// blending in.
  String? _doubleExposureLayerId;

  /// Hold-to-compare (Phase 6f): while true the stage shows
  /// the bottom image layer's raw photo instead of the stack.
  bool _photoComparing = false;

  /// The red-tint mask overlay's raster (Phase 6b), refreshed
  /// whenever the selected layer's mask changes.
  String? _maskOverlayPath;
  String? _maskOverlayLayerId;

  /// Canvas crop (Phase 6d): true while the crop rectangle is
  /// armed on the stage from the Canvas panel.
  bool _photoCropArmed = false;

  /// The crop rectangle being dragged while armed
  /// ([left, top, right, bottom] canvas fractions).
  List<double>? _cropDraft;
  String? _cropDragMode;
  Offset _cropDragStart = Offset.zero;
  List<double>? _cropDragBase;

  /// Photo export size choice: 'full' | '2048' | '1024'
  /// (long edge cap).
  String _photoExportSize = 'full';

  /// Match This Edit (M4 Phase 2): the picked reference, its
  /// measured pattern, and its fitted tempo when one was found.
  String? _matchRefPath;
  ReferencePattern? _matchPattern;
  double? _matchTempoBpm;
  String? _matchNote;

  /// Background jobs (M4 Phase 3): every job record (all
  /// projects), and the record of the export currently running
  /// as a job in THIS editor, if any.
  final JobsStore _jobsStore = JobsStore();
  List<JobRecord> _jobs = <JobRecord>[];
  JobRecord? _activeJob;
  int _jobProgressStamp = 0;

  /// Best Thumbnail (M4 Phase 4): the top scored candidates
  /// (frame + the clip it came from) and the panel's note.
  List<({FrameScore score, int clipIndex})> _thumbCandidates =
      <({FrameScore score, int clipIndex})>[];
  String? _thumbNote;

  /// Timeline zoom (Phase 5): the lane scale in pixels per
  /// second — null fits the whole edit into the lane width (the
  /// historical behaviour). Persisted per project as a view
  /// setting (Project.timelineZoom), never in undo history.
  double? _timelinePps;

  /// A1 real-peaks cache (VYDRA STUDIO stretch): native peak
  /// buckets per clip source span, keyed 'path|startMs|endMs'.
  /// An empty list marks a span that could not be decoded —
  /// the lane draws its hashed styling for that span and never
  /// retries. Mirrors the Audio Editor's peaks pattern.
  final Map<String, List<double>> _a1Peaks = <String, List<double>>{};
  final Set<String> _a1PeaksInFlight = <String>{};

  /// Extra A-track entries' real-peaks cache (layout rescue):
  /// the same lazy native peaks as A1's, keyed the same way,
  /// so A2/A3 entries draw real mint waveforms inside their
  /// blocks instead of plain fills. Shares [_a1Peaks]' failure
  /// convention: an empty list means undecodable, hashed
  /// styling forever, no retries.
  final Map<String, List<double>> _entryPeaks = <String, List<double>>{};
  final Set<String> _entryPeaksInFlight = <String>{};
  final ScrollController _timelineScroll = ScrollController();
  bool _timelinePinching = false;
  final Map<int, Offset> _timelinePointers = <int, Offset>{};
  double? _lastPinchDistance;
  Offset? _lastPinchCentroid;

  /// The last timeline geometry _buildTimeline computed (lane
  /// viewport width + total edit ms), cached for the zoom and
  /// seek-snap helpers.
  double _tlLaneWidth = 0;
  int _tlTotalMs = 0;

  /// Stage preview zoom (Phase 5): a preview-only transform of
  /// the stage picture (pinch with two fingers, double-tap
  /// resets). Never part of the project or the export.
  double _stageScale = 1.0;
  Offset _stageOffset = Offset.zero;
  double _lastStagePinchScale = 1.0;
  Offset? _lastStageFocal;
  int _lastStageTapStamp = 0;
  Offset _lastStageTapPos = Offset.zero;

  /// Stage gesture tracking (raw-pointer, see _withStageZoom):
  /// the live pointers on the stage by id, the last pinch
  /// distance, and the one-finger pan arming state. The stage
  /// zoom/pan is driven from the raw Listener — NOT a scale
  /// recognizer — so it can never out-compete an overlay's
  /// drag in the gesture arena (the "text stuck at centre"
  /// bug: the old ScaleGestureRecognizer claimed one-finger
  /// drags that started on overlays, and at fit zoom its pan
  /// was a no-op, so the drag felt dead).
  final Map<int, Offset> _stagePointers = <int, Offset>{};
  double _stagePinchDist = 0.0;
  double _stagePanTravel = 0.0;
  bool _stagePanArmed = false;

  /// True while a stage overlay (text / image) is mid-drag:
  /// the overlay claimed the gesture, so the stage's own
  /// one-finger pan stands down for the rest of that pointer
  /// sequence. Set by the overlays' pan callbacks.
  bool _overlayDragActive = false;
  int? _envPointSel;
  String? _blendAKey;
  String? _blendBKey;
  int _blendBeats = 8;

  void _toggleAudioPanel(String panel) {
    if (_clips.isEmpty && _aTracks.every((List<OverlayClip> t) => t.isEmpty)) {
      _showSnack(context, 'Import media first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _audioPanel = _audioPanel == panel ? null : panel;
      if (_audioPanel != null) {
        _trimOpen = false;
        _speedOpen = false;
        _textOpen = false;
      }
    });
  }

  // ---------------------------------------------------------------
  // AI Studio (M4): the plan door (AI Edit Session), Match This
  // Edit, background jobs and Best Thumbnail. Plans run through
  // plan_engine.dart — the in-app port of the toolbox door —
  // against the same model the manual UI edits, as ONE history
  // entry, so one Undo reverses a whole plan.
  // ---------------------------------------------------------------

  void _toggleAiPanel(String panel) {
    if (panel != 'jobs' && widget.project.isPhoto) {
      _showSnack(context, 'This tool works on video projects');
      return;
    }
    if (panel != 'jobs' &&
        (widget.project.sourceVideoPath == null || _videoMissing)) {
      _showSnack(context, 'Import media first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _aiPanel = _aiPanel == panel ? null : panel;
      if (_aiPanel != null) {
        _trimOpen = false;
        _speedOpen = false;
        _textOpen = false;
      }
    });
  }

  /// A plan workspace built from the live editor mirrors.
  PlanWorkspace _planWorkspaceFromMirrors() {
    return PlanWorkspace(
      clips: List<EditClip>.of(_clips),
      texts: List<TextItem>.of(_texts),
      aTracks: <List<OverlayClip>>[
        for (final List<OverlayClip> t in _aTracks)
          List<OverlayClip>.of(t),
      ],
      aTrackMuted: List<bool>.of(_aTrackMuted),
      imageOverlays: List<ImageOverlay>.of(_imageOverlays),
      beatGrid: widget.project.beatGrid,
      snapToBeat: widget.project.snapToBeat,
      normalizeAudio: widget.project.normalizeAudio,
    );
  }

  /// Every file path a plan names (source / source_a / source_b,
  /// anywhere in the structure), so the checker can be told which
  /// exist and how long they run.
  Set<String> _planSources(dynamic decoded) {
    final Set<String> out = <String>{};
    void walk(dynamic v) {
      if (v is Map) {
        for (final MapEntry<dynamic, dynamic> e in v.entries) {
          if ((e.key == 'source' ||
                  e.key == 'source_a' ||
                  e.key == 'source_b') &&
              e.value is String) {
            out.add(e.value as String);
          } else {
            walk(e.value);
          }
        }
      } else if (v is List) {
        for (final dynamic item in v) {
          walk(item);
        }
      }
    }

    walk(decoded);
    return out;
  }

  Future<void> _pastePlan() async {
    final ClipboardData? data =
        await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final String text = data?.text?.trim() ?? '';
    if (text.isEmpty) {
      _showSnack(context, 'The clipboard is empty');
      return;
    }
    setState(() {
      _planTextController.text = text;
      _planCheck = null;
      _planEnv = null;
      _planNote = 'Plan pasted — check it before applying.';
    });
  }

  // ------------------------------------------------------------------
  // Simple Door (Phase 8): the plan JSON stays invisible to
  // normal users. Quick Edit cards and vydra:// links both load
  // a plan into the SAME checker the paste flow uses — the user
  // sees the plain-words preview and taps Apply; one Undo
  // reverses the whole plan, exactly like a pasted plan.
  // ------------------------------------------------------------------

  /// Loads [planJson] as a simple plan titled [title] and runs
  /// the shared checker. The paste box hides while a simple
  /// plan is loaded (see [_simplePlanTitle]).
  Future<void> _loadSimplePlan(String title, String planJson) async {
    setState(() {
      _simplePlanTitle = title;
      _planTextController.text = planJson;
      _planCheck = null;
      _planEnv = null;
      _planNote = null;
    });
    await _checkPlan();
  }

  /// Backs out of a simple plan to the paste box, untouched.
  void _clearSimplePlan() {
    setState(() {
      _simplePlanTitle = null;
      _planTextController.clear();
      _planCheck = null;
      _planEnv = null;
      _planNote = null;
    });
  }

  /// Consumes a pending vydra://plan link from the plugin's
  /// stash, if one is waiting, and shows it in the AI Studio
  /// session panel.
  Future<void> _takePendingPlanLink() async {
    final String? link =
        await MobileVideoPublisher().takePendingPlanLink();
    if (link == null || !mounted) return;
    _loadPlanLink(link);
  }

  /// Decodes a vydra://plan?d=... link into plan JSON and loads
  /// it through the same checker as every other plan. Any
  /// problem lands as a plain note in the panel — never a
  /// crash, never a silent drop.
  void _loadPlanLink(String link) {
    String? json;
    String? problem;
    try {
      final Uri uri = Uri.parse(link.trim());
      final String? d = uri.queryParameters['d'];
      if (uri.scheme != 'vydra' || uri.host != 'plan') {
        problem = 'That link is not a Vydra edit link.';
      } else if (d == null || d.isEmpty) {
        problem = 'That edit link is missing its edit.';
      } else if (d.length > 16384) {
        problem = 'That edit link is too long to trust — ask '
            'your AI to keep the plan shorter.';
      } else {
        // base64url, padding optional; tolerate a standard
        // base64 alphabet and stray whitespace too.
        String padded = d
            .replaceAll(RegExp(r'\s'), '')
            .replaceAll('+', '-')
            .replaceAll('/', '_');
        while (padded.length % 4 != 0) {
          padded += '=';
        }
        json = utf8.decode(base64Url.decode(padded));
      }
    } catch (_) {
      problem = 'That link did not contain a readable edit.';
    }
    setState(() {
      _tab = 4;
      _aiPanel = 'session';
    });
    if (json == null) {
      setState(() {
        _planNote = '$problem If your AI sent a block of text '
            'instead of a link, copy the whole reply and use '
            'Paste a plan below.';
      });
      return;
    }
    _loadSimplePlan('An edit from your AI', json);
  }

  /// One plan step in the door's format.
  Map<String, dynamic> _doorStep(
          String action, Map<String, dynamic> args) =>
      <String, dynamic>{
        'action': action,
        'args': args,
        'reason': 'Quick edit',
      };

  /// A set_grade step for every clip on V1 — quick edits work
  /// on the whole video, not just the first clip.
  List<Map<String, dynamic>> _allClipsGrade(
          Map<String, dynamic> grade) =>
      <Map<String, dynamic>>[
        for (int i = 0; i < _clips.length; i++)
          _doorStep('set_grade', <String, dynamic>{
            'index': i,
            'grade': grade,
          }),
      ];

  /// Runs a Quick Edit card: build its plan from the clips as
  /// they are right now, then load it through the checker.
  void _runQuickEdit(
      String title, List<Map<String, dynamic>> Function() build) {
    if (_planBusy) return;
    if (_clips.isEmpty) {
      _showSnack(context,
          'Add a clip first — quick edits work on your video.');
      return;
    }
    final List<Map<String, dynamic>> steps = build();
    if (steps.isEmpty) {
      _showSnack(context, 'That edit needs a longer clip.');
      return;
    }
    _loadSimplePlan(
        title, jsonEncode(<String, dynamic>{'steps': steps}));
  }

  /// "Title at the start": the project name as a caption over
  /// the opening seconds (clamped to the edit's length so the
  /// checker never has to refuse it on a short video).
  List<Map<String, dynamic>> _titleSteps() {
    final int totalMs =
        _clips.fold<int>(0, (int a, EditClip c) => a + c.durationMs);
    if (totalMs <= 0) return const <Map<String, dynamic>>[];
    final double endSec = totalMs < 3000 ? totalMs / 1000.0 : 3.0;
    final String name = widget.project.name.trim();
    return <Map<String, dynamic>>[
      _doorStep('add_text', <String, dynamic>{
        'text': name.isEmpty ? 'My Video' : name,
        'start': 0,
        'end': endSec,
        'position': 'center',
        'font_size': 64,
        'color': '#FFFFFF',
      }),
    ];
  }

  /// "Warm + fade in/out": a warm grade on every clip, the
  /// sound easing in on the first clip and out on the last.
  List<Map<String, dynamic>> _warmFadeSteps() {
    final List<Map<String, dynamic>> steps =
        _allClipsGrade(<String, dynamic>{
      'temperature': 0.3,
      'vibrance': 0.2,
      'saturation': 1.05,
    });
    if (_clips.length == 1) {
      steps.add(_doorStep('set_fades', <String, dynamic>{
        'index': 0,
        'fade_in_ms': 600,
        'fade_out_ms': 900,
      }));
    } else if (_clips.length > 1) {
      steps.add(_doorStep('set_fades', <String, dynamic>{
        'index': 0,
        'fade_in_ms': 600,
        'fade_out_ms': 0,
      }));
      steps.add(_doorStep('set_fades', <String, dynamic>{
        'index': _clips.length - 1,
        'fade_in_ms': 0,
        'fade_out_ms': 900,
      }));
    }
    return steps;
  }

  /// "Calm and quiet": muted colours on every clip, softer
  /// sound on every clip.
  List<Map<String, dynamic>> _calmSteps() {
    return <Map<String, dynamic>>[
      ..._allClipsGrade(<String, dynamic>{
        'saturation': 0.55,
        'contrast': 0.92,
      }),
      for (int i = 0; i < _clips.length; i++)
        _doorStep('set_volume', <String, dynamic>{
          'index': i,
          'volume': 0.7,
        }),
    ];
  }

  /// Describe-your-edit: share a fixed instruction plus the
  /// user's words to whichever AI app they pick. The
  /// instruction asks for ONLY a vydra:// plan link back, and
  /// states the plan format and its limits plainly (the AI
  /// cannot see the video, so per-clip steps use index 0 and
  /// text stays inside the first 3 seconds; Vydra's checker
  /// shows the user every step before anything applies).
  Future<void> _askMyAi() async {
    final String ask = _askAiController.text.trim();
    if (ask.isEmpty) {
      _showSnack(context, 'First say what you want to change');
      return;
    }
    final String text = 'You are helping me edit a video in '
        'the Vydra app. Turn my request below into a Vydra '
        'edit plan.\n\n'
        'Reply with ONLY a link in exactly this form, and '
        'nothing else:\n'
        'vydra://plan?d=<DATA>\n'
        '<DATA> is the plan JSON encoded as base64url '
        '(URL-safe alphabet, no padding needed).\n\n'
        'The plan JSON is a list of steps: '
        '[{"action": "...", "args": {...}, "reason": "..."}]\n'
        'Keep it to at most 6 steps, with the fewest steps '
        'that do the job. You cannot see my video: you do not '
        'know how many clips it has or how long it is, so use '
        'index 0 for per-clip steps and keep any text inside '
        'the first 3 seconds.\n\n'
        'Actions you may use:\n'
        '- set_grade: args {"index": 0, "grade": {...}}. Grade '
        'keys: exposure (-3 to 3), contrast (0 to 2, 1 = '
        'unchanged), saturation (0 to 3, 1 = unchanged), '
        'temperature, tint, highlights, shadows, whites, '
        'blacks, vibrance, brilliance (all -1 to 1), fade, '
        'vignette, grain (0 to 1).\n'
        '- set_fades: args {"index": 0, "fade_in_ms": 600, '
        '"fade_out_ms": 900} — audio fades in milliseconds.\n'
        '- add_text: args {"text": "...", "start": 0, '
        '"end": 3, "position": "bottom", "font_size": 56, '
        '"color": "#FFFFFF"} — start and end in seconds; '
        'position is top, center or bottom.\n'
        '- set_normalize: args {"enabled": true} — evens out '
        'the loudness.\n'
        '- set_volume: args {"index": 0, "volume": 1.2} — '
        '0 to 2, 1 = unchanged.\n'
        '- set_speed: args {"index": 0, "speed": 1.25} — '
        '0.25 to 4.\n\n'
        'My request: $ask';
    try {
      await MobileVideoPublisher().shareText(text);
    } catch (e) {
      _showSnack(context, 'Sharing failed — $e');
    }
  }

  // ------------------------------------------------------------------
  // Connect AI (Phase 8 revised): connector-style BYOK. The
  // user pastes their own API key (Gemini in 8R, OpenRouter
  // added in 8T); one tiny real
  // request tests it; only a passing key is stored (in the
  // plugin's Keystore-backed store). The chat box then talks
  // to the provider directly from this phone — no Vydra
  // server, no logging — and any plan in a reply is extracted
  // silently into an "Apply this edit" button that runs the
  // SAME check preview as every other door entry.
  // ------------------------------------------------------------------

  /// Restores the connection state from the key store: a
  /// stored key means "connected" (the key was tested when
  /// it was saved). Gemini is checked first, then
  /// OpenRouter (with its stored model).
  Future<void> _loadAiConnection() async {
    final AiKeyStore store = AiKeyStore();
    final String? gkey = await store.readKey('gemini');
    if (!mounted) return;
    if (gkey != null && gkey.isNotEmpty) {
      setState(() {
        _aiProvider = GeminiProvider(gkey);
        _aiConnected = true;
      });
      return;
    }
    final String? okey = await store.readKey('openrouter');
    if (!mounted) return;
    if (okey != null && okey.isNotEmpty) {
      final String? model = await store.readKey('openrouter_model');
      if (!mounted) return;
      setState(() {
        _aiProvider = OpenRouterProvider(
          okey,
          (model == null || model.isEmpty)
              ? OpenRouterProvider.models.first.id
              : model,
        );
        _aiConnected = true;
      });
    }
  }

  /// Paste button (Phase 8S): reads the clipboard ONLY when
  /// tapped — never in the background, never on resume. If
  /// the clipboard holds something that looks like a key (one
  /// long line, no spaces), the connection test runs straight
  /// away: on success the key is saved and the chat appears;
  /// on failure the pasted text stays in the field to fix.
  /// Anything else just fills the field.
  Future<void> _pasteAiKey() async {
    if (_aiConnectBusy) return;
    final ClipboardData? data =
        await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final String text = (data?.text ?? '').trim();
    if (text.isEmpty) {
      setState(() => _aiConnectNote =
          'Nothing to paste — copy your key first, then come '
          'back and tap Paste.');
      return;
    }
    _aiKeyController.text = text;
    _aiKeyController.selection =
        TextSelection.collapsed(offset: text.length);
    final bool looksLikeKey =
        text.length >= 20 && !text.contains(RegExp(r'\s'));
    if (looksLikeKey) {
      await _testAiConnection();
    } else {
      setState(() => _aiConnectNote =
          'That doesn\'t look like a key — a key is one long '
          'line with no spaces. Copy it again, or fix it here '
          'and tap Test & Connect.');
    }
  }

  /// Test & Connect: one tiny real request with the pasted
  /// key, against the provider picked on the connect screen
  /// (and, for OpenRouter, the picked model). Only on
  /// success is the key stored and the chat unlocked — a bad
  /// key is never saved.
  Future<void> _testAiConnection() async {
    final String key = _aiKeyController.text.trim();
    if (key.isEmpty) {
      setState(() => _aiConnectNote = 'Paste your key first.');
      return;
    }
    setState(() {
      _aiConnectBusy = true;
      _aiConnectNote = null;
    });
    final AiProvider probe = _aiChoice == 'openrouter'
        ? OpenRouterProvider(key, _orModelId)
        : GeminiProvider(key);
    try {
      await probe.testConnection();
    } on AiChatException catch (e) {
      if (!mounted) return;
      setState(() {
        _aiConnectBusy = false;
        _aiConnectNote = e.message;
      });
      return;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _aiConnectBusy = false;
        _aiConnectNote = 'Your AI couldn\'t be reached — '
            'check the connection and try again.';
      });
      return;
    }
    final AiKeyStore store = AiKeyStore();
    await store.saveKey(probe.id, key);
    if (probe is OpenRouterProvider) {
      await store.saveKey('openrouter_model', probe.model);
    }
    if (!mounted) return;
    setState(() {
      _aiConnectBusy = false;
      _aiConnected = true;
      _aiProvider = probe;
      _aiConnectNote = null;
      _aiKeyController.clear();
    });
    final String? warning =
        probe is OpenRouterProvider ? probe.testWarning : null;
    _showSnack(context,
        warning ?? 'Connected — ${probe.displayName} is ready.');
  }

  /// Disconnect: wipe the active provider's stored key (and
  /// OpenRouter's stored model) and the whole chat.
  Future<void> _disconnectAi() async {
    final AiKeyStore store = AiKeyStore();
    final String pid = _aiProvider?.id ?? 'gemini';
    // Vydra AI has no key on the phone — nothing to wipe.
    if (pid != 'vydra') {
      await store.deleteKey(pid);
      if (pid == 'openrouter') {
        await store.deleteKey('openrouter_model');
      }
    }
    if (!mounted) return;
    setState(() {
      _aiConnected = false;
      _aiProvider = null;
      _aiChat.clear();
      _aiChatController.clear();
      _aiConnectNote = pid == 'vydra'
          ? 'Disconnected from Vydra AI.'
          : 'Disconnected — your key was wiped from this phone.';
    });
  }

  /// A compact, truthful summary of the open project for the
  /// AI: clip count, per-clip durations, the total, existing
  /// captions — so plans use real indices and timings.
  String _projectSummary() {
    if (_clips.isEmpty) {
      return 'The project has no clips yet — plans will be '
          'refused until a clip exists.';
    }
    final StringBuffer b = StringBuffer(
        'The project has ${_clips.length} clip(s) on the main '
        'track (indices are 0-based):');
    for (int i = 0; i < _clips.length; i++) {
      b.write(' clip $i runs '
          '${(_clips[i].durationMs / 1000).toStringAsFixed(1)}s;');
    }
    b.write(' the whole edit is '
        '${(_editDurationMs / 1000).toStringAsFixed(1)}s long.');
    if (_texts.isNotEmpty) {
      b.write(' It already has ${_texts.length} caption(s):');
      for (final TextItem t in _texts.take(5)) {
        b.write(' "${t.text}" '
            '(${(t.startMs / 1000).toStringAsFixed(1)}s–'
            '${(t.endMs / 1000).toStringAsFixed(1)}s);');
      }
    }
    b.write(' Audio normalization is '
        '${widget.project.normalizeAudio ? 'on' : 'off'}.');
    return b.toString();
  }

  /// The system instruction for the connected chat: the door's
  /// plan format and rules, plus the project summary.
  String _aiSystemInstruction() {
    return 'You are the editing assistant inside the Vydra '
        'video editor, chatting with the user. ${_projectSummary()}\n\n'
        'When the user asks for an edit, reply with one short '
        'friendly sentence, then the plan as a JSON code block, '
        'and nothing after the block. Plan format: {"steps": '
        '[{"action": "...", "args": {...}, "reason": "..."}]} '
        '— at most 6 steps. Use the real clip indices and '
        'durations from the summary above.\n\n'
        'Actions you may use:\n'
        '- set_grade: args {"index": 0, "grade": {...}}. Grade '
        'keys: exposure (-3 to 3), contrast (0 to 2, 1 = '
        'unchanged), saturation (0 to 3, 1 = unchanged), '
        'temperature, tint, highlights, shadows, whites, '
        'blacks, vibrance, brilliance (all -1 to 1), fade, '
        'vignette, grain (0 to 1).\n'
        '- set_fades: args {"index": 0, "fade_in_ms": 600, '
        '"fade_out_ms": 900} — audio fades in milliseconds.\n'
        '- add_text: args {"text": "...", "start": 0, '
        '"end": 3, "position": "bottom", "font_size": 56, '
        '"color": "#FFFFFF"} — start and end in seconds; '
        'position is top, center or bottom.\n'
        '- set_normalize: args {"enabled": true}.\n'
        '- set_volume: args {"index": 0, "volume": 1.2} — '
        '0 to 2, 1 = unchanged.\n'
        '- set_speed: args {"index": 0, "speed": 1.25} — '
        '0.25 to 4.\n'
        '- trim_clip: args {"index": 0, "start": 0, '
        '"end": 5} — start and end in seconds.\n'
        '- remove_clip: args {"index": 0}.\n\n'
        'Plans cannot add transitions, per-clip fit or looks, '
        'or DJ blends, and must never invent file paths. If '
        'the user is just chatting or asking a question, '
        'answer in plain words with NO plan and NO code block.';
  }

  /// Extracts a plan from an AI reply, silently. Returns the
  /// words to show (with any JSON removed) and the plan JSON
  /// when one validated. A reply whose JSON-looking part does
  /// not validate never reaches the screen raw — the user
  /// gets a plain note instead.
  ({String text, String? planJson}) _extractPlan(String reply) {
    String? candidate;
    int spanStart = -1;
    int spanEnd = -1;
    final RegExp fenced =
        RegExp(r'```(?:json)?\s*([\s\S]*?)```');
    final Match? fm = fenced.firstMatch(reply);
    if (fm != null) {
      candidate = fm.group(1);
      spanStart = fm.start;
      spanEnd = fm.end;
    } else {
      final int openBrace = reply.indexOf('{');
      final int openList = reply.indexOf('[');
      final int open = openBrace < 0
          ? openList
          : (openList < 0 ? openBrace : math.min(openBrace, openList));
      if (open >= 0) {
        final int close =
            math.max(reply.lastIndexOf('}'), reply.lastIndexOf(']'));
        if (close > open) {
          candidate = reply.substring(open, close + 1);
          spanStart = open;
          spanEnd = close + 1;
        }
      }
    }
    if (candidate == null) {
      return (text: reply.trim(), planJson: null);
    }
    // Only a candidate that actually talks about plan steps
    // counts as a plan attempt — a stray brace in prose is
    // left exactly as the AI wrote it.
    if (!candidate.contains('"action"') &&
        !candidate.contains('"steps"')) {
      return (text: reply.trim(), planJson: null);
    }
    final String clean = (reply.substring(0, spanStart) +
            reply.substring(spanEnd))
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
    final String? valid = _validatePlanJson(candidate.trim());
    if (valid != null) {
      return (
        text: clean.isEmpty
            ? 'Here\'s the edit you asked for — check it '
                'below, then tap Apply.'
            : clean,
        planJson: valid,
      );
    }
    return (
      text: clean.isEmpty
          ? 'Your AI sent an edit Vydra couldn\'t read — try '
              'asking again in different words.'
          : '$clean\n\n(Your AI also sent an edit Vydra '
              'couldn\'t read — try asking again.)',
      planJson: null,
    );
  }

  /// Shape-checks a candidate plan: a list of steps, or an
  /// object with a steps list, where every step is an object
  /// with an action string. Returns the JSON to hand to the
  /// door (bare lists are wrapped), or null.
  String? _validatePlanJson(String raw) {
    try {
      final dynamic decoded = jsonDecode(raw);
      bool stepsOk(dynamic steps) {
        if (steps is! List || steps.isEmpty) return false;
        for (final dynamic s in steps) {
          if (s is! Map || s['action'] is! String) return false;
        }
        return true;
      }

      if (decoded is List && stepsOk(decoded)) {
        return jsonEncode(<String, dynamic>{'steps': decoded});
      }
      if (decoded is Map && stepsOk(decoded['steps'])) {
        return raw;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Sends the chat box's current words to the connected AI
  /// and appends its reply — with any plan extracted into an
  /// Apply button, and any failure as a plain chat message.
  Future<void> _sendAiChat() async {
    final AiProvider? provider = _aiProvider;
    final String text = _aiChatController.text.trim();
    if (provider == null || text.isEmpty || _aiChatBusy) return;
    setState(() {
      _aiChat.add(_AiChatEntry(fromUser: true, text: text));
      _aiChatController.clear();
      _aiChatBusy = true;
    });
    List<AiChatMessage> history = <AiChatMessage>[
      for (final _AiChatEntry e in _aiChat)
        if (!e.isError)
          AiChatMessage(fromUser: e.fromUser, text: e.text),
    ];
    if (history.length > 12) {
      history = history.sublist(history.length - 12);
    }
    try {
      final String reply = await provider.chat(
        systemInstruction: _aiSystemInstruction(),
        history: history,
      );
      if (!mounted) return;
      final ({String text, String? planJson}) parsed =
          _extractPlan(reply);
      setState(() {
        _aiChatBusy = false;
        _aiChat.add(_AiChatEntry(
          fromUser: false,
          text: parsed.text,
          planJson: parsed.planJson,
        ));
      });
    } on AiChatException catch (e) {
      if (!mounted) return;
      setState(() {
        _aiChatBusy = false;
        _aiChat.add(_AiChatEntry(
            fromUser: false, text: e.message, isError: true));
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _aiChatBusy = false;
        _aiChat.add(_AiChatEntry(
          fromUser: false,
          text: 'Your AI couldn\'t be reached — check the '
              'key or connection and try again.',
          isError: true,
        ));
      });
    }
  }

  /// "Apply this edit" under a chat reply: the extracted plan
  /// goes through the SAME check preview as every other door
  /// entry, in the AI Edit Session panel.
  void _applyChatPlan(_AiChatEntry entry) {
    final String? planJson = entry.planJson;
    if (planJson == null) return;
    setState(() {
      _tab = 4;
      _aiPanel = 'session';
    });
    _loadSimplePlan('An edit from your AI', planJson);
  }

  /// Checks the plan text end to end (the door's propose_plan):
  /// every source probed, every step validated in order against
  /// a throwaway copy of the edit. Nothing about the project
  /// changes here.
  Future<void> _checkPlan() async {
    if (_planBusy) return;
    final String text = _planTextController.text.trim();
    if (text.isEmpty) {
      setState(() {
        _planCheck = null;
        _planNote = 'Paste a plan first.';
      });
      return;
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException catch (e) {
      setState(() {
        _planCheck = PlanCheck(
          steps: const <PlanStep>[],
          outcomes: const <PlanStepOutcome>[],
          effects: const <PlanEffect>[],
          parseError: 'That text is not valid JSON (${e.message}).',
        );
        _planNote = null;
      });
      return;
    }
    setState(() {
      _planBusy = true;
      _planNote = null;
    });
    final PlanEnvironment env = PlanEnvironment();
    final Set<String> sources = _planSources(decoded);
    for (final EditClip c in _clips) {
      sources.add(c.sourcePath);
    }
    for (final String source in sources) {
      bool exists = false;
      try {
        exists = await File(source).exists();
      } catch (_) {
        exists = false;
      }
      if (!exists) continue;
      env.existingFiles.add(source);
      await _probeFile(source);
      final int? d = _sourceDurationOf(source);
      if (d != null && d > 0) env.sourceDurationsMs[source] = d;
    }
    if (!mounted) return;
    final PlanCheck check =
        checkPlan(decoded, _planWorkspaceFromMirrors(), env);
    setState(() {
      _planCheck = check;
      _planEnv = env;
      _planBusy = false;
    });
  }

  /// Applies the checked plan (the door's apply_plan): ONE
  /// history entry pushed before the first change; the pure
  /// steps re-run on a live workspace while the recorded device
  /// effects (media copies, beat analysis, LockSteady renders)
  /// run around them. A failure stops the plan there — the
  /// steps that landed stay, as that one entry, and the panel
  /// says so plainly. Returns true when the whole plan landed.
  Future<bool> _applyPlan() async {
    final PlanCheck? check = _planCheck;
    final PlanEnvironment? env = _planEnv;
    if (_planBusy || check == null || env == null || !check.allOk) {
      return false;
    }
    if (_exporting || _preRendering) {
      _showSnack(
          context, 'Wait for the current render or export to finish');
      return false;
    }
    // Vydra Pass gate — feature level (audit F4): AI Edit
    // Session and Match This Edit are themselves two of the
    // five Pass features, and every apply path for both panels
    // funnels through this method (the session panel's Apply
    // buttons; the Match background route; a Match pattern
    // otherwise lands in this same panel). So applying ANY
    // plan here needs a live Pass or an open trial window —
    // the same derivation the step gate below uses. Checking a
    // plan stays free, as does everything else in the app;
    // only the apply is gated, and a refusal changes nothing.
    final PremiumController pc = PremiumController.instance;
    if (pc.loaded && !pc.featuresOpenNow()) {
      setState(() {
        _planNote = 'AI Edit Session and Match This Edit are '
            'Vydra Pass features and your trial has ended — '
            'unlock Pass to apply plans. Nothing was changed.';
      });
      _showSnack(context, 'Applying plans needs Vydra Pass');
      openPremiumScreen(context);
      return false;
    }
    // Vydra Pass gate (M5, the door's own route): a plan
    // carrying Pass steps (volume envelope, beat pump, DJ
    // blend) applies only while a Pass is live or the trial
    // window is open — re-derived here from the stored facts
    // (PremiumController.featuresOpenNow: entitlement route,
    // then trial route), independently of the audio panels'
    // gate. A locked plan is refused whole, like any invalid
    // plan — never half-applied. Clearing steps are free, as
    // everywhere in the door. (With the feature gate above this
    // can only fire if the two derivations ever disagree — the
    // shield's scattered-gates design keeps both.)
    if (pc.loaded &&
        check.outcomes.any((PlanStepOutcome o) => o.premium) &&
        !pc.featuresOpenNow()) {
      setState(() {
        _planNote = 'This plan uses Vydra Pass features and your '
            'trial has ended — unlock Pass to apply it. Nothing '
            'was changed.';
      });
      _showSnack(context, 'That plan needs Vydra Pass');
      openPremiumScreen(context);
      return false;
    }
    // Shield (M5 P5): a scattered verification moment — before
    // a plan applies, re-observe the build's signature.
    unawaited(PremiumController.instance.runShieldCheck());
    setState(() {
      _planBusy = true;
      _planNote = null;
    });
    _pushHistory();
    final PlanWorkspace ws = _planWorkspaceFromMirrors();
    String? failure;
    int landed = 0;
    for (int i = 0; i < check.steps.length; i++) {
      for (final PlanEffect e in check.effects.where(
          (PlanEffect x) => x.stepIndex == i && x.phase == 'before')) {
        failure = await _runPlanEffect(ws, e);
        if (failure != null) break;
      }
      if (failure != null) break;
      final PlanStepOutcome outcome = runPlanStep(
          ws, check.steps[i], i, env, <PlanEffect>[]);
      if (!outcome.ok) {
        failure = 'Step ${i + 1} (${check.steps[i].action}) '
            'refused: ${outcome.error}';
        break;
      }
      landed++;
      for (final PlanEffect e in check.effects.where(
          (PlanEffect x) => x.stepIndex == i && x.phase == 'after')) {
        failure = await _runPlanEffect(ws, e);
        if (failure != null) break;
      }
      if (failure != null) break;
    }
    await _persistPlanResult(ws);
    await _resyncAfterPlan();
    if (!mounted) return failure == null;
    setState(() {
      _planBusy = false;
      if (failure == null) {
        _planCheck = null;
        _planEnv = null;
        _planNote = 'Plan applied — one Undo reverses the whole plan.';
      } else {
        _planNote = 'Stopped at step ${landed + 1}: $failure '
            'The $landed step(s) before it were applied — one '
            'Undo reverses them.';
      }
    });
    if (failure == null) VydraHaptics.action();
    _showSnack(
      context,
      failure == null
          ? 'Plan applied'
          : 'Plan stopped part-way — see the panel',
    );
    return failure == null;
  }

  /// "Run in background" for a session plan: apply it, then run
  /// the export as a background job (Phase 3).
  Future<void> _applyPlanInBackground() async {
    final bool ok = await _applyPlan();
    if (!ok || !mounted) return;
    await _exportTrimmed(asJob: true);
  }

  /// Runs one recorded device effect against the live workspace.
  /// Returns null on success, a plain-words failure otherwise.
  Future<String?> _runPlanEffect(PlanWorkspace ws, PlanEffect e) async {
    switch (e.kind) {
      case 'copySource':
        final String source = e.source!;
        if (ws.pathRewrites.containsKey(source)) return null;
        try {
          ws.pathRewrites[source] = await _copyIntoMediaDir(source);
          return null;
        } catch (err) {
          return 'Could not copy the file into the project: $err';
        }
      case 'beatGrid':
        try {
          final BeatGridResult r =
              await analyzeBeatsNative(sourcePath: e.source!);
          ws.beatGrid = BeatGrid(bpm: r.bpm, offsetMs: r.offsetMs);
          return null;
        } on PlatformException catch (err) {
          return 'Beat analysis failed: ${err.message ?? err.code}';
        } catch (err) {
          return 'Beat analysis failed: $err';
        }
      case 'stabilize':
        // Stamp only the clip still carrying the plan marker —
        // a later step may have trimmed, moved or unstabilized
        // it, in which case there is nothing to render.
        final int idx = ws.clips.indexWhere(
            (EditClip c) => c.preRenderPath == 'plan://stabilize');
        if (idx < 0) return null;
        final EditClip clip = ws.clips[idx];
        try {
          final PreRenderResult r =
              await MobileVideoNative.stabilizeClip(
            sourcePath: clip.effectiveSourcePath,
            startMs: clip.effectiveStartMs,
            endMs: clip.effectiveEndMs,
            operationId:
                'plan-${DateTime.now().microsecondsSinceEpoch}',
          );
          ws.clips[idx] = clip.copyWith(
            preRenderPath: r.path,
            preRenderKind: 'stabilize',
            preRenderParam: 0,
            preRenderNoAudio: !r.audioCopied,
          );
          return null;
        } on PlatformException catch (err) {
          return 'Stabilizing clip ${idx + 1} failed: '
              '${err.message ?? err.code}';
        } catch (err) {
          return 'Stabilizing clip ${idx + 1} failed: $err';
        }
    }
    return 'Unknown plan effect: ${e.kind}';
  }

  /// Writes a finished (or part-landed) plan workspace back to
  /// the mirrors and the project, WITHOUT pushing history — the
  /// caller owns the plan's single entry. Mirrors what the
  /// per-area persists write, in one store update.
  Future<void> _persistPlanResult(PlanWorkspace ws) async {
    _clips = ws.clips;
    _texts = ws.texts;
    _aTracks = ws.aTracks;
    _aTrackMuted = ws.aTrackMuted;
    _imageOverlays = ws.imageOverlays;
    widget.project.normalizeAudio = ws.normalizeAudio;
    widget.project.beatGrid = ws.beatGrid;
    widget.project.snapToBeat = ws.snapToBeat;
    widget.project.clips = List<EditClip>.of(_clips);
    widget.project.segments = null;
    widget.project.trimStartMs = null;
    widget.project.trimEndMs = null;
    if (_clips.isNotEmpty) {
      widget.project.sourceVideoPath = _clips.first.sourcePath;
    }
    widget.project.texts = List<TextItem>.of(_texts);
    widget.project.aTracks = <List<OverlayClip>>[
      for (final List<OverlayClip> t in _aTracks)
        List<OverlayClip>.of(t),
    ];
    widget.project.aTrackMuted = List<bool>.of(_aTrackMuted);
    widget.project.hasA2 = _aTracks.length > 1;
    widget.project.a2Clips = _aTracks.length > 1
        ? List<OverlayClip>.of(_aTracks[1])
        : null;
    widget.project.imageOverlays =
        List<ImageOverlay>.of(_imageOverlays);
    await widget.store.update(widget.project);
  }

  /// Re-syncs the editor after a plan changed the edit under it:
  /// the same reload the undo/redo path performs.
  Future<void> _resyncAfterPlan() async {
    final String? primary = widget.project.sourceVideoPath;
    int dur = 0;
    if (primary != null) {
      await _probeFile(primary);
      dur = _sourceDurationOf(primary) ?? 0;
      for (final EditClip c in _clips) {
        if (c.sourcePath == primary && c.endMs > dur) dur = c.endMs;
      }
    }
    _initClipsFromProject(dur);
    if (_clips.isNotEmpty && mounted) {
      if (_currentClipIndex >= _clips.length) _currentClipIndex = 0;
      await _loadClipAt(
          _currentClipIndex, _clips[_currentClipIndex].startMs);
      _applyMainVolume();
      _syncOverlayPlayers();
    }
    if (mounted) setState(() {});
  }

  /// Picks a reference video for Match This Edit and stores the
  /// app's own copy, like every other import.
  Future<void> _pickReference() async {
    if (_planBusy) return;
    final XFile? picked = await _picker.pickVideo(
      source: ImageSource.gallery,
    );
    if (picked == null) return;
    final String storedPath = await _copyIntoMediaDir(picked.path);
    if (!mounted) return;
    setState(() {
      _matchRefPath = storedPath;
      _matchPattern = null;
      _matchTempoBpm = null;
      _matchNote = 'Reference picked — measure it to read its '
          'shots and pacing.';
    });
  }

  /// Measures the picked reference natively (analyzeReference)
  /// and, when it has audio, fits its tempo with the existing
  /// beat analysis.
  Future<void> _measureReference() async {
    final String? ref = _matchRefPath;
    if (ref == null || _planBusy) return;
    setState(() {
      _planBusy = true;
      _matchNote = null;
    });
    try {
      final ReferencePattern pattern =
          await analyzeReferenceNative(sourcePath: ref);
      double? tempo;
      if (pattern.hasAudio) {
        try {
          final BeatGridResult grid =
              await analyzeBeatsNative(sourcePath: ref);
          tempo = grid.bpm;
        } catch (_) {
          tempo = null;
        }
      }
      if (!mounted) return;
      setState(() {
        _matchPattern = pattern;
        _matchTempoBpm = tempo;
        _planBusy = false;
        _matchNote = pattern.shots.length < 2
            ? 'No cuts were found — this reference reads as one '
                'continuous shot.'
            : null;
      });
    } on PlatformException catch (e) {
      if (!mounted) return;
      setState(() {
        _planBusy = false;
        _matchNote = 'Could not measure that reference: '
            '${e.message ?? e.code}';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _planBusy = false;
        _matchNote = 'Could not measure that reference: $e';
      });
    }
  }

  /// Builds the door plan that rebuilds the measured pattern on
  /// the project's own clips (reference_mode.apply_pattern,
  /// ported): the pattern's shot lengths filled from the
  /// project's source files in order. The plan is handed to the
  /// AI Edit Session panel and checked there — the user reviews
  /// and applies it like any other plan, and one Undo reverses
  /// it. Crossfades become straight cuts (Vydra has no
  /// transitions yet); shots that do not fit the sources are
  /// dropped and counted, plainly.
  Future<void> _buildMatchPlan({bool runInBackground = false}) async {
    final ReferencePattern? pattern = _matchPattern;
    if (pattern == null || _planBusy || _clips.isEmpty) return;
    // The distinct source files behind the current timeline,
    // in first-appearance order, with probed durations.
    final List<String> sources = <String>[];
    final Map<String, int> lengthsMs = <String, int>{};
    for (final EditClip c in _clips) {
      if (!sources.contains(c.sourcePath)) {
        sources.add(c.sourcePath);
      }
    }
    setState(() {
      _planBusy = true;
      _matchNote = null;
    });
    for (final String s in sources) {
      await _probeFile(s);
      final int? d = _sourceDurationOf(s);
      if (d != null && d > 0) lengthsMs[s] = d;
    }
    if (!mounted) return;
    sources.removeWhere((String s) => !lengthsMs.containsKey(s));
    if (sources.isEmpty) {
      setState(() {
        _planBusy = false;
        _matchNote = 'Your clips could not be read back — the '
            'pattern cannot be rebuilt on them.';
      });
      return;
    }
    // Effective shot lengths: sub-0.2s shots merge into the
    // previous shot (the plan door's minimum clip length).
    final List<int> shotMs = <int>[];
    int merged = 0;
    for (final ReferenceShot s in pattern.shots) {
      final int d = s.durationMs;
      if (d < 200 && shotMs.isNotEmpty) {
        shotMs[shotMs.length - 1] += d;
        merged++;
      } else if (d >= 200) {
        shotMs.add(d);
      } else {
        merged++;
      }
    }
    // Fill the shots from the sources in order (apply_pattern):
    // a shot that does not fit whole in the current source's
    // remainder moves to the next source; when the sources run
    // out, the remaining shots are dropped.
    final List<Map<String, dynamic>> steps = <Map<String, dynamic>>[];
    int si = 0;
    int posMs = 0;
    int placed = 0;
    for (int k = 0; k < shotMs.length; k++) {
      final int d = shotMs[k];
      while (si < sources.length &&
          posMs + d > lengthsMs[sources[si]]! + 1) {
        si++;
        posMs = 0;
      }
      if (si >= sources.length) break;
      final int endMs = posMs + d <= lengthsMs[sources[si]]!
          ? posMs + d
          : lengthsMs[sources[si]]!;
      steps.add(<String, dynamic>{
        'action': 'add_clip',
        'args': <String, dynamic>{
          'source': sources[si],
          'start': posMs / 1000,
          'end': endMs / 1000,
        },
        'reason': 'Match shot ${k + 1} of ${shotMs.length}',
      });
      posMs += d;
      placed++;
    }
    if (steps.isEmpty) {
      setState(() {
        _planBusy = false;
        _matchNote = 'None of the reference shots fit your '
            'clips — the first shot alone needs '
            '${(shotMs.isEmpty ? 0 : shotMs.first / 1000).toStringAsFixed(1)}s '
            'of one source.';
      });
      return;
    }
    // The old timeline comes off after the new clips land
    // (a project always keeps at least one clip).
    final int oldCount = _clips.length;
    for (int i = 0; i < oldCount; i++) {
      steps.add(<String, dynamic>{
        'action': 'remove_clip',
        'args': <String, dynamic>{'index': 0},
        'reason': 'Replaced by the matched pattern',
      });
    }
    final int dropped = shotMs.length - placed;
    final StringBuffer note = StringBuffer(
        'Built from the reference: $placed of ${shotMs.length} '
        'shots placed on your clips.');
    if (dropped > 0) {
      note.write(' $dropped shot(s) did not fit and were dropped.');
    }
    if (merged > 0) {
      note.write(' $merged very short shot(s) merged into the '
          'shot before them.');
    }
    if (pattern.crossfades > 0) {
      note.write(' Its ${pattern.crossfades} crossfade(s) become '
          'straight cuts — Vydra has no transitions yet.');
    }
    note.write(' Review the plan, then apply — one Undo brings '
        'your edit back.');
    _planTextController.text =
        const JsonEncoder.withIndent('  ').convert(
      <String, dynamic>{'steps': steps},
    );
    setState(() {
      _planBusy = false;
      if (!runInBackground) _aiPanel = 'session';
      _planCheck = null;
      _planEnv = null;
    });
    await _checkPlan();
    if (!mounted) return;
    if (runInBackground && _planCheck?.allOk == true) {
      // The Match application as a background job: apply the
      // built plan, then export under the foreground service.
      final bool applied = await _applyPlan();
      if (!mounted) return;
      if (applied) {
        await _exportTrimmed(asJob: true);
        if (mounted) {
          _showSnack(context,
              'Background job started — see Background Jobs');
        }
        return;
      }
      // The apply stopped part-way: show the session panel,
      // whose note explains exactly what landed.
      setState(() {
        _aiPanel = 'session';
      });
      return;
    }
    if (runInBackground) {
      // The built plan did not pass its check: hand it to the
      // session panel so the refusal is visible, plainly.
      setState(() {
        _aiPanel = 'session';
        _planNote = 'The built plan did not pass its check — '
            'see the step list below.';
      });
      return;
    }
    setState(() {
      _planNote = note.toString();
    });
  }

  Widget _buildMatchCard() {
    final ReferencePattern? pattern = _matchPattern;
    return _aiCardShell(
      title: 'Match This Edit',
      icon: Icons.movie_filter_outlined,
      children: <Widget>[
        const Text(
          'Pick a reference video whose editing you like. Vydra '
          'measures its shots and pacing, then rebuilds the same '
          'pattern on your clips as a plan — you review and apply '
          'it in AI Edit Session, and one Undo brings your edit '
          'back.',
          style: TextStyle(
              fontSize: 12, color: VydraColors.textSecondary),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _planBusy ? null : _pickReference,
              icon: const Icon(Icons.video_library_outlined, size: 15),
              label: Text(_matchRefPath == null
                  ? 'Pick a reference'
                  : 'Change reference'),
            ),
            const SizedBox(width: 8),
            if (_matchRefPath != null)
              OutlinedButton.icon(
                onPressed: _planBusy ? null : _measureReference,
                icon: const Icon(Icons.analytics_outlined, size: 15),
                label: const Text('Measure it'),
              ),
          ],
        ),
        if (_matchNote != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _matchNote!,
            style: const TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
        ],
        if (pattern != null) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            '${pattern.shots.length} shots · median shot '
            '${(pattern.medianShotMs / 1000).toStringAsFixed(1)}s · '
            '${pattern.cuts} cuts · ${pattern.crossfades} crossfades'
            '${_matchTempoBpm != null ? ' · tempo ~${_matchTempoBpm!.toStringAsFixed(0)} BPM' : ''}',
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: VydraColors.textPrimary,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _planBusy ? null : _buildMatchPlan,
              icon: const Icon(Icons.playlist_add, size: 16),
              label: const Text('Build the plan from this pattern'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _planBusy
                  ? null
                  : () => _buildMatchPlan(runInBackground: true),
              icon: const Icon(Icons.run_circle_outlined, size: 16),
              label: const Text('Build + run in background'),
            ),
          ),
        ],
        const SizedBox(height: 10),
        const Text(
          'Measured honestly: shot lengths and joins, read at '
          'about 5 frames per second — very short shots can '
          'merge, and a crossfade whose frames do not blend '
          'steadily can read as a cut. Not measured: captions or '
          'effects in the reference — the pattern carries timing '
          'only, and its crossfades become straight cuts here.',
          style:
              TextStyle(fontSize: 11, color: VydraColors.textTertiary),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------
  // Background jobs (M4 Phase 3): records, the foreground-service
  // lifecycle around a job export, and the job list panel. The
  // toolbox model (job_tools.py): a durable record per job, a
  // notification on completion — "Your edit is ready".
  // ---------------------------------------------------------------

  Future<void> _saveJobs() async {
    try {
      await _jobsStore.saveAll(_jobs);
    } catch (_) {
      // The record is bookkeeping; a failed save never breaks
      // the job itself.
    }
  }

  /// Loads the job records when the editor opens. A record still
  /// marked 'running' belongs to a process that is gone (the
  /// export runs in the editor's process), so it is marked
  /// 'interrupted' — never left pretending to run.
  Future<void> _loadJobs() async {
    final List<JobRecord> all = await _jobsStore.loadAll();
    bool changed = false;
    for (final JobRecord j in all) {
      if (j.status == 'running') {
        j.status = 'interrupted';
        j.finishedAtMs ??= j.createdAtMs;
        changed = true;
      }
    }
    _jobs = all;
    if (changed) await _saveJobs();
    if (mounted) setState(() {});
  }

  /// Starts the record + foreground service for an export job.
  /// The service only keeps the process alive and shows
  /// progress; if it is unavailable the export still runs
  /// in-process and the record still tells the truth.
  Future<JobRecord> _startExportJob() async {
    final JobRecord record = JobRecord(
      id: 'job-${DateTime.now().microsecondsSinceEpoch}',
      projectId: widget.project.id,
      kind: 'export',
      title: 'Export — ${widget.project.name}',
      status: 'running',
      progress: 0,
      createdAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _jobs = <JobRecord>[record, ..._jobs];
    await _saveJobs();
    try {
      await MobileVideoJobs.start(
        title: 'Vydra — background job',
        text: 'Exporting your edit…',
      );
    } catch (_) {
      // No foreground service (e.g. the parked iOS build): the
      // job continues in-process, foreground rules apply.
    }
    if (mounted) setState(() {});
    return record;
  }

  /// Finalizes a job record and posts the completion
  /// notification through the foreground service. Runs from the
  /// export's finally block, mounted or not.
  Future<void> _finishExportJob(
    JobRecord record, {
    required bool success,
    String? outputPath,
    String? error,
  }) async {
    record.status = success ? 'done' : 'failed';
    record.progress = success ? 1.0 : record.progress;
    record.outputPath = outputPath;
    record.error = error;
    record.finishedAtMs = DateTime.now().millisecondsSinceEpoch;
    await _saveJobs();
    try {
      await MobileVideoJobs.finish(
        success: success,
        text: success
            ? record.title
            : (error ?? 'The export failed.'),
      );
    } catch (_) {
      // The record already carries the outcome.
    }
    if (mounted) setState(() {});
  }

  /// This project's job records, newest first.
  List<JobRecord> get _projectJobs {
    final List<JobRecord> mine = <JobRecord>[
      for (final JobRecord j in _jobs)
        if (j.projectId == widget.project.id) j,
    ]..sort((JobRecord a, JobRecord b) =>
        b.createdAtMs.compareTo(a.createdAtMs));
    return mine;
  }

  Future<void> _clearFinishedJobs() async {
    _jobs = <JobRecord>[
      for (final JobRecord j in _jobs)
        if (j.projectId != widget.project.id || !j.isFinished) j,
    ];
    await _saveJobs();
    if (mounted) setState(() {});
  }

  Widget _buildJobsCard() {
    final List<JobRecord> jobs = _projectJobs;
    return _aiCardShell(
      title: 'Background Jobs',
      icon: Icons.work_outline,
      children: <Widget>[
        const Text(
          'A background job applies nothing new — it is the '
          'export, kept running by an Android foreground service '
          'while you use other apps or lock the phone. Closing '
          'this project stops it. When it finishes, Vydra posts '
          '"Your edit is ready" — that notification only appears '
          'if you have allowed Vydra notifications in system '
          'settings; this list always shows the truth.',
          style: TextStyle(
              fontSize: 12, color: VydraColors.textSecondary),
        ),
        const SizedBox(height: 10),
        if (jobs.isEmpty)
          const Text(
            'No background jobs yet. Start one from AI Edit '
            'Session ("Apply + export in background"), Match This '
            'Edit ("Build + run in background"), or the Export '
            'tab ("Export in background").',
            style: TextStyle(
                fontSize: 12, color: VydraColors.textTertiary),
          ),
        for (final JobRecord job in jobs)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  switch (job.status) {
                    'done' => Icons.check_circle_outline,
                    'failed' => Icons.error_outline,
                    'interrupted' => Icons.pause_circle_outline,
                    _ => Icons.hourglass_top_outlined,
                  },
                  size: 16,
                  color: job.status == 'failed'
                      ? VydraColors.error
                      : VydraColors.silver,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        job.title,
                        style: const TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: VydraColors.textPrimary,
                        ),
                      ),
                      Text(
                        switch (job.status) {
                          'running' =>
                            'Running — ${(job.progress * 100).round()}%',
                          'done' =>
                            'Done${job.outputPath != null ? ' — ${job.outputPath!.split('/').last}' : ''}',
                          'failed' =>
                            'Failed — ${job.error ?? 'unknown error'}',
                          _ =>
                            'Interrupted — the app closed before it finished',
                        },
                        style: const TextStyle(
                          fontSize: 12,
                          color: VydraColors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        if (jobs.any((JobRecord j) => j.isFinished)) ...<Widget>[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _clearFinishedJobs,
              child: const Text('Clear finished'),
            ),
          ),
        ],
      ],
    );
  }

  /// The Export tab's background-export card, under the main
  /// export card.
  Widget _buildBackgroundExportCard() {
    if (widget.project.isPhoto ||
        widget.project.sourceVideoPath == null) {
      return const SizedBox.shrink();
    }
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        gradient: VydraColors.surfaceSheen,
        borderRadius: BorderRadius.circular(VydraRadii.card),
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Row(
            children: <Widget>[
              Icon(Icons.run_circle_outlined,
                  size: 16, color: VydraColors.silver),
              SizedBox(width: 8),
              Text(
                'Export in background',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          const Text(
            'The same export, run as a background job: switch '
            'apps or lock the phone and it keeps going, with a '
            '"Your edit is ready" notification when it lands. '
            'Closing this project stops it.',
            style: TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _exporting
                  ? null
                  : () => _exportTrimmed(asJob: true),
              icon: const Icon(Icons.run_circle_outlined, size: 16),
              label: const Text('Export in background'),
            ),
          ),
        ],
      ),
    );
  }

  /// Samples frames across the whole edit (per-clip counts
  /// proportional to clip length, ~40 samples in all), scores
  /// them natively, and keeps the top five as thumbnail
  /// candidates.
  Future<void> _findThumbnails() async {
    if (_planBusy || _clips.isEmpty) return;
    setState(() {
      _planBusy = true;
      _thumbNote = null;
      _thumbCandidates = <({FrameScore score, int clipIndex})>[];
    });
    final int totalMs = _editDurationMs;
    final List<({FrameScore score, int clipIndex})> found =
        <({FrameScore score, int clipIndex})>[];
    String? error;
    try {
      for (int ci = 0; ci < _clips.length; ci++) {
        final EditClip clip = _clips[ci];
        final int span = clip.effectiveEndMs - clip.effectiveStartMs;
        if (span <= 0) continue;
        int count = totalMs > 0
            ? (40 * clip.editDurationMs / totalMs).round()
            : 4;
        if (count < 1) count = 1;
        if (count > 12) count = 12;
        final List<int> stamps = <int>[
          for (int i = 0; i < count; i++)
            clip.effectiveStartMs +
                ((i + 0.5) * span / count).round(),
        ];
        final List<FrameScore> scores =
            await MobileVideoFrames.scoreFrames(
                clip.effectiveSourcePath, stamps);
        for (final FrameScore s in scores) {
          if (s.path != null) {
            found.add((score: s, clipIndex: ci));
          }
        }
      }
    } on PlatformException catch (e) {
      error = 'Could not score the frames: ${e.message ?? e.code}';
    } catch (e) {
      error = 'Could not score the frames: $e';
    }
    found.sort((({FrameScore score, int clipIndex}) a,
            ({FrameScore score, int clipIndex}) b) =>
        b.score.score.compareTo(a.score.score));
    if (!mounted) return;
    setState(() {
      _planBusy = false;
      _thumbCandidates = found.take(5).toList();
      _thumbNote = error ??
          (found.isEmpty
              ? 'No readable frames were found in this edit.'
              : null);
    });
  }

  /// Sets the tapped candidate as the project thumbnail: the
  /// frame is copied into the project's media directory and the
  /// change goes through history, so Undo restores the previous
  /// thumbnail.
  Future<void> _setThumbnail(
      ({FrameScore score, int clipIndex}) candidate) async {
    final String? path = candidate.score.path;
    if (path == null || _planBusy) return;
    setState(() {
      _planBusy = true;
    });
    final String stored = await _copyIntoMediaDir(path);
    _pushHistory();
    widget.project.thumbnailPath = stored;
    await widget.store.update(widget.project);
    if (!mounted) return;
    setState(() {
      _planBusy = false;
      _thumbNote = 'Thumbnail set — it shows on the project list.';
    });
    _showSnack(context, 'Project thumbnail set');
  }

  /// Saves one scored candidate frame as an image in its own
  /// right (audit F3): into the device gallery, through the
  /// same publisher the photo export uses.
  Future<void> _saveThumbnailToGallery(String path) async {
    try {
      await MobileVideoPublisher().publishToGallery(path);
      if (mounted) {
        _showSnack(context, 'Saved to your gallery');
      }
    } catch (e) {
      if (mounted) {
        _showSnack(context, 'Gallery save failed: $e');
      }
    }
  }

  /// Shares one scored candidate frame as an image (audit F3),
  /// through the same share route as the other image exports.
  Future<void> _shareThumbnail(String path) async {
    try {
      await MobileVideoPublisher().shareFile(path);
    } catch (e) {
      if (mounted) {
        _showSnack(context, 'Share failed: $e');
      }
    }
  }

  Future<void> _clearThumbnail() async {
    if (widget.project.thumbnailPath == null) return;
    _pushHistory();
    widget.project.thumbnailPath = null;
    await widget.store.update(widget.project);
    if (!mounted) return;
    setState(() {
      _thumbNote = 'Thumbnail removed.';
    });
  }

  Widget _buildThumbCard() {
    return _aiCardShell(
      title: 'Best Thumbnail',
      icon: Icons.image_search_outlined,
      children: <Widget>[
        const Text(
          'Vydra samples frames across your edit and scores them '
          'for sharpness and exposure, with a light composition '
          'heuristic — no face detection, and no promise: these '
          'are heuristic picks. Tap one to make it the project '
          'thumbnail, or use the buttons under a frame to save '
          'it to your gallery or share it as an image.',
          style: TextStyle(
              fontSize: 12, color: VydraColors.textSecondary),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          onPressed: _planBusy ? null : _findThumbnails,
          icon: const Icon(Icons.auto_awesome_outlined, size: 15),
          label: const Text('Find the best frames'),
        ),
        if (_thumbNote != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _thumbNote!,
            style: const TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
        ],
        if (_thumbCandidates.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final ({FrameScore score, int clipIndex}) c
                    in _thumbCandidates)
                  Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: GestureDetector(
                      onTap: () => _setThumbnail(c),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          ClipRRect(
                            borderRadius: BorderRadius.circular(10),
                            child: Image.file(
                              File(c.score.path!),
                              width: 104,
                              height: 72,
                              fit: BoxFit.cover,
                              errorBuilder: (BuildContext context,
                                  Object error, StackTrace? stack) {
                                return Container(
                                  width: 104,
                                  height: 72,
                                  color: VydraColors.surface,
                                );
                              },
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Clip ${c.clipIndex + 1} · '
                            '${(c.score.score * 100).round()}%',
                            style: const TextStyle(
                              fontSize: 11,
                              color: VydraColors.textSecondary,
                            ),
                          ),
                          SizedBox(
                            width: 104,
                            child: Row(
                              mainAxisAlignment:
                                  MainAxisAlignment.spaceBetween,
                              children: <Widget>[
                                IconButton(
                                  icon: const Icon(
                                    Icons.photo_library_outlined,
                                    size: 17,
                                  ),
                                  tooltip: 'Save to gallery',
                                  visualDensity:
                                      VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                  onPressed: () =>
                                      _saveThumbnailToGallery(
                                          c.score.path!),
                                ),
                                IconButton(
                                  icon: const Icon(
                                    Icons.share_outlined,
                                    size: 17,
                                  ),
                                  tooltip: 'Share image',
                                  visualDensity:
                                      VisualDensity.compact,
                                  padding: EdgeInsets.zero,
                                  constraints: const BoxConstraints(),
                                  onPressed: () =>
                                      _shareThumbnail(c.score.path!),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
        if (widget.project.thumbnailPath != null) ...<Widget>[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: _clearThumbnail,
              child: const Text('Remove current thumbnail'),
            ),
          ),
        ],
      ],
    );
  }

  Widget _aiCardShell({
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        gradient: VydraColors.surfaceSheen,
        borderRadius: BorderRadius.circular(VydraRadii.card),
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 16, color: VydraColors.silver),
              const SizedBox(width: 8),
              Text(
                title,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textPrimary,
                ),
              ),
              const Spacer(),
              if (_planBusy)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _buildAiPanel() {
    switch (_aiPanel) {
      case 'connect':
        return _buildConnectCard();
      case 'match':
        return _buildMatchCard();
      case 'jobs':
        return _buildJobsCard();
      case 'thumb':
        return _buildThumbCard();
      case 'session':
      default:
        return _buildSessionCard();
    }
  }

  /// The Connect AI step card (Phase 8S): five short numbered
  /// steps in plain words, so nobody has to figure anything
  /// out — open the provider, copy the key, come back, Paste.
  /// The steps differ per provider (Phase 8T).
  Widget _connectStepCard(List<String> steps) {
    return Container(
      decoration: BoxDecoration(
        color: VydraColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: VydraColors.border),
      ),
      padding:
          const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (int i = 0; i < steps.length; i++) ...<Widget>[
            if (i > 0) const SizedBox(height: 7),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 18,
                  height: 18,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: VydraColors.silver),
                  ),
                  child: Text(
                    '${i + 1}',
                    style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: VydraColors.silver),
                  ),
                ),
                const SizedBox(width: 9),
                Expanded(
                  child: Text(
                    steps[i],
                    style: const TextStyle(
                        fontSize: 12,
                        color: VydraColors.textSecondary),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// One selectable provider row on the connect screen
  /// (Phase 8T): the chosen one carries a silver border and
  /// a check. Switching clears the key field and any note,
  /// so a key is never tested against the wrong provider.
  Widget _providerRow({
    required String id,
    required IconData icon,
    required String name,
    required String tag,
  }) {
    final bool selected = _aiChoice == id;
    return GestureDetector(
      onTap: () {
        if (_aiChoice == id || _aiConnectBusy) return;
        setState(() {
          _aiChoice = id;
          _aiConnectNote = null;
          _aiKeyController.clear();
        });
      },
      child: Container(
        decoration: BoxDecoration(
          color: VydraColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color:
                  selected ? VydraColors.silver : VydraColors.border),
        ),
        padding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 19, color: VydraColors.silver),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                name,
                style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary),
              ),
            ),
            Text(
              tag,
              style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.silver),
            ),
            if (selected) ...<Widget>[
              const SizedBox(width: 8),
              const Icon(Icons.check_circle,
                  size: 16, color: VydraColors.silver),
            ],
          ],
        ),
      ),
    );
  }

  /// One selectable model row in the OpenRouter picker
  /// (Phase 8T): short name + an honest cost/limit label.
  Widget _orModelRow(OpenRouterModel m) {
    final bool selected = _orModelId == m.id;
    return GestureDetector(
      onTap: () => setState(() => _orModelId = m.id),
      child: Container(
        decoration: BoxDecoration(
          color: VydraColors.surface,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
              color:
                  selected ? VydraColors.silver : VydraColors.border),
        ),
        padding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    m.name,
                    style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: VydraColors.textPrimary),
                  ),
                  Text(
                    m.label,
                    style: const TextStyle(
                        fontSize: 11,
                        color: VydraColors.textSecondary),
                  ),
                ],
              ),
            ),
            if (selected)
              const Icon(Icons.check_circle,
                  size: 16, color: VydraColors.silver),
          ],
        ),
      ),
    );
  }

  /// The Connect AI card (Phase 8 revised, 8S guide, 8T
  /// providers): connector-style BYOK. Unconnected it is the
  /// connect screen (provider picker, step card, key field
  /// with Paste, Test & Connect); connected it becomes the
  /// chat box. The key is never shown again once saved.
  /// The Vydra AI row at the top of the Connect card (M5 P6):
  /// the built-in door — no key, no setup. Until the server is
  /// deployed and the endpoint configured (M6), the row shows
  /// the honest launching state and offers no Connect button.
  Widget _buildVydraAiRow() {
    final bool live = kVydraAiEndpoint.isNotEmpty;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        gradient: VydraColors.glassSheen,
        color: VydraColors.glassSurface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: VydraColors.border),
      ),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.auto_awesome,
            size: 20,
            color: VydraColors.silver,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Text(
                  'Vydra AI',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  live
                      ? 'Built in — no key needed. A small free '
                          'daily quota; Vydra Pass raises it.'
                      : 'Vydra AI — launching with Vydra Pass',
                  style: const TextStyle(
                    fontSize: 11.5,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
          if (live)
            TextButton(
              onPressed: _aiConnectBusy ? null : _connectVydraAi,
              child: const Text('Connect'),
            ),
        ],
      ),
    );
  }

  /// Connects the built-in Vydra AI: a real ping round-trip to
  /// the server first (no quota spent); only a reply marks the
  /// chat connected. Nothing is stored — there is no key.
  Future<void> _connectVydraAi() async {
    setState(() {
      _aiConnectBusy = true;
      _aiConnectNote = null;
    });
    try {
      final String? fp = await LicenseChannel().deviceFingerprint();
      final VydraAiProvider provider = VydraAiProvider(
        endpoint: kVydraAiEndpoint,
        deviceId: fp ?? 'unknown-device',
        passLive: () =>
            PremiumController.instance.passEntitlementLive(),
      );
      await provider.testConnection();
      if (!mounted) return;
      setState(() {
        _aiProvider = provider;
        _aiConnected = true;
        _aiConnectBusy = false;
        _aiConnectNote =
            'Connected to Vydra AI — describe an edit below.';
      });
    } on AiChatException catch (e) {
      if (!mounted) return;
      setState(() {
        _aiConnectBusy = false;
        _aiConnectNote = e.message;
      });
    }
  }

  Widget _buildConnectCard() {
    if (!_aiConnected) {
      return _aiCardShell(
        title: 'Connect your AI',
        icon: Icons.key_outlined,
        children: <Widget>[
          const Text(
            'Connect your own AI and chat with it right here. '
            'Describe an edit, your AI plans it, Vydra checks '
            'the plan, and you tap Apply — all without leaving '
            'the app.',
            style: TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
          const SizedBox(height: 10),
          Text(
            _aiChoice == 'openrouter'
                ? 'One OpenRouter key opens many AIs — '
                    'including OpenAI\'s GPT models, the family '
                    'behind ChatGPT. Paid models spend your '
                    'OpenRouter credit; the free model has daily '
                    'caps. A ChatGPT Plus subscription doesn\'t '
                    'count here — this is API access, and your '
                    'requests pass through OpenRouter\'s servers.'
                : 'The free Gemini and ChatGPT apps can\'t be '
                    'connected — they don\'t accept connections. '
                    'What connects here is an API key, and Google '
                    'gives Gemini keys away free in AI Studio.',
            style: const TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
          const SizedBox(height: 12),
          _buildVydraAiRow(),
          const SizedBox(height: 8),
          _providerRow(
            id: 'gemini',
            icon: Icons.auto_awesome,
            name: 'Google Gemini',
            tag: 'Free key',
          ),
          const SizedBox(height: 8),
          _providerRow(
            id: 'openrouter',
            icon: Icons.hub_outlined,
            name: 'OpenRouter',
            tag: 'Many AIs, one key',
          ),
          const SizedBox(height: 10),
          _connectStepCard(_aiChoice == 'openrouter'
              ? const <String>[
                  'Tap "Get my OpenRouter key" below — '
                      'OpenRouter opens.',
                  'Sign in, or make a free account.',
                  'Tap "Create Key", give it any name, and copy '
                      'the key.',
                  'Come back here, pick a model below, and tap '
                      'Paste.',
                  'Typed it yourself? Tap "Test & Connect" — '
                      'done, the chat box appears.',
                ]
              : const <String>[
                  'Tap "Get my free key" below — Google opens.',
                  'Sign in with your Google account.',
                  'Tap "Create API key" and copy the key Google '
                      'shows you.',
                  'Come back here and tap Paste.',
                  'Typed it yourself? Tap "Test & Connect" — '
                      'done, the chat box appears.',
                ]),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: () async {
                final bool isOr = _aiChoice == 'openrouter';
                try {
                  await MobileVideoPublisher().openUrl(isOr
                      ? 'https://openrouter.ai/keys'
                      : 'https://aistudio.google.com/apikey');
                } catch (_) {
                  if (mounted) {
                    _showSnack(context,
                        'Couldn\'t open the browser — visit '
                        '${isOr ? 'openrouter.ai/keys' : 'aistudio.google.com/apikey'}');
                  }
                }
              },
              icon: const Icon(Icons.open_in_browser, size: 15),
              label: Text(_aiChoice == 'openrouter'
                  ? 'Get my OpenRouter key'
                  : 'Get my free key'),
            ),
          ),
          const SizedBox(height: 10),
          if (_aiChoice == 'openrouter') ...<Widget>[
            const Text(
              'Pick your AI',
              style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textPrimary),
            ),
            const SizedBox(height: 6),
            for (final OpenRouterModel m
                in OpenRouterProvider.models) ...<Widget>[
              _orModelRow(m),
              const SizedBox(height: 6),
            ],
            const SizedBox(height: 4),
          ],
          TextField(
            controller: _aiKeyController,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textPrimary,
              fontFamily: 'monospace',
            ),
            decoration: InputDecoration(
              hintText: _aiChoice == 'openrouter'
                  ? 'Paste your OpenRouter key here'
                  : 'Paste your Gemini API key here',
              hintStyle: const TextStyle(
                  fontSize: 12, color: VydraColors.textTertiary),
              filled: true,
              fillColor: VydraColors.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide:
                    const BorderSide(color: VydraColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide:
                    const BorderSide(color: VydraColors.border),
              ),
              suffixIcon: TextButton(
                onPressed: _aiConnectBusy ? null : _pasteAiKey,
                child: const Text('Paste'),
              ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _aiConnectBusy ? null : _testAiConnection,
              icon: const Icon(Icons.wifi_tethering, size: 16),
              label: Text(
                  _aiConnectBusy ? 'Testing…' : 'Test & Connect'),
            ),
          ),
          if (_aiConnectNote != null) ...<Widget>[
            const SizedBox(height: 8),
            Text(
              _aiConnectNote!,
              style: const TextStyle(
                  fontSize: 12, color: VydraColors.error),
            ),
          ],
          const SizedBox(height: 10),
          Text(
            _aiChoice == 'openrouter'
                ? 'Your key stays on this phone, encrypted in '
                    'the phone\'s secure keystore. Vydra sends '
                    'it only to OpenRouter when you chat — never '
                    'to Vydra\'s makers, and it is never written '
                    'into your projects. Disconnect wipes it. '
                    'Paid models spend your OpenRouter credit '
                    'as you chat; the free model costs nothing '
                    'but has daily caps.\n\n'
                    'No key? In AI Edit Session you can also '
                    'describe an edit and share it to the AI app '
                    'you already use instead.'
                : 'Your key stays on this phone, encrypted in '
                    'the phone\'s secure keystore. Vydra sends '
                    'it only to Google when you chat — never to '
                    'Vydra\'s makers, and it is never written '
                    'into your projects. Disconnect wipes it. '
                    'Chatting is free within Google\'s free '
                    'limits; heavy use can hit Google\'s daily '
                    'cap.\n\n'
                    'No key? In AI Edit Session you can also '
                    'describe an edit and share it to the AI app '
                    'you already use instead.',
            style: const TextStyle(
                fontSize: 11, color: VydraColors.textTertiary),
          ),
        ],
      );
    }
    // Connected: the chat box.
    return _aiCardShell(
      title: 'Your AI',
      icon: Icons.forum_outlined,
      children: <Widget>[
        Row(
          children: <Widget>[
            const Icon(Icons.check_circle_outline,
                size: 16, color: VydraColors.silver),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                _aiProvider is OpenRouterProvider
                    ? 'OpenRouter · '
                        '${(_aiProvider! as OpenRouterProvider).modelName}'
                    : 'Connected to '
                        '${_aiProvider?.displayName ?? 'Gemini'}',
                style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary),
              ),
            ),
            TextButton(
              onPressed: _disconnectAi,
              child: const Text('Disconnect'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (_aiChat.isEmpty)
          const Text(
            'Ask for an edit in your own words — "make it '
            'warmer and put my name at the start". Your AI '
            'plans it, Vydra checks it, and you tap Apply. '
            'You can also just ask questions about your video.',
            style: TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
        for (final _AiChatEntry entry in _aiChat) ...<Widget>[
          _buildChatBubble(entry),
          if (entry.planJson != null) ...<Widget>[
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => _applyChatPlan(entry),
                icon:
                    const Icon(Icons.playlist_add_check, size: 16),
                label: const Text('Apply this edit'),
              ),
            ),
          ],
          const SizedBox(height: 8),
        ],
        if (_aiChatBusy) ...<Widget>[
          const Row(
            children: <Widget>[
              SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              SizedBox(width: 8),
              Text(
                'Your AI is thinking…',
                style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 8),
        ],
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _aiChatController,
                minLines: 1,
                maxLines: 3,
                style: const TextStyle(
                  fontSize: 12.5,
                  color: VydraColors.textPrimary,
                ),
                decoration: InputDecoration(
                  hintText: 'Describe an edit…',
                  hintStyle: const TextStyle(
                      fontSize: 12.5,
                      color: VydraColors.textTertiary),
                  filled: true,
                  fillColor: VydraColors.surface,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(
                        color: VydraColors.border),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: const BorderSide(
                        color: VydraColors.border),
                  ),
                ),
                onSubmitted: (_) => _sendAiChat(),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              onPressed: _aiChatBusy ? null : _sendAiChat,
              icon: const Icon(Icons.send, size: 17),
            ),
          ],
        ),
      ],
    );
  }

  /// One chat bubble: the user's words right-aligned on a
  /// silver-tinted bubble, the AI's left-aligned on the plain
  /// surface; failures read as plain error text.
  Widget _buildChatBubble(_AiChatEntry entry) {
    if (entry.isError) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Icon(Icons.error_outline,
              size: 15, color: VydraColors.error),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              entry.text,
              style: const TextStyle(
                  fontSize: 12.5, color: VydraColors.error),
            ),
          ),
        ],
      );
    }
    return Align(
      alignment:
          entry.fromUser ? Alignment.centerRight : Alignment.centerLeft,
      child: Container(
        constraints:
            BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.78),
        decoration: BoxDecoration(
          color: entry.fromUser
              ? VydraColors.accentSoft
              : VydraColors.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: VydraColors.border),
        ),
        padding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Text(
          entry.text,
          style: const TextStyle(
              fontSize: 12.5, color: VydraColors.textPrimary),
        ),
      ),
    );
  }

  /// A plain-words section header inside the AI Edit Session
  /// card (Simple Door, Phase 8).
  Widget _doorSectionHeader(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.8,
        color: VydraColors.textTertiary,
      ),
    );
  }

  /// One Quick Edit card (Phase 8): plain words, one tap, and
  /// the plan it carries goes through the same check preview
  /// as every other plan before anything applies.
  Widget _quickEditTile({
    required IconData icon,
    required String title,
    required String blurb,
    required List<Map<String, dynamic>> Function() build,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: VydraColors.surface,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap:
              _planBusy ? null : () => _runQuickEdit(title, build),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: VydraColors.border),
            ),
            padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: <Widget>[
                Icon(icon, size: 19, color: VydraColors.silver),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: VydraColors.textPrimary),
                      ),
                      const SizedBox(height: 1),
                      Text(
                        blurb,
                        style: const TextStyle(
                            fontSize: 11.5,
                            color: VydraColors.textSecondary),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.arrow_forward_ios,
                    size: 12, color: VydraColors.textTertiary),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSessionCard() {
    final PlanCheck? check = _planCheck;
    return _aiCardShell(
      title: 'AI Edit Session',
      icon: Icons.psychology_outlined,
      children: <Widget>[
        const Text(
          'Change your video with words. Pick a ready-made edit '
          'below, or describe your own and let the AI app on '
          'this phone plan it. Vydra shows you exactly what '
          'will change before anything happens — and one Undo '
          'reverses the whole edit.',
          style: TextStyle(
              fontSize: 12, color: VydraColors.textSecondary),
        ),
        const SizedBox(height: 12),
        _doorSectionHeader('QUICK EDITS'),
        const SizedBox(height: 8),
        _quickEditTile(
          icon: Icons.movie_filter_outlined,
          title: 'Make it cinematic',
          blurb: 'Deeper shadows, softer colours, a gentle '
              'dark edge — the film look.',
          build: () => _allClipsGrade(<String, dynamic>{
            'contrast': 1.18,
            'saturation': 0.85,
            'temperature': -0.08,
            'tint': 0.05,
            'shadows': -0.2,
            'highlights': -0.1,
            'vignette': 0.3,
          }),
        ),
        _quickEditTile(
          icon: Icons.wb_sunny_outlined,
          title: 'Warm + fade in/out',
          blurb: 'Golden warmth, and the sound eases in and '
              'out at the ends.',
          build: _warmFadeSteps,
        ),
        _quickEditTile(
          icon: Icons.title,
          title: 'Title at the start',
          blurb: 'Your project name over the first seconds.',
          build: _titleSteps,
        ),
        _quickEditTile(
          icon: Icons.graphic_eq,
          title: 'Loud and even audio',
          blurb: 'Levels the sound out to a strong, even '
              'loudness.',
          build: () => <Map<String, dynamic>>[
            _doorStep('set_normalize', <String, dynamic>{
              'enabled': true,
            }),
          ],
        ),
        _quickEditTile(
          icon: Icons.light_mode_outlined,
          title: 'Brighten it up',
          blurb: 'Lifts dark, dull footage.',
          build: () => _allClipsGrade(<String, dynamic>{
            'exposure': 0.35,
            'brilliance': 0.25,
            'shadows': 0.2,
          }),
        ),
        _quickEditTile(
          icon: Icons.cloud_outlined,
          title: 'Soft and dreamy',
          blurb: 'Gentle faded tones, like an old photograph.',
          build: () => _allClipsGrade(<String, dynamic>{
            'fade': 0.35,
            'saturation': 0.9,
            'temperature': 0.12,
            'highlights': 0.15,
          }),
        ),
        _quickEditTile(
          icon: Icons.palette_outlined,
          title: 'Bold colours',
          blurb: 'Colours that pop — made for social feeds.',
          build: () => _allClipsGrade(<String, dynamic>{
            'saturation': 1.45,
            'vibrance': 0.35,
            'contrast': 1.1,
          }),
        ),
        _quickEditTile(
          icon: Icons.nightlight_outlined,
          title: 'Calm and quiet',
          blurb: 'Muted colours and softer sound.',
          build: _calmSteps,
        ),
        const SizedBox(height: 6),
        _doorSectionHeader('DESCRIBE YOUR EDIT'),
        const SizedBox(height: 8),
        TextField(
          controller: _askAiController,
          minLines: 2,
          maxLines: 3,
          style: const TextStyle(
            fontSize: 12.5,
            color: VydraColors.textPrimary,
          ),
          decoration: InputDecoration(
            hintText: 'What do you want to change?',
            hintStyle: const TextStyle(
                fontSize: 12.5, color: VydraColors.textTertiary),
            filled: true,
            fillColor: VydraColors.surface,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide:
                  const BorderSide(color: VydraColors.border),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide:
                  const BorderSide(color: VydraColors.border),
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: FilledButton.icon(
            onPressed: _planBusy ? null : _askMyAi,
            icon: const Icon(Icons.smart_toy_outlined, size: 16),
            label: const Text('Ask my AI'),
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Pick the AI app you already use (Gemini, ChatGPT…) '
          'in the share sheet. It replies with a link — tap it '
          'and Vydra opens here with the edit ready to check. '
          'If it replies with a block of text instead of a '
          'link, copy the whole reply and use Paste a plan '
          'below.',
          style: TextStyle(
              fontSize: 11, color: VydraColors.textTertiary),
        ),
        const SizedBox(height: 14),
        _doorSectionHeader('PASTE A PLAN (FOR AI ASSISTANTS)'),
        const SizedBox(height: 8),
        if (_simplePlanTitle != null) ...<Widget>[
          Container(
            decoration: BoxDecoration(
              color: VydraColors.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: VydraColors.border),
            ),
            padding:
                const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              children: <Widget>[
                const Icon(Icons.auto_awesome,
                    size: 16, color: VydraColors.silver),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _simplePlanTitle!,
                    style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: VydraColors.textPrimary),
                  ),
                ),
                TextButton(
                  onPressed: _planBusy ? null : _clearSimplePlan,
                  child: const Text('Start over'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 6),
          const Text(
            'Here is what this edit will do — nothing changes '
            'until you tap Apply below.',
            style: TextStyle(
                fontSize: 11.5, color: VydraColors.textSecondary),
          ),
        ] else ...<Widget>[
          TextField(
            controller: _planTextController,
            minLines: 4,
            maxLines: 8,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textPrimary,
              fontFamily: 'monospace',
            ),
            decoration: InputDecoration(
              hintText: '{"steps": [{"action": "…", "args": {…}}]}',
              hintStyle: const TextStyle(
                  fontSize: 12, color: VydraColors.textTertiary),
              filled: true,
              fillColor: VydraColors.surface,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide:
                    const BorderSide(color: VydraColors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
                borderSide:
                    const BorderSide(color: VydraColors.border),
              ),
            ),
            onChanged: (_) {
              if (_planCheck != null) {
                setState(() {
                  _planCheck = null;
                  _planEnv = null;
                });
              }
            },
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: _planBusy ? null : _pastePlan,
                icon: const Icon(Icons.content_paste, size: 15),
                label: const Text('Paste'),
              ),
              const SizedBox(width: 8),
              OutlinedButton.icon(
                onPressed: _planBusy ? null : _checkPlan,
                icon: const Icon(Icons.fact_check_outlined, size: 15),
                label: const Text('Check plan'),
              ),
            ],
          ),
        ],
        if (_planNote != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _planNote!,
            style: const TextStyle(
                fontSize: 12, color: VydraColors.textSecondary),
          ),
        ],
        if (check != null) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            check.parseError ?? check.summaryLine,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: check.parseError != null
                  ? VydraColors.error
                  : VydraColors.textPrimary,
            ),
          ),
          for (final PlanStepOutcome o in check.outcomes)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    o.ok
                        ? Icons.check_circle_outline
                        : Icons.cancel_outlined,
                    size: 15,
                    color: o.ok
                        ? VydraColors.silver
                        : VydraColors.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '${o.index + 1}. ${o.ok ? o.did : o.error}',
                      style: TextStyle(
                        fontSize: 12,
                        color: o.ok
                            ? VydraColors.textSecondary
                            : VydraColors.error,
                      ),
                    ),
                  ),
                  if (o.premium)
                    Container(
                      margin: const EdgeInsets.only(left: 6),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: VydraColors.accentSoft,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Text(
                        'Pass',
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                          color: VydraColors.silver,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          if (check.allOk) ...<Widget>[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _planBusy ? null : _applyPlan,
                icon: const Icon(Icons.playlist_add_check, size: 16),
                label: const Text('Apply plan'),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _planBusy ? null : _applyPlanInBackground,
                icon: const Icon(Icons.run_circle_outlined, size: 16),
                label: const Text('Apply + export in background'),
              ),
            ),
          ],
        ],
        const SizedBox(height: 10),
        const Text(
          'Honest limits: plans cannot set a per-clip fit or '
          'look, add transitions (Vydra joins clips with straight '
          'cuts), or store a DJ blend — those steps are refused '
          'at check time, with the reason shown. AI Edit Session '
          'is a Vydra Pass feature: checking a plan is free, and '
          'applying one needs Pass once your trial has ended.',
          style:
              TextStyle(fontSize: 11, color: VydraColors.textTertiary),
        ),
      ],
    );
  }

  /// The A-track entry the audio tools target, when an audio
  /// entry is selected on the timeline.
  ({int track, int index, OverlayClip entry})? get _audioEntryTarget {
    final ({bool video, int track, int index})? sel = _selectedOverlay;
    if (sel == null || sel.video) return null;
    if (sel.track < 0 || sel.track >= _aTracks.length) return null;
    final List<OverlayClip> track = _aTracks[sel.track];
    if (sel.index < 0 || sel.index >= track.length) return null;
    return (track: sel.track, index: sel.index, entry: track[sel.index]);
  }

  int get _audioClipTarget {
    // An A1 segment selection targets its clip's sound in the
    // Audio tab too — the segment IS an audio selection.
    final ({int clip, int seg})? a1 = _validA1Sel;
    if (a1 != null) return a1.clip;
    final int? selected = _validSelectedClip;
    if (selected != null) return selected;
    if (_currentClipIndex >= 0 && _currentClipIndex < _clips.length) {
      return _currentClipIndex;
    }
    return 0;
  }

  /// The settings the panels edit: the entry's when an entry is
  /// targeted, else the clip's.
  AudioSettings? get _audioTargetSettings {
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e != null) return e.entry.audio;
    if (_clips.isEmpty) return null;
    return _clips[_audioClipTarget].audio;
  }

  int get _audioTargetDurationMs {
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e != null) return e.entry.durationMs;
    if (_clips.isEmpty) return 0;
    return _clips[_audioClipTarget].editDurationMs;
  }

  String get _audioTargetLabel {
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e != null) return 'A${e.track + 2} entry ${e.index + 1}';
    if (_clips.isEmpty) return 'no clip';
    return 'clip ${_audioClipTarget + 1} of ${_clips.length}';
  }

  int _lastPassSnackMs = 0;

  /// The shared Vydra Pass gate for editor actions (M5) — one
  /// of several independent gate sites, per the shield's
  /// scattered-verification design. Returns true when the
  /// action may proceed. When the trial has ended without a
  /// Pass it refuses, with a plain-words snack (throttled,
  /// because continuous controls can reach a gate many times a
  /// second) and, for discrete actions, a route to the Premium
  /// screen. While the entitlement state is still loading it
  /// never traps the user on the race.
  bool _passGateOpen(String feature, {bool routeToPaywall = false}) {
    final PremiumController pc = PremiumController.instance;
    if (!pc.loaded) return true;
    if (pc.featuresOpenNow()) return true;
    final int now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastPassSnackMs > 4000) {
      _lastPassSnackMs = now;
      _showSnack(
        context,
        '$feature is a Vydra Pass feature — your trial has ended.',
      );
      if (routeToPaywall) openPremiumScreen(context);
    }
    return false;
  }

  bool _sameEnvelopePoints(List<EnvelopePoint> a, List<EnvelopePoint> b) {
    if (a.length != b.length) return false;
    for (int i = 0; i < a.length; i++) {
      if (a[i].tMs != b[i].tMs || a[i].db != b[i].db) return false;
    }
    return true;
  }

  bool _samePump(BeatPump? a, BeatPump? b) {
    if (identical(a, b)) return true;
    if (a == null || b == null) return false;
    return a.depthDb == b.depthDb &&
        a.rate == b.rate &&
        a.attack == b.attack &&
        a.release == b.release &&
        a.shape == b.shape &&
        a.bpm == b.bpm &&
        a.offsetMs == b.offsetMs;
  }

  Future<void> _applyTargetAudio(AudioSettings next) async {
    // Vydra Pass gate (M5): a change that sets or reshapes a
    // Pass structure — a non-empty volume envelope, a beat
    // pump — is a premium action and is refused here, at the
    // funnel every audio panel writes through. Clearing either
    // structure (empty envelope, pump removed) stays free,
    // like the door's clear_* actions: a user can always take
    // a premium feature back off their project.
    final AudioSettings? current = _audioTargetSettings;
    if (current != null) {
      final bool pumpSet = !_samePump(current.beatPump, next.beatPump) &&
          next.beatPump != null;
      final bool envelopeSet = next.envelope.isNotEmpty &&
          !_sameEnvelopePoints(current.envelope, next.envelope);
      if (pumpSet && !_passGateOpen('Beat Pump')) return;
      if (envelopeSet && !_passGateOpen('Volume Envelope')) return;
    }
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e != null) {
      setState(() {
        _aTracks[e.track][e.index] = e.entry.copyWith(audio: next);
      });
      await _persistOverlays();
      return;
    }
    if (_clips.isEmpty) return;
    final int target = _audioClipTarget;
    setState(() {
      _clips[target] = _clips[target].copyWith(audio: next);
    });
    await _persistClips();
    _applyMainVolume();
  }

  /// Builds the native spec for a clip/entry's settings.
  AudioProcessSpec _specFor(
    AudioSettings s, {
    bool voice = false,
    List<({int startMs, int endMs, bool muted})>? audioSegs,
  }) {
    return AudioProcessSpec(
      volume: s.volume,
      fadeInMs: s.fadeInMs,
      fadeOutMs: s.fadeOutMs,
      // A1 segment mutes (CLIP renders only — entries pass no
      // segments): the muted ranges of the clip's resolved
      // segmentation, in the render's own span clock, baked
      // exactly by the native pass.
      muteRanges: <Map<String, Object?>>[
        if (audioSegs != null)
          for (final ({int startMs, int endMs, bool muted}) seg
              in audioSegs)
            if (seg.muted)
              <String, Object?>{
                'startMs': seg.startMs,
                'endMs': seg.endMs,
              },
      ],
      envelope: <Map<String, Object?>>[
        for (final EnvelopePoint pt in s.envelope)
          <String, Object?>{'t': pt.tMs, 'db': pt.db},
      ],
      beatPump: s.beatPump == null
          ? null
          : <String, Object?>{
              'depth_db': s.beatPump!.depthDb,
              'rate': s.beatPump!.rate,
              'attack': s.beatPump!.attack,
              'release': s.beatPump!.release,
              'shape': s.beatPump!.shape,
              if (s.beatPump!.bpm != null) 'bpm': s.beatPump!.bpm,
              'offset_ms': s.beatPump!.offsetMs,
            },
      gridBpm: widget.project.beatGrid?.bpm,
      gridOffsetMs: widget.project.beatGrid?.offsetMs ?? 0,
      normalize: widget.project.normalizeAudio,
      voiceEnhance: voice,
      noiseStrength: s.noiseStrength,
      noiseGateDb: s.noiseGateDb,
    );
  }

  /// Renders the targeted clip/entry's audio settings natively
  /// and stores the derived file on the model.
  Future<void> _renderTargetAudio({bool voice = false}) async {
    if (_audioBusy) return;
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    setState(() => _audioBusy = true);
    try {
      if (e != null) {
        final OverlayClip entry = e.entry;
        final AudioRenderResult r = await processAudioClip(
          sourcePath: entry.sourcePath,
          startMs: entry.sourceInMs,
          endMs: entry.sourceInMs + entry.durationMs,
          spec: _specFor(entry.audio, voice: voice),
          keepVideo: false,
          operationId: 'audio-${DateTime.now().microsecondsSinceEpoch}',
        );
        if (!mounted) return;
        if (!_entryStillCurrent(e)) {
          // The entry changed (or went away) while its render
          // ran: drop the render rather than write it onto
          // whichever entry now sits at the index.
          _showSnack(
            context,
            'That entry changed while rendering — render discarded',
          );
          return;
        }
        setState(() {
          _aTracks[e.track][e.index] = entry.copyWith(
            audioRenderPath: r.path,
            audioRenderKind: voice ? 'voice' : 'custom',
            audioRenderSignature:
                entry.audioRenderKey(widget.project.normalizeAudio),
          );
        });
        await _persistOverlays();
      } else {
        if (_clips.isEmpty) return;
        final int target = _audioClipTarget;
        final EditClip clip = _clips[target];
        final AudioRenderResult r = await processAudioClip(
          // Re-rendering reads the stage BELOW the audio render
          // (pre-render ?? reversed ?? source), never the old
          // audio render itself.
          sourcePath: clip.preRenderPath ?? clip.reversedPath ?? clip.sourcePath,
          startMs: (clip.preRenderPath != null || clip.reversedPath != null)
              ? 0
              : clip.startMs,
          endMs: (clip.preRenderPath != null || clip.reversedPath != null)
              ? clip.durationMs
              : clip.endMs,
          spec: _specFor(
            clip.audio,
            voice: voice,
            audioSegs: clip.resolvedAudioSegs(),
          ),
          keepVideo: true,
          operationId: 'audio-${DateTime.now().microsecondsSinceEpoch}',
        );
        if (!mounted) return;
        if (target >= _clips.length || !_sameClip(_clips[target], clip)) {
          // The clip changed (or went away) while its render
          // ran: drop the render rather than write it onto
          // whichever clip now sits at the index.
          _showSnack(
            context,
            'That clip changed while rendering — render discarded',
          );
          return;
        }
        setState(() {
          _clips[target] = clip.copyWith(
            audioRenderPath: r.path,
            audioRenderKind: voice ? 'voice' : 'custom',
            audioRenderSignature:
                clip.audioRenderKey(widget.project.normalizeAudio),
          );
        });
        await _persistClips();
        await _loadClipAt(target, clip.startMs);
      }
      if (mounted) {
        _showSnack(
          context,
          voice ? 'Voice Enhance rendered' : 'Audio rendered',
        );
      }
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(context, err.message ?? 'Audio render failed (${err.code}).');
      }
    } catch (err) {
      if (mounted) _showSnack(context, 'Audio render failed: $err');
    } finally {
      if (mounted) setState(() => _audioBusy = false);
    }
  }

  Future<void> _removeTargetAudioRender() async {
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e != null) {
      setState(() {
        _aTracks[e.track][e.index] = e.entry.copyWith(clearAudioRender: true);
      });
      await _persistOverlays();
      return;
    }
    if (_clips.isEmpty) return;
    final int target = _audioClipTarget;
    setState(() {
      _clips[target] = _clips[target].copyWith(clearAudioRender: true);
    });
    await _persistClips();
    await _loadClipAt(target, _clips[target].startMs);
  }

  /// Export gate: renders every clip/entry whose audio settings
  /// are unrendered or dirty. Throws on any failure — export
  /// never writes an approximation silently.
  Future<void> _ensureAudioRenders() async {
    final bool norm = widget.project.normalizeAudio;
    for (int i = 0; i < _clips.length; i++) {
      final EditClip clip = _clips[i];
      // A clip whose only audio state is A1 segment mutes
      // still needs its render — the mutes live there.
      if (clip.audio.isDefault &&
          !clip.hasAudioRender &&
          !clip.hasAudioSegMutes) {
        continue;
      }
      if (clip.hasAudioRender && !clip.audioRenderDirty(norm)) continue;
      final AudioRenderResult r = await processAudioClip(
        sourcePath: clip.preRenderPath ?? clip.reversedPath ?? clip.sourcePath,
        startMs: clip.hasDerived && clip.audioRenderPath == null
            ? clip.effectiveStartMs
            : (clip.preRenderPath != null || clip.reversedPath != null
                ? 0
                : clip.startMs),
        endMs: clip.hasDerived && clip.audioRenderPath == null
            ? clip.effectiveEndMs
            : (clip.preRenderPath != null || clip.reversedPath != null
                ? clip.durationMs
                : clip.endMs),
        spec: _specFor(
          clip.audio,
          audioSegs: clip.resolvedAudioSegs(),
        ),
        keepVideo: true,
        operationId: 'export-audio-$i',
      );
      _clips[i] = clip.copyWith(
        audioRenderPath: r.path,
        audioRenderKind: clip.audioRenderKind ?? 'custom',
        audioRenderSignature: clip.audioRenderKey(norm),
      );
    }
    for (int t = 0; t < _aTracks.length; t++) {
      for (int i = 0; i < _aTracks[t].length; i++) {
        final OverlayClip entry = _aTracks[t][i];
        if (entry.audio.isDefault && !entry.hasAudioRender) continue;
        if (entry.hasAudioRender && !entry.audioRenderDirty(norm)) continue;
        final AudioRenderResult r = await processAudioClip(
          sourcePath: entry.sourcePath,
          startMs: entry.sourceInMs,
          endMs: entry.sourceInMs + entry.durationMs,
          spec: _specFor(entry.audio),
          keepVideo: false,
          operationId: 'export-audio-a$t-$i',
        );
        _aTracks[t][i] = entry.copyWith(
          audioRenderPath: r.path,
          audioRenderKind: entry.audioRenderKind ?? 'custom',
          audioRenderSignature: entry.audioRenderKey(norm),
        );
      }
    }
    widget.project.clips = List<EditClip>.of(_clips);
    widget.project.aTracks = _aTracks
        .map((List<OverlayClip> t) => List<OverlayClip>.of(t))
        .toList();
    await widget.store.update(widget.project);
  }

  /// The live preview gain of the current V1 clip at the
  /// playhead (1.0 when its audio is rendered or neutral).
  double _previewClipGain() {
    if (_clips.isEmpty) return 1.0;
    final EditClip clip = _clips[_currentClipIndex.clamp(0, _clips.length - 1)];
    if (clip.hasAudioRender &&
        !clip.audioRenderDirty(widget.project.normalizeAudio)) {
      return 1.0;
    }
    if (clip.audio.isDefault) return 1.0;
    final VideoPlayerController? c = _controller;
    if (c == null || !c.value.isInitialized) return 1.0;
    final int localMs = ((c.value.position.inMilliseconds -
                clip.effectiveStartMs) /
            (clip.speed > 0 ? clip.speed : 1.0))
        .round()
        .clamp(0, clip.editDurationMs)
        .toInt();
    final double g =
        clip.audio.gainAt(localMs, clip.editDurationMs, widget.project.beatGrid);
    return g.clamp(0.0, 1.0).toDouble();
  }

  // ---- Beat grid ----

  Future<void> _analyseBeatGrid() async {
    if (_audioBusy) return;
    String? source;
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e != null) {
      source = e.entry.sourcePath;
    } else if (_clips.isNotEmpty) {
      source = _clips.first.sourcePath;
    }
    if (source == null) {
      _showSnack(context, 'Import media first');
      return;
    }
    setState(() => _audioBusy = true);
    try {
      final BeatGridResult r = await analyzeBeatsNative(sourcePath: source);
      if (!mounted) return;
      setState(() {
        widget.project.beatGrid = BeatGrid(bpm: r.bpm, offsetMs: r.offsetMs);
      });
      _pushHistory();
      await widget.store.update(widget.project);
      _showSnack(
        context,
        'Beat grid: ${r.bpm.toStringAsFixed(1)} BPM, offset ${r.offsetMs} ms',
      );
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(context, err.message ?? 'Beat analysis failed (${err.code}).');
      }
    } finally {
      if (mounted) setState(() => _audioBusy = false);
    }
  }

  Future<void> _clearBeatGrid() async {
    setState(() {
      widget.project.beatGrid = null;
      widget.project.snapToBeat = false;
    });
    _pushHistory();
    await widget.store.update(widget.project);
  }

  // ---- DJ blend ----

  String _entryKey(int track, int index) => 'a$track:$index';

  ({int track, int index, OverlayClip entry})? _entryByKey(String? key) {
    if (key == null) return null;
    final List<String> parts = key.split(':');
    if (parts.length != 2) return null;
    final int track = int.tryParse(parts[0].substring(1)) ?? -1;
    final int index = int.tryParse(parts[1]) ?? -1;
    if (track < 0 || track >= _aTracks.length) return null;
    if (index < 0 || index >= _aTracks[track].length) return null;
    return (track: track, index: index, entry: _aTracks[track][index]);
  }

  Future<void> _runDjBlend() async {
    if (!_passGateOpen('DJ Blend', routeToPaywall: true)) return;
    final ({int track, int index, OverlayClip entry})? a = _entryByKey(_blendAKey);
    final ({int track, int index, OverlayClip entry})? b = _entryByKey(_blendBKey);
    if (a == null || b == null || _blendAKey == _blendBKey) {
      _showSnack(context, 'Pick two different A-track entries');
      return;
    }
    if (_audioBusy) return;
    setState(() => _audioBusy = true);
    try {
      final BlendResult r = await blendAudioNative(
        sourceA: a.entry.sourcePath,
        sourceB: b.entry.sourcePath,
        beats: _blendBeats,
        // No tempo match is requested (audit F11): the native
        // pass does not stretch tempo, and the panel no longer
        // offers a switch pretending otherwise.
        tempoMatch: false,
        aVolume: a.entry.audio.volume,
        bVolume: b.entry.audio.volume,
        operationId: 'blend-${DateTime.now().microsecondsSinceEpoch}',
      );
      if (!mounted) return;
      if (!_entryStillCurrent(a) || !_entryStillCurrent(b)) {
        // An entry changed (or went away) while the blend
        // rendered: removing by the stale indices could take
        // out the wrong entries, so the blend is dropped.
        _showSnack(
          context,
          'An entry changed while blending — blend discarded',
        );
        return;
      }
      // One mixed entry replaces both sources on A's track,
      // spanning A-start to B-end; a single persist (one undo
      // step) restores them.
      final int start = a.entry.startOffsetMs;
      final int end = b.entry.endOffsetMs > a.entry.endOffsetMs
          ? b.entry.endOffsetMs
          : a.entry.endOffsetMs;
      final OverlayClip mixed = OverlayClip(
        sourcePath: r.path,
        startOffsetMs: start,
        durationMs: (end - start).clamp(1, r.durationMs).toInt(),
        sourceInMs: 0,
      );
      setState(() {
        final List<OverlayClip> trackA =
            List<OverlayClip>.of(_aTracks[a.track]);
        final List<OverlayClip> trackB =
            List<OverlayClip>.of(_aTracks[b.track]);
        if (a.track == b.track) {
          final int lo = a.index < b.index ? a.index : b.index;
          final int hi = a.index < b.index ? b.index : a.index;
          trackA.removeAt(hi);
          trackA.removeAt(lo);
          trackA.insert(lo, mixed);
          _aTracks[a.track] = trackA;
        } else {
          trackA.removeAt(a.index);
          trackA.insert(a.index, mixed);
          trackB.removeAt(b.index);
          _aTracks[a.track] = trackA;
          _aTracks[b.track] = trackB;
        }
        _selectedOverlay = null;
        _blendAKey = null;
        _blendBKey = null;
      });
      await _persistOverlays();
      _showSnack(context, 'DJ blend rendered — ${r.note}');
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(context, err.message ?? 'Blend failed (${err.code}).');
      }
    } catch (err) {
      if (mounted) _showSnack(context, 'Blend failed: $err');
    } finally {
      if (mounted) setState(() => _audioBusy = false);
    }
  }

  // ---- A1 audio segments + Separate audio ----

  /// Splits the selected A1 AUDIO segment at the playhead: a
  /// boundary lands in the clip's audio segmentation and
  /// NOTHING else changes — the picture is not cut, playback
  /// stays continuous, the video clip list is untouched. The
  /// selection lands on the new segment starting at the split.
  void _splitAudioSegAtPlayhead() {
    final ({int clip, int seg})? sel = _validA1Sel;
    final VideoPlayerController? c = _controller;
    if (sel == null || c == null || !c.value.isInitialized) return;
    final EditClip clip = _clips[sel.clip];
    final int editMs = _editPositionMs(c.value.position.inMilliseconds);
    final int localEditMs = editMs - _clipStartOffset(sel.clip);
    if (localEditMs < 0 || localEditMs > clip.editDurationMs) {
      _showSnack(context, 'The playhead is not over that clip');
      return;
    }
    final double rate = clip.speed > 0 ? clip.speed : 1.0;
    final int spanMs = (localEditMs * rate).round();
    final List<({int startMs, int endMs, bool muted})> segs =
        clip.resolvedAudioSegs();
    if (sel.seg >= segs.length) return;
    final ({int startMs, int endMs, bool muted}) seg = segs[sel.seg];
    if (spanMs <= seg.startMs + _minSegmentMs ||
        spanMs >= seg.endMs - _minSegmentMs) {
      _showSnack(
        context,
        'Playhead must sit inside the audio part, away from '
        'its edges, to split it',
      );
      return;
    }
    VydraHaptics.action();
    final List<AudioSeg> next = <AudioSeg>[
      for (int i = 0; i < segs.length; i++)
        if (i == sel.seg) ...<AudioSeg>[
          AudioSeg(endMs: spanMs, muted: segs[i].muted),
          AudioSeg(endMs: segs[i].endMs, muted: segs[i].muted),
        ] else
          AudioSeg(endMs: segs[i].endMs, muted: segs[i].muted),
    ];
    // Stored form drops a trailing end at the span end (the
    // resolver closes the last segment itself).
    if (next.isNotEmpty && next.last.endMs >= clip.durationMs) {
      next.removeLast();
      if (segs.last.muted) {
        next.add(AudioSeg(endMs: clip.durationMs, muted: true));
      }
    }
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == sel.clip
              ? _clips[i].copyWith(
                  audioSegs: next,
                  clearAudioRender: true,
                )
              : _clips[i],
      ];
      _a1Sel = (clip: sel.clip, seg: sel.seg + 1);
    });
    _persistClips();
  }

  /// Writes a new segmentation (or whole-clip mute state) for
  /// one clip and persists it as ONE undo step.
  void _setClipAudioSegs(int clipIndex, List<AudioSeg> segs) {
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == clipIndex
              ? _clips[i].copyWith(
                  audioSegs: segs,
                  clearAudioRender: true,
                )
              : _clips[i],
      ];
    });
    _persistClips();
    _applyMainVolume();
  }

  /// The selected segment's stored-form list with [index]'s
  /// mute flag set to [muted].
  List<AudioSeg> _segsWithMute(EditClip clip, int index, bool muted) {
    final List<({int startMs, int endMs, bool muted})> segs =
        clip.resolvedAudioSegs();
    final List<AudioSeg> next = <AudioSeg>[
      for (int i = 0; i < segs.length; i++)
        AudioSeg(endMs: segs[i].endMs, muted: i == index ? muted : segs[i].muted),
    ];
    if (next.isNotEmpty && next.last.endMs >= clip.durationMs) {
      final bool lastMuted = next.last.muted;
      next.removeLast();
      if (lastMuted) {
        next.add(AudioSeg(endMs: clip.durationMs, muted: true));
      }
    }
    return next;
  }

  /// Per-part mute for the selected A1 segment: silences (or
  /// restores) just that stretch of sound; the picture and the
  /// rest of the clip keep playing.
  void _toggleSelectedAudioSegMuted() {
    final ({int clip, int seg})? sel = _validA1Sel;
    if (sel == null) return;
    final EditClip clip = _clips[sel.clip];
    final List<({int startMs, int endMs, bool muted})> segs =
        clip.resolvedAudioSegs();
    _setClipAudioSegs(
      sel.clip,
      _segsWithMute(clip, sel.seg, !segs[sel.seg].muted),
    );
  }

  /// Delete for the selected A1 segment: its sound is removed
  /// (the segment goes silent) — the picture keeps playing
  /// and the timing holds, so nothing after it shifts. This
  /// is the only honest "delete" for a welded lane; the snack
  /// says exactly that.
  void _silenceSelectedAudioSeg() {
    final ({int clip, int seg})? sel = _validA1Sel;
    if (sel == null) return;
    final EditClip clip = _clips[sel.clip];
    _setClipAudioSegs(sel.clip, _segsWithMute(clip, sel.seg, true));
    _showSnack(
      context,
      'Sound removed for that part — the picture keeps '
      'playing, so nothing shifts out of sync',
    );
  }

  /// Separate audio: detaches the selected V1 clip's sound —
  /// or the selected A1 segment's sound — into an entry on the
  /// first A-track with room (creating A2 when there is none),
  /// sample-aligned at the same edit position, and mutes the
  /// welded original so nothing doubles. ONE undo step (a
  /// single combined persist below). The detached entry is
  /// left selected, ready to split/move/edit like any entry.
  ///
  /// Export identity (speed 1×): before, the composition's
  /// main sequence carried this clip unmuted from its effective
  /// source over its span; after, the main item is per-part
  /// muted (audio removed) and the A-track sequence carries
  /// THE SAME effective file over THE SAME source range at
  /// THE SAME edit offset — the mix sums to the same sound.
  /// A clean audio render stays the source (settings already
  /// baked; the entry takes neutral settings); a dirty or
  /// unrendered one is NOT reused — the entry reads the raw
  /// source and carries the clip's settings, rendered by the
  /// entry render path before export, so nothing double-applies.
  Future<void> _separateAudio() async {
    final ({int clip, int seg})? a1 = _validA1Sel;
    final int? clipIndex = a1?.clip ?? _validSelectedClip;
    if (clipIndex == null || clipIndex < 0 || clipIndex >= _clips.length) {
      _showSnack(context, 'Select a clip or an audio part first');
      return;
    }
    final EditClip clip = _clips[clipIndex];
    if (clip.isReversed && clip.reversedNoAudio) {
      _showSnack(
        context,
        'This clip\'s reversed copy has no sound to separate',
      );
      return;
    }
    if (clip.speed != 1.0) {
      _showSnack(
        context,
        'Separate audio needs normal speed — this clip plays '
        'at ${clip.speed}×. Set it to 1× first, or split and '
        'mute its sound right on A1 instead',
      );
      return;
    }
    // The range being detached, in span coordinates: the whole
    // clip, or the selected segment.
    int segStart = 0;
    int segEnd = clip.durationMs;
    if (a1 != null) {
      final List<({int startMs, int endMs, bool muted})> segs =
          clip.resolvedAudioSegs();
      segStart = segs[a1.seg].startMs;
      segEnd = segs[a1.seg].endMs;
    }
    final bool norm = widget.project.normalizeAudio;
    final bool cleanRender =
        clip.hasAudioRender && !clip.audioRenderDirty(norm);
    final String entrySource;
    final int entrySourceIn;
    final AudioSettings entryAudio;
    if (cleanRender) {
      entrySource = clip.effectiveSourcePath;
      entrySourceIn = clip.effectiveStartMs + segStart;
      entryAudio = const AudioSettings();
    } else {
      entrySource = clip.preRenderPath ?? clip.reversedPath ?? clip.sourcePath;
      final int baseIn = (clip.preRenderPath != null || clip.reversedPath != null)
          ? 0
          : clip.startMs;
      entrySourceIn = baseIn + segStart;
      entryAudio = a1 == null
          ? clip.audio
          : clip.audio.copyWith(
              envelope: const <EnvelopePoint>[],
              clearBeatPump: true,
              fadeInMs: 0,
              fadeOutMs: 0,
            );
    }
    final int startOffset = _clipStartOffset(clipIndex) + segStart;
    final int duration = segEnd - segStart;
    final OverlayClip entry = OverlayClip(
      sourcePath: entrySource,
      startOffsetMs: startOffset,
      durationMs: duration,
      sourceInMs: entrySourceIn,
      audio: entryAudio,
    );
    // First A-track whose entries leave the range free; a new
    // track (A2 when there are none) when every track is busy
    // there.
    int targetTrack = -1;
    for (int t = 0; t < _aTracks.length; t++) {
      final bool overlaps = _aTracks[t].any(
        (OverlayClip e) =>
            startOffset < e.endOffsetMs &&
            e.startOffsetMs < startOffset + duration,
      );
      if (!overlaps) {
        targetTrack = t;
        break;
      }
    }
    _pushHistory();
    setState(() {
      if (targetTrack < 0) {
        targetTrack = _aTracks.length;
        _aTracks = <List<OverlayClip>>[
          ..._aTracks,
          <OverlayClip>[],
        ];
        _aTrackMuted = <bool>[..._aTrackMuted, false];
        _aPlayers = <_TrackPlayer>[..._aPlayers, _TrackPlayer()];
      }
      final List<OverlayClip> track = <OverlayClip>[
        ..._aTracks[targetTrack],
        entry,
      ]..sort(
          (OverlayClip a, OverlayClip b) =>
              a.startOffsetMs.compareTo(b.startOffsetMs),
        );
      _aTracks = <List<OverlayClip>>[
        for (int t = 0; t < _aTracks.length; t++)
          t == targetTrack ? track : _aTracks[t],
      ];
      // Silence the welded original: whole-clip mute, or just
      // the detached segment's mute.
      if (a1 == null) {
        _clips = <EditClip>[
          for (int i = 0; i < _clips.length; i++)
            i == clipIndex ? _clips[i].copyWith(muted: true) : _clips[i],
        ];
      } else {
        _clips = <EditClip>[
          for (int i = 0; i < _clips.length; i++)
            i == clipIndex
                ? _clips[i].copyWith(
                    audioSegs: _segsWithMute(clip, a1.seg, true),
                    clearAudioRender: true,
                  )
                : _clips[i],
        ];
      }
      _selectedOverlay =
          (video: false, track: targetTrack, index: track.indexOf(entry));
      _selectedClip = null;
      _a1Sel = null;
    });
    // ONE combined persist for the single undo step (history
    // was pushed above, before any mutation).
    widget.project.clips = List<EditClip>.of(_clips);
    widget.project.segments = null;
    widget.project.trimStartMs = null;
    widget.project.trimEndMs = null;
    widget.project.aTracks = _aTracks
        .map((List<OverlayClip> t) => List<OverlayClip>.of(t))
        .toList();
    widget.project.aTrackMuted = List<bool>.of(_aTrackMuted);
    widget.project.hasA2 = _aTracks.isNotEmpty;
    widget.project.a2Clips =
        _aTracks.isEmpty ? null : List<OverlayClip>.of(_aTracks.first);
    await widget.store.update(widget.project);
    _applyMainVolume();
    _syncOverlayPlayers();
    if (!mounted) return;
    _showSnack(
      context,
      'Audio separated onto ${_audioTrackLabel(targetTrack)} — '
      'the clip\'s own sound is muted so nothing doubles',
    );
  }

  // ---- Audio split ----

  /// Splits the targeted A-track entry at the playhead; with a
  /// V1 clip targeted it runs the V1 split (A1 splits with V1).
  void _audioSplit() {
    // An A1 segment selection splits the AUDIO only — the
    // picture is never cut by an audio split.
    if (_validA1Sel != null) {
      _splitAudioSegAtPlayhead();
      return;
    }
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (e == null) {
      _splitAtPlayhead();
      return;
    }
    final VideoPlayerController? c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final int editMs = _editPositionMs(c.value.position.inMilliseconds);
    final OverlayClip entry = e.entry;
    final int local = editMs - entry.startOffsetMs;
    if (local <= _minSegmentMs || local >= entry.durationMs - _minSegmentMs) {
      _showSnack(context, 'Playhead must sit inside the entry, away from its edges, to split it');
      return;
    }
    // Envelope points are clip-local: points before the split
    // stay with the first half; points after it move to the
    // second half re-based. The pump copies to both halves.
    final List<EnvelopePoint> firstPts = <EnvelopePoint>[
      for (final EnvelopePoint pt in entry.audio.envelope)
        if (pt.tMs < local) pt,
    ];
    final List<EnvelopePoint> secondPts = <EnvelopePoint>[
      for (final EnvelopePoint pt in entry.audio.envelope)
        if (pt.tMs >= local)
          EnvelopePoint(tMs: pt.tMs - local, db: pt.db),
    ];
    final OverlayClip first = entry.copyWith(
      durationMs: local,
      audio: entry.audio.copyWith(envelope: firstPts),
      clearAudioRender: true,
    );
    final OverlayClip second = entry.copyWith(
      startOffsetMs: entry.startOffsetMs + local,
      durationMs: entry.durationMs - local,
      sourceInMs: entry.sourceInMs + local,
      audio: entry.audio.copyWith(envelope: secondPts),
      clearAudioRender: true,
    );
    setState(() {
      _aTracks[e.track] = <OverlayClip>[
        ..._aTracks[e.track].sublist(0, e.index),
        first,
        second,
        ..._aTracks[e.track].sublist(e.index + 1),
      ];
      _selectedOverlay = (video: false, track: e.track, index: e.index + 1);
    });
    HapticFeedback.selectionClick();
    _persistOverlays();
  }

  // ---- Panels ----

  Widget _audioCardShell(String title, IconData icon, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: VydraColors.surfaceSheen,
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 18, color: VydraColors.silver),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '$title · $_audioTargetLabel',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
              ),
              if (_audioBusy)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
            ],
          ),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    );
  }

  Widget _audioSliderRow(
    String label,
    double value,
    double min,
    double max,
    String valueText,
    ValueChanged<double> onChanged,
  ) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 92,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            onChanged: onChanged,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAudioPanel() {
    switch (_audioPanel) {
      case 'tools':
        return _buildAudioToolsCard();
      case 'envelope':
        return _buildEnvelopeCard();
      case 'grid':
        return _buildBeatGridCard();
      case 'pump':
        return _buildBeatPumpCard();
      case 'blend':
        return _buildDjBlendCard();
      case 'voice':
        return _buildVoiceCard();
      case 'noise':
        return _buildNoiseReduceCard();
      default:
        return _buildAudioToolsCard();
    }
  }

  Widget _buildAudioToolsCard() {
    final AudioSettings? s = _audioTargetSettings;
    if (s == null) return _audioCardShell('Audio Tools', Icons.audiotrack,
        <Widget>[const Text('Import media first')]);
    final int dur = _audioTargetDurationMs;
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    final bool hasRender = e != null
        ? e.entry.hasAudioRender
        : (_clips.isNotEmpty && _clips[_audioClipTarget].hasAudioRender);
    final bool dirty = e != null
        ? e.entry.audioRenderDirty(widget.project.normalizeAudio) ||
            e.entry.audioUnrendered
        : (_clips.isNotEmpty &&
            (_clips[_audioClipTarget]
                    .audioRenderDirty(widget.project.normalizeAudio) ||
                _clips[_audioClipTarget].audioUnrendered));
    return _audioCardShell('Audio Tools', Icons.audiotrack, <Widget>[
      _audioSliderRow(
        'Volume',
        s.volume * 100,
        0,
        200,
        '${(s.volume * 100).round()}%',
        (double v) => _applyTargetAudio(s.copyWith(volume: v / 100.0)),
      ),
      _audioSliderRow(
        'Fade in',
        s.fadeInMs.toDouble(),
        0,
        dur.toDouble().clamp(1, 1 << 30).toDouble(),
        '${s.fadeInMs} ms',
        (double v) => _applyTargetAudio(s.copyWith(fadeInMs: v.round())),
      ),
      _audioSliderRow(
        'Fade out',
        s.fadeOutMs.toDouble(),
        0,
        dur.toDouble().clamp(1, 1 << 30).toDouble(),
        '${s.fadeOutMs} ms',
        (double v) => _applyTargetAudio(s.copyWith(fadeOutMs: v.round())),
      ),
      Row(
        children: <Widget>[
          const Expanded(
            child: Text(
              'Normalize loudness (project-wide, RMS toward '
              '-14 LUFS — an estimate)',
              style: TextStyle(fontSize: 12, color: VydraColors.textSecondary),
            ),
          ),
          Switch(
            value: widget.project.normalizeAudio,
            onChanged: (bool v) async {
              setState(() => widget.project.normalizeAudio = v);
              _pushHistory();
              await widget.store.update(widget.project);
            },
          ),
        ],
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        children: <Widget>[
          ElevatedButton(
            onPressed: _audioBusy ? null : () => _renderTargetAudio(),
            child: Text(hasRender ? 'Re-render audio' : 'Apply (render)'),
          ),
          if (hasRender)
            TextButton(
              onPressed: _audioBusy ? null : _removeTargetAudioRender,
              child: const Text('Remove render'),
            ),
          if (dirty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                '● Unrendered changes',
                style: TextStyle(fontSize: 12, color: VydraColors.error),
              ),
            ),
        ],
      ),
      const SizedBox(height: 6),
      const Text(
        'Preview approximates unrendered settings at the playhead '
        '(gains above 100% preview at full volume); export renders '
        'the true level — it re-renders automatically and fails '
        'rather than exporting an approximation.',
        style: TextStyle(fontSize: 11, color: VydraColors.textTertiary),
      ),
    ]);
  }

  Widget _buildEnvelopeCard() {
    final AudioSettings? s = _audioTargetSettings;
    if (s == null) return _audioCardShell('Volume Envelope', Icons.show_chart,
        <Widget>[const Text('Import media first')]);
    final int dur = _audioTargetDurationMs;
    return _audioCardShell('Volume Envelope', Icons.show_chart, <Widget>[
      SizedBox(
        height: 110,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) {
            final Size size = Size(constraints.maxWidth, 110);
            return GestureDetector(
              onTapDown: (TapDownDetails d) =>
                  _envelopeTap(d.localPosition, size, s, dur),
              onPanUpdate: (DragUpdateDetails d) =>
                  _envelopeDrag(d.localPosition, size, s, dur),
              child: CustomPaint(
                painter: _EnvelopePainter(
                  points: s.envelope,
                  durationMs: dur <= 0 ? 1 : dur,
                  selected: _envPointSel,
                ),
                child: const SizedBox.expand(),
              ),
            );
          },
        ),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: <Widget>[
          ElevatedButton(
            onPressed: () => _envelopeAddAtPlayhead(s),
            child: const Text('Add point at playhead'),
          ),
          if (_envPointSel != null &&
              _envPointSel! >= 0 &&
              _envPointSel! < s.envelope.length)
            TextButton(
              onPressed: () => _envelopeDeleteSelected(s),
              child: const Text('Delete point'),
            ),
          if (s.envelope.isNotEmpty)
            TextButton(
              onPressed: () =>
                  _applyTargetAudio(s.copyWith(envelope: const <EnvelopePoint>[])),
              child: const Text('Clear envelope'),
            ),
        ],
      ),
      Text(
        '${s.envelope.length} point(s) — drag a point to move it '
        '(time + dB, -60..+12). Preview follows the curve; export '
        'renders it.',
        style: const TextStyle(fontSize: 11, color: VydraColors.textTertiary),
      ),
    ]);
  }

  void _envelopeAddAtPlayhead(AudioSettings s) {
    if (!_passGateOpen('Volume Envelope', routeToPaywall: true)) return;
    final VideoPlayerController? c = _controller;
    int local = 0;
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    if (c != null && c.value.isInitialized) {
      if (e != null) {
        local = _editPositionMs(c.value.position.inMilliseconds) -
            e.entry.startOffsetMs;
      } else if (_clips.isNotEmpty) {
        final EditClip clip = _clips[_audioClipTarget];
        local = ((c.value.position.inMilliseconds - clip.effectiveStartMs) /
                (clip.speed > 0 ? clip.speed : 1.0))
            .round();
      }
    }
    local = local.clamp(0, _audioTargetDurationMs).toInt();
    if (s.envelope.any((EnvelopePoint p) => p.tMs == local)) {
      _showSnack(context, 'A point already sits at ${local} ms');
      return;
    }
    if (s.envelope.length >= kEnvelopeMaxPoints) {
      _showSnack(context, 'Envelope is at the $kEnvelopeMaxPoints-point limit');
      return;
    }
    final List<EnvelopePoint> next = <EnvelopePoint>[
      ...s.envelope,
      EnvelopePoint(tMs: local, db: envelopeGainDb(s.envelope, local)),
    ]..sort((EnvelopePoint a, EnvelopePoint b) => a.tMs.compareTo(b.tMs));
    _envPointSel = next.indexWhere((EnvelopePoint p) => p.tMs == local);
    _applyTargetAudio(s.copyWith(envelope: next));
  }

  void _envelopeDeleteSelected(AudioSettings s) {
    final int? sel = _envPointSel;
    if (sel == null || sel < 0 || sel >= s.envelope.length) return;
    final List<EnvelopePoint> next = <EnvelopePoint>[...s.envelope]
      ..removeAt(sel);
    _envPointSel = null;
    _applyTargetAudio(s.copyWith(envelope: next));
  }

  EnvelopePoint _envelopeFromOffset(
    Offset pos,
    Size size,
    int durationMs,
  ) {
    final double fx = (pos.dx / size.width).clamp(0.0, 1.0).toDouble();
    final double fy = (pos.dy / size.height).clamp(0.0, 1.0).toDouble();
    final int t = (fx * durationMs).round();
    // dB axis: top = +12, the 0 dB line sits at 12/72 of height.
    final double db = 12.0 - fy * 72.0;
    return EnvelopePoint(
      tMs: t,
      db: db.clamp(-60.0, 12.0).toDouble(),
    );
  }

  void _envelopeTap(Offset pos, Size size, AudioSettings s, int dur) {
    if (s.envelope.isEmpty) return;
    int best = -1;
    double bestDist = 24;
    for (int i = 0; i < s.envelope.length; i++) {
      final double x = dur <= 0 ? 0 : s.envelope[i].tMs / dur * size.width;
      final double y = (12.0 - s.envelope[i].db) / 72.0 * size.height;
      final double d = (Offset(x, y) - pos).distance;
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    }
    setState(() => _envPointSel = best < 0 ? null : best);
  }

  void _envelopeDrag(Offset pos, Size size, AudioSettings s, int dur) {
    final int? sel = _envPointSel;
    if (sel == null || sel < 0 || sel >= s.envelope.length || dur <= 0) return;
    final EnvelopePoint moved = _envelopeFromOffset(pos, size, dur);
    final int lo = sel > 0 ? s.envelope[sel - 1].tMs + 1 : 0;
    final int hi = sel + 1 < s.envelope.length
        ? s.envelope[sel + 1].tMs - 1
        : dur;
    final List<EnvelopePoint> next = <EnvelopePoint>[...s.envelope];
    next[sel] = EnvelopePoint(
      tMs: moved.tMs.clamp(lo, hi).toInt(),
      db: moved.db,
    );
    _applyTargetAudio(s.copyWith(envelope: next));
  }

  Widget _buildBeatGridCard() {
    final BeatGrid? grid = widget.project.beatGrid;
    return _audioCardShell('Beat Grid', Icons.grid_on, <Widget>[
      if (grid == null)
        const Text(
          'No beat grid yet. Analyse fits a BPM + offset grid to '
          'the first V1 clip (or the selected entry).',
          style: TextStyle(fontSize: 12, color: VydraColors.textSecondary),
        )
      else
        Text(
          '${grid.bpm.toStringAsFixed(1)} BPM · offset ${grid.offsetMs} ms — '
          'markers draw on the A1 lane.',
          style: const TextStyle(fontSize: 12, color: VydraColors.textPrimary),
        ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: <Widget>[
          ElevatedButton(
            onPressed: _audioBusy ? null : _analyseBeatGrid,
            child: const Text('Analyse A1'),
          ),
          if (grid != null)
            TextButton(
              onPressed: _clearBeatGrid,
              child: const Text('Clear grid'),
            ),
        ],
      ),
      Row(
        children: <Widget>[
          const Expanded(
            child: Text(
              'Snap splits & trims to beats (within 90 ms)',
              style: TextStyle(fontSize: 12, color: VydraColors.textSecondary),
            ),
          ),
          Switch(
            value: widget.project.snapToBeat && grid != null,
            onChanged: grid == null
                ? null
                : (bool v) async {
                    setState(() => widget.project.snapToBeat = v);
                    _pushHistory();
                    await widget.store.update(widget.project);
                  },
          ),
        ],
      ),
    ]);
  }

  Widget _buildBeatPumpCard() {
    final AudioSettings? s = _audioTargetSettings;
    if (s == null) return _audioCardShell('Beat Pump', Icons.graphic_eq,
        <Widget>[const Text('Import media first')]);
    final BeatPump pump = s.beatPump ?? const BeatPump();
    return _audioCardShell('Beat Pump', Icons.graphic_eq, <Widget>[
      _audioSliderRow(
        'Depth',
        pump.depthDb,
        0,
        24,
        '${pump.depthDb.toStringAsFixed(1)} dB',
        (double v) => _applyTargetAudio(
          s.copyWith(beatPump: pump.copyWith(depthDb: v)),
        ),
      ),
      Row(
        children: <Widget>[
          const SizedBox(
            width: 92,
            child: Text('Rate',
                style: TextStyle(fontSize: 12, color: VydraColors.textSecondary)),
          ),
          for (final double rate in <double>[0.5, 1.0, 2.0])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text(rate == 0.5 ? '½×' : (rate == 1.0 ? '1×' : '2×')),
                selected: pump.rate == rate,
                onSelected: (_) => _applyTargetAudio(
                  s.copyWith(beatPump: pump.copyWith(rate: rate)),
                ),
              ),
            ),
        ],
      ),
      _audioSliderRow(
        'Attack',
        pump.attack,
        0,
        1,
        pump.attack.toStringAsFixed(2),
        (double v) => _applyTargetAudio(
          s.copyWith(
            beatPump: pump.copyWith(
              attack: v,
              release: pump.release > 1 - v ? 1 - v : pump.release,
            ),
          ),
        ),
      ),
      _audioSliderRow(
        'Release',
        pump.release,
        0,
        1,
        pump.release.toStringAsFixed(2),
        (double v) => _applyTargetAudio(
          s.copyWith(
            beatPump: pump.copyWith(
              release: v,
              attack: pump.attack > 1 - v ? 1 - v : pump.attack,
            ),
          ),
        ),
      ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        children: <Widget>[
          ElevatedButton(
            onPressed: () async {
              if (!_passGateOpen('Beat Pump', routeToPaywall: true)) {
                return;
              }
              // BPM: the project grid when set, else native
              // analysis of this clip/entry, stored in the pump.
              double? bpm = widget.project.beatGrid?.bpm;
              int offset = widget.project.beatGrid?.offsetMs ?? 0;
              if (bpm == null) {
                final ({int track, int index, OverlayClip entry})? e =
                    _audioEntryTarget;
                final String? src = e != null
                    ? e.entry.sourcePath
                    : (_clips.isNotEmpty
                        ? _clips[_audioClipTarget].sourcePath
                        : null);
                if (src != null) {
                  try {
                    final BeatGridResult r =
                        await analyzeBeatsNative(sourcePath: src);
                    bpm = r.bpm;
                    offset = r.offsetMs;
                  } on PlatformException catch (err) {
                    if (mounted) {
                      _showSnack(context,
                          err.message ?? 'Beat analysis failed (${err.code}).');
                    }
                    return;
                  }
                }
              }
              await _applyTargetAudio(
                s.copyWith(
                  beatPump: pump.copyWith(bpm: bpm, offsetMs: offset),
                ),
              );
            },
            child: Text(s.beatPump == null ? 'Apply pump' : 'Update pump'),
          ),
          if (s.beatPump != null)
            TextButton(
              onPressed: () =>
                  _applyTargetAudio(s.copyWith(clearBeatPump: true)),
              child: const Text('Clear'),
            ),
        ],
      ),
      Text(
        s.beatPump?.bpm != null
            ? 'Pump grid: ${s.beatPump!.bpm!.toStringAsFixed(1)} BPM, '
                'offset ${s.beatPump!.offsetMs} ms (stored on the clip).'
            : 'Apply stores the pump with its grid (project grid, '
                'or this clip\u2019s analysed tempo). Preview and '
                'export both follow it.',
        style: const TextStyle(fontSize: 11, color: VydraColors.textTertiary),
      ),
    ]);
  }

  Widget _buildDjBlendCard() {
    final List<({String key, String label})> options =
        <({String key, String label})>[
      for (int t = 0; t < _aTracks.length; t++)
        for (int i = 0; i < _aTracks[t].length; i++)
          (
            key: _entryKey(t, i),
            label: 'A${t + 2} entry ${i + 1}',
          ),
    ];
    return _audioCardShell('DJ Blend', Icons.merge, <Widget>[
      if (options.length < 2)
        const Text(
          'Add at least two entries on the extra audio tracks '
          '(A2, A3, …) to blend them.',
          style: TextStyle(fontSize: 12, color: VydraColors.textSecondary),
        )
      else ...<Widget>[
        Row(
          children: <Widget>[
            const Text('Song A: ',
                style: TextStyle(fontSize: 12, color: VydraColors.textSecondary)),
            DropdownButton<String>(
              value: _blendAKey,
              hint: const Text('pick'),
              items: <DropdownMenuItem<String>>[
                for (final ({String key, String label}) o in options)
                  DropdownMenuItem<String>(value: o.key, child: Text(o.label)),
              ],
              onChanged: (String? v) => setState(() => _blendAKey = v),
            ),
          ],
        ),
        Row(
          children: <Widget>[
            const Text('Song B: ',
                style: TextStyle(fontSize: 12, color: VydraColors.textSecondary)),
            DropdownButton<String>(
              value: _blendBKey,
              hint: const Text('pick'),
              items: <DropdownMenuItem<String>>[
                for (final ({String key, String label}) o in options)
                  DropdownMenuItem<String>(value: o.key, child: Text(o.label)),
              ],
              onChanged: (String? v) => setState(() => _blendBKey = v),
            ),
          ],
        ),
        Row(
          children: <Widget>[
            const Text('Blend: ',
                style: TextStyle(fontSize: 12, color: VydraColors.textSecondary)),
            for (final int beats in <int>[4, 8])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: ChoiceChip(
                  label: Text('$beats beats'),
                  selected: _blendBeats == beats,
                  onSelected: (_) => setState(() => _blendBeats = beats),
                ),
              ),
          ],
        ),
        // No "Tempo match" switch (audit F11): the native pass
        // never stretches tempo, so the switch only ever
        // requested something that could not happen — a labelled
        // no-op. The honest note below carries the truth alone.
        ElevatedButton(
          onPressed: _audioBusy ? null : _runDjBlend,
          child: const Text('Blend'),
        ),
      ],
      const SizedBox(height: 6),
      const Text(
        'Renders ONE mixed entry that replaces both songs (one '
        'undo step restores them). B is phase-aligned to A\u2019s '
        'grid at the handover with an equal-power crossfade. '
        'Honest limit: this build does not tempo-stretch natively, '
        'so tempos are NOT matched — beats align at the handover, '
        'then drift. The result says so too.',
        style: TextStyle(fontSize: 11, color: VydraColors.textTertiary),
      ),
    ]);
  }

  Widget _buildVoiceCard() {
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    final String? kind = e != null
        ? e.entry.audioRenderKind
        : (_clips.isNotEmpty ? _clips[_audioClipTarget].audioRenderKind : null);
    return _audioCardShell('Voice Enhance', Icons.record_voice_over, <Widget>[
      Text(
        kind == 'voice'
            ? 'Voice Enhance applied (rendered copy).'
            : 'One tap renders a processed copy: loudness '
                'normalize first, then three 80 Hz high-pass passes '
                '(rumble), a +2.5 dB lift at 3 kHz (presence), light '
                '2.5:1 compression and a limiter — the '
                'creator_tools chain. The original file is untouched.',
        style: const TextStyle(fontSize: 12, color: VydraColors.textSecondary),
      ),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        children: <Widget>[
          ElevatedButton(
            onPressed: _audioBusy ? null : () => _renderTargetAudio(voice: true),
            child: const Text('Enhance voice'),
          ),
          if (kind == 'voice')
            TextButton(
              onPressed: _audioBusy ? null : _removeTargetAudioRender,
              child: const Text('Remove'),
            ),
        ],
      ),
    ]);
  }

  /// Noise Reduce (7c-2): the Audio Editor's spectral gate on
  /// the video editor's own render path. Settings live on the
  /// targeted clip/entry like every other audio setting; the
  /// native processAudio pass applies them first, on the raw
  /// PCM, auto-profiling the span's quietest 0.5 s (there is
  /// no learn-region picker in this panel).
  Widget _buildNoiseReduceCard() {
    final AudioSettings? s = _audioTargetSettings;
    if (s == null) {
      return _audioCardShell('Noise Reduce', Icons.waves,
          <Widget>[const Text('Import media first')]);
    }
    final ({int track, int index, OverlayClip entry})? e = _audioEntryTarget;
    final bool hasRender = e != null
        ? e.entry.hasAudioRender
        : (_clips.isNotEmpty && _clips[_audioClipTarget].hasAudioRender);
    final bool dirty = e != null
        ? e.entry.audioRenderDirty(widget.project.normalizeAudio) ||
            e.entry.audioUnrendered
        : (_clips.isNotEmpty &&
            (_clips[_audioClipTarget]
                    .audioRenderDirty(widget.project.normalizeAudio) ||
                _clips[_audioClipTarget].audioUnrendered));
    final bool gateOn = s.noiseGateDb != null;
    return _audioCardShell('Noise Reduce', Icons.waves, <Widget>[
      _audioSliderRow(
        'Strength',
        s.noiseStrength * 100,
        0,
        100,
        '${(s.noiseStrength * 100).round()}%',
        (double v) => _applyTargetAudio(s.copyWith(noiseStrength: v / 100.0)),
      ),
      Row(
        children: <Widget>[
          const Expanded(
            child: Text(
              'Noise gate (silences the gaps between sounds)',
              style: TextStyle(fontSize: 12, color: VydraColors.textSecondary),
            ),
          ),
          Switch(
            value: gateOn,
            onChanged: (bool v) => _applyTargetAudio(
              v
                  ? s.copyWith(noiseGateDb: -45.0)
                  : s.copyWith(clearNoiseGate: true),
            ),
          ),
        ],
      ),
      if (gateOn)
        _audioSliderRow(
          'Gate threshold',
          s.noiseGateDb!,
          -60,
          -20,
          '${s.noiseGateDb!.round()} dB',
          (double v) => _applyTargetAudio(s.copyWith(noiseGateDb: v)),
        ),
      const SizedBox(height: 6),
      Wrap(
        spacing: 8,
        children: <Widget>[
          ElevatedButton(
            onPressed: _audioBusy ? null : () => _renderTargetAudio(),
            child: Text(hasRender ? 'Re-render audio' : 'Apply (render)'),
          ),
          if (dirty)
            const Padding(
              padding: EdgeInsets.only(top: 8),
              child: Text(
                '● Unrendered changes',
                style: TextStyle(fontSize: 12, color: VydraColors.error),
              ),
            ),
        ],
      ),
      const SizedBox(height: 6),
      const Text(
        'Classical spectral reduction: the render profiles the '
        'background noise from the quietest half-second of the '
        'clip and subtracts it throughout. Best on steady noise '
        '(fan, hiss, room hum); strong settings can leave a '
        'faint watery sound behind the voice. This is NOT an AI '
        'noise remover. Export re-renders automatically, like '
        'every audio setting.',
        style: TextStyle(fontSize: 11, color: VydraColors.textTertiary),
      ),
    ]);
  }


  void _toggleSpeedPanel() {
    if (!_canTrim) {
      _showSnack(context, 'Import a video first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _speedOpen = !_speedOpen;
      // One panel at a time above the strip.
      if (_speedOpen) {
        _trimOpen = false;
        _textOpen = false;
      }
    });
  }

  /// Sets the speed panel's target clip to [rate] and persists.
  /// The preview follows immediately when the target is the clip
  /// on screen; the export picks the rate up from the clips list.
  Future<void> _applySpeed(double rate) async {
    final int target = _speedTargetIndex;
    if (target < 0 || target >= _clips.length) return;
    if (_clips[target].speed == rate) return;
    HapticFeedback.selectionClick();
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == target ? _clips[i].copyWith(speed: rate) : _clips[i],
      ];
    });
    if (target == _currentClipIndex && !_previewingExport) {
      await _controller?.setPlaybackSpeed(rate);
    }
    await _persistClips();
  }

  /// The Speed & Reverse panel's Reverse toggle (Android only —
  /// the tile's panel does not offer it on iOS, where the native
  /// pass refuses with `reverse_not_supported`).
  ///
  /// Reversing runs the native pre-render pass for the target
  /// clip's exact span and stores the derived file on the clip
  /// ([EditClip.reversedPath]); from then on the clip's effective
  /// source IS that file, so preview, filmstrip and export all
  /// read it like any other clip, with speed still applying on
  /// top. Un-reversing just clears the reference (the derived
  /// file stays in the cache, so re-reversing is instant). The
  /// pass caps spans at 60 seconds — over that, the toggle
  /// explains instead of rendering.
  Future<void> _toggleReverse() async {
    if (_reversing) return;
    final int target = _speedTargetIndex;
    if (target < 0 || target >= _clips.length) return;
    final EditClip clip = _clips[target];
    if (clip.isReversed) {
      HapticFeedback.selectionClick();
      setState(() {
        _clips = <EditClip>[
          for (int i = 0; i < _clips.length; i++)
            i == target
                ? _clips[i].copyWith(
                    clearReversedPath: true,
                    clearPreRender: true,
                  )
                : _clips[i],
        ];
      });
      await _persistClips();
      if (target == _currentClipIndex && !_previewingExport) {
        await _loadClipAt(target, clip.startMs);
      }
      if (mounted) _showSnack(context, 'Reverse removed');
      return;
    }
    if (clip.durationMs > 60000) {
      _showSnack(
        context,
        'Reverse works on up to 1 minute of video — this clip is '
        '${_formatDuration(Duration(milliseconds: clip.durationMs))} '
        'long. Trim it first.',
      );
      return;
    }
    HapticFeedback.selectionClick();
    final String operationId =
        'rev-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _reversing = true;
      _reverseProgress = null;
    });
    _reverseSub = _exporter.progressEvents.listen(
      (Map<Object?, Object?> event) {
        if (event['phase'] != 'reverse' ||
            event['jobId'] != operationId) {
          return;
        }
        final Object? progress = event['progress'];
        if (progress is num && mounted) {
          setState(() {
            _reverseProgress = progress.toDouble();
          });
        }
      },
      onError: (Object _) {},
    );
    try {
      // The pass reads the clip's EFFECTIVE source: with a
      // pre-render applied, the reversed file is rendered from
      // it and embodies it (the pre-render is cleared below —
      // the chain stays one reverse + at most one pre-render).
      final ReverseResult result = await MobileVideoNative.reverseClip(
        sourcePath: clip.effectiveSourcePath,
        startMs: clip.effectiveStartMs,
        endMs: clip.effectiveEndMs,
        operationId: operationId,
      );
      if (!mounted) return;
      if (result.path.isEmpty) {
        _showSnack(context, 'Reverse failed — no file was produced');
        return;
      }
      setState(() {
        _clips = <EditClip>[
          for (int i = 0; i < _clips.length; i++)
            i == target
                ? _clips[i].copyWith(
                    reversedPath: result.path,
                    reversedNoAudio: !result.audioReversed,
                    clearPreRender: true,
                  )
                : _clips[i],
        ];
      });
      await _persistClips();
      if (target == _currentClipIndex && !_previewingExport) {
        await _loadClipAt(target, clip.startMs);
      }
      if (mounted) {
        _showSnack(
          context,
          result.audioReversed
              ? 'Clip reversed'
              : 'Clip reversed — its sound could not be reversed, '
                  'so the reversed clip is silent',
        );
      }
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(
          context,
          'Reverse failed: ${err.message ?? err.code}',
        );
      }
    } catch (err) {
      if (mounted) {
        _showSnack(context, 'Reverse failed: $err');
      }
    } finally {
      await _reverseSub?.cancel();
      _reverseSub = null;
      if (mounted) {
        setState(() {
          _reversing = false;
          _reverseProgress = null;
        });
      }
    }
  }

  static String _speedLabel(double rate) {
    if (rate == rate.roundToDouble()) return '${rate.toInt()}×';
    return '$rate×';
  }

  /// The Speed panel: one row of rate chips for the target clip.
  /// Changing the rate rescales the clip's span on the edit
  /// timeline (its source range is untouched), which the timeline,
  /// the playhead mapping and the export all read from the same
  /// clips model.
  Widget _buildSpeedCard() {
    final int target = _speedTargetIndex;
    final EditClip clip = _clips[target];
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: VydraColors.surfaceSheen,
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.speed,
                size: 18,
                color: VydraColors.silver,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Speed & Reverse · clip ${target + 1} of ${_clips.length}',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
              ),
              Text(
                '${_formatDuration(Duration(milliseconds: clip.durationMs))}'
                ' → '
                '${_formatDuration(Duration(milliseconds: clip.editDurationMs))}',
                style: const TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final double rate in _speedRates)
                GestureDetector(
                  onTap: () => _applySpeed(rate),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: clip.speed == rate
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: clip.speed == rate
                            ? VydraColors.silver
                            : VydraColors.border,
                      ),
                    ),
                    child: Text(
                      _speedLabel(rate),
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: clip.speed == rate
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          // Reverse (Android only): renders the clip backwards
          // through the native pass. On iOS the section is not
          // offered at all — the pass refuses there.
          if (Platform.isAndroid) ...<Widget>[
            const SizedBox(height: 12),
            Row(
              children: <Widget>[
                const Icon(
                  Icons.swap_horiz,
                  size: 18,
                  color: VydraColors.silver,
                ),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Reverse',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: VydraColors.textPrimary,
                    ),
                  ),
                ),
                GestureDetector(
                  onTap: _reversing ? null : _toggleReverse,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: clip.isReversed
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: clip.isReversed
                            ? VydraColors.silver
                            : VydraColors.border,
                      ),
                    ),
                    child: Text(
                      _reversing
                          ? 'Reversing…'
                          : clip.isReversed
                              ? 'Reversed'
                              : 'Reverse clip',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: clip.isReversed
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            if (_reversing) ...<Widget>[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                value: _reverseProgress,
                color: VydraColors.silver,
                backgroundColor: VydraColors.surfaceFrosted,
              ),
              const SizedBox(height: 6),
              const Text(
                'Rendering the clip backwards…',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textTertiary,
                ),
              ),
            ],
            if (clip.isReversed && clip.reversedNoAudio) ...<Widget>[
              const SizedBox(height: 8),
              const Text(
                'This reversed clip is silent — its sound could '
                'not be reversed.',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textTertiary,
                ),
              ),
            ],
            if (!clip.isReversed && !_reversing) ...<Widget>[
              const SizedBox(height: 8),
              const Text(
                'Renders the clip backwards (up to 1 minute). '
                'Trimming the clip afterwards removes the reverse.',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textTertiary,
                ),
              ),
            ],
          ],
          const SizedBox(height: 8),
          const Text(
            'Slower stretches the clip on the timeline, faster '
            'shrinks it. Sound is retimed with the picture in the '
            'export.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }

  /// Applies a native pre-render (Motion Blur or LockSteady)
  /// to the target clip — the same targeting as the Speed panel
  /// (selected clip, else the playhead's). The pass reads the
  /// clip's EFFECTIVE source (so it composes with reverse: a
  /// pre-render applied to a reversed clip blurs/stabilises the
  /// reversed picture), renders a derived file for exactly the
  /// clip's span, and stores it on the clip
  /// ([EditClip.preRenderPath]) — from then on the clip's
  /// effective source IS that file, like reverse. Applying one
  /// pre-render replaces any previous one (a clip carries ONE).
  /// The pass caps spans at 60 seconds, like reverse.
  Future<void> _applyPreRender(String kind) async {
    if (_preRendering) return;
    final int target = _speedTargetIndex;
    if (target < 0 || target >= _clips.length) return;
    final EditClip clip = _clips[target];
    // The cap is on the clip's USED span (what the pass actually
    // renders), not the whole source file.
    final int spanMs = clip.effectiveEndMs - clip.effectiveStartMs;
    if (spanMs > 60000) {
      _showSnack(
        context,
        'This pass works on up to 1 minute of video — this clip '
        'uses ${_formatDuration(Duration(milliseconds: spanMs))}. '
        'Trim it first.',
      );
      return;
    }
    HapticFeedback.selectionClick();
    final String phase = switch (kind) {
      'motionBlur' => 'motionblur',
      'follow' => 'follow',
      'cutout' => 'cutout',
      _ => 'stabilize',
    };
    final String operationId =
        'pre-${DateTime.now().microsecondsSinceEpoch}';
    setState(() {
      _preRendering = true;
      _preRenderProgress = null;
    });
    _preRenderSub = _exporter.progressEvents.listen(
      (Map<Object?, Object?> event) {
        if (event['phase'] != phase || event['jobId'] != operationId) {
          return;
        }
        final Object? progress = event['progress'];
        if (progress is num && mounted) {
          setState(() {
            _preRenderProgress = progress.toDouble();
          });
        }
      },
      onError: (Object _) {},
    );
    try {
      final PreRenderResult result;
      if (kind == 'motionBlur') {
        result = await MobileVideoNative.motionBlurClip(
          sourcePath: clip.effectiveSourcePath,
          startMs: clip.effectiveStartMs,
          endMs: clip.effectiveEndMs,
          shutter: _motionShutter,
          operationId: operationId,
        );
      } else if (kind == 'follow') {
        final ({int w, int h}) aspect = switch (_followAspect) {
          '1:1' => (w: 1, h: 1),
          '16:9' => (w: 16, h: 9),
          _ => (w: 9, h: 16),
        };
        result = await MobileVideoNative.followClip(
          sourcePath: clip.effectiveSourcePath,
          startMs: clip.effectiveStartMs,
          endMs: clip.effectiveEndMs,
          aspectW: aspect.w,
          aspectH: aspect.h,
          operationId: operationId,
        );
      } else if (kind == 'cutout') {
        result = await MobileVideoNative.cutoutClip(
          sourcePath: clip.effectiveSourcePath,
          startMs: clip.effectiveStartMs,
          endMs: clip.effectiveEndMs,
          modelPath: await _finderModelPath(),
          mode: _cutoutMode,
          bgColorArgb: _cutoutColor,
          operationId: operationId,
        );
      } else {
        result = await MobileVideoNative.stabilizeClip(
          sourcePath: clip.effectiveSourcePath,
          startMs: clip.effectiveStartMs,
          endMs: clip.effectiveEndMs,
          operationId: operationId,
        );
      }
      if (!mounted) return;
      if (result.path.isEmpty) {
        _showSnack(context, 'The render failed — no file was produced');
        return;
      }
      if (target >= _clips.length || !_sameClip(_clips[target], clip)) {
        // The timeline changed while the pass rendered (these
        // passes can run a while, and the Edit tab stays live):
        // the derived file belongs to a clip that is no longer
        // at the index — discard it rather than stamp it onto
        // a different clip.
        _showSnack(
          context,
          'Timeline changed while rendering — render discarded',
        );
        return;
      }
      setState(() {
        _clips = <EditClip>[
          for (int i = 0; i < _clips.length; i++)
            i == target
                ? _clips[i].copyWith(
                    preRenderPath: result.path,
                    preRenderKind: kind,
                    preRenderParam: switch (kind) {
                      'motionBlur' => _motionShutter,
                      'follow' => switch (_followAspect) {
                          '1:1' => 11,
                          '16:9' => 169,
                          _ => 916,
                        },
                      'cutout' =>
                        _cutoutMode == 'subject' ? _cutoutColor : 0,
                      _ => 0,
                    },
                    preRenderNoAudio: !result.audioCopied,
                  )
                : _clips[i],
        ];
      });
      await _persistClips();
      if (target == _currentClipIndex && !_previewingExport) {
        await _loadClipAt(target, clip.startMs);
      }
      if (mounted) {
        _showSnack(
          context,
          result.audioCopied
              ? '${_preRenderKindName(kind)} applied'
              : '${_preRenderKindName(kind)} applied'
                  ' — the rendered copy has no sound (its audio '
                      'could not be copied)',
        );
      }
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(context, 'Render failed: ${err.message ?? err.code}');
      }
    } catch (err) {
      if (mounted) {
        _showSnack(context, 'Render failed: $err');
      }
    } finally {
      await _preRenderSub?.cancel();
      _preRenderSub = null;
      if (mounted) {
        setState(() {
          _preRendering = false;
          _preRenderProgress = null;
        });
      }
    }
  }

  /// Removes the target clip's pre-render: the clip goes back
  /// to its previous effective source (its source, or its
  /// reversed file). The derived file stays in the cache, so
  /// re-applying the same settings is instant.
  Future<void> _removePreRender() async {
    final int target = _speedTargetIndex;
    if (target < 0 || target >= _clips.length) return;
    final EditClip clip = _clips[target];
    if (!clip.hasPreRender) return;
    HapticFeedback.selectionClick();
    setState(() {
      _clips = <EditClip>[
        for (int i = 0; i < _clips.length; i++)
          i == target ? _clips[i].copyWith(clearPreRender: true) : _clips[i],
      ];
    });
    await _persistClips();
    if (target == _currentClipIndex && !_previewingExport) {
      await _loadClipAt(target, clip.startMs);
    }
    if (mounted) _showSnack(context, 'Pre-render removed');
  }

  /// Smart Continuity's "Match clips": analyse each V1 clip's
  /// mid-range frame and store a per-clip correction grade that
  /// matches it toward the FIRST clip (the reference — it is
  /// never itself corrected). Corrections follow
  /// continuity_tools.py's semantics via
  /// [continuityCorrectionGrade]: exposure from the median-luma
  /// ratio, cast from the channel-mean ratios projected onto
  /// temperature/tint, contrast from the percentile spread.
  Future<void> _applyContinuity() async {
    if (_continuityBusy) return;
    if (!Platform.isAndroid) {
      _showSnack(
        context,
        'Smart Continuity is not available in the iOS build yet',
      );
      return;
    }
    if (_clips.length < 2) {
      _showSnack(context, 'Add at least two clips to match them');
      return;
    }
    setState(() {
      _continuityBusy = true;
    });
    // Analyse a SNAPSHOT of the timeline: the corrections are
    // positional, so the apply step below first verifies the
    // live timeline still matches it clip for clip.
    final List<EditClip> snapshot = List<EditClip>.of(_clips);
    try {
      final List<FrameAnalysis?> analyses = <FrameAnalysis?>[];
      for (final EditClip clip in snapshot) {
        final int midMs = clip.effectiveStartMs +
            (clip.effectiveEndMs - clip.effectiveStartMs) ~/ 2;
        final List<String?> frames = await MobileVideoFrames.extractFrames(
          clip.effectiveSourcePath,
          <int>[midMs],
          heightPx: 480,
        );
        final String? framePath =
            frames.isEmpty ? null : frames.first;
        analyses.add(
          framePath == null
              ? null
              : await MobileVideoGrade.analyzeImage(framePath),
        );
      }
      if (!mounted) return;
      bool timelineUnchanged = _clips.length == snapshot.length;
      if (timelineUnchanged) {
        for (int i = 0; i < snapshot.length; i++) {
          if (!_sameClip(_clips[i], snapshot[i])) {
            timelineUnchanged = false;
            break;
          }
        }
      }
      if (!timelineUnchanged) {
        // Positional corrections must never land on different
        // clips than the ones analysed.
        _showSnack(
          context,
          'Timeline changed while matching — run Match clips again',
        );
        return;
      }
      final FrameAnalysis? reference = analyses.first;
      if (reference == null || analyses.any((FrameAnalysis? a) => a == null)) {
        _showSnack(context, 'Some clips could not be analysed');
        return;
      }
      final List<String> summary = <String>[];
      setState(() {
        _clips = <EditClip>[
          for (int i = 0; i < _clips.length; i++)
            if (i == 0)
              _clips[i].copyWith(clearGrade: true)
            else
              () {
                final GradeSettings correction = continuityCorrectionGrade(
                  reference,
                  analyses[i]!,
                );
                summary.add(
                  correction.isNeutral
                      ? 'Clip ${i + 1}: already matches the reference'
                      : 'Clip ${i + 1}: exposure '
                          '${correction.exposure >= 0 ? '+' : ''}'
                          '${correction.exposure} · contrast '
                          '${correction.contrast >= 0 ? '+' : ''}'
                          '${correction.contrast} · temperature '
                          '${correction.temperature >= 0 ? '+' : ''}'
                          '${correction.temperature} · tint '
                          '${correction.tint >= 0 ? '+' : ''}'
                          '${correction.tint}',
                );
                return correction.isNeutral
                    ? _clips[i].copyWith(clearGrade: true)
                    : _clips[i].copyWith(grade: correction);
              }(),
        ];
        _continuitySummary = <String>[
          'Clip 1: reference — unchanged',
          ...summary,
        ];
      });
      await _persistClips();
      _scheduleGradedStill();
      if (mounted) _showSnack(context, 'Clips matched to clip 1');
    } on PlatformException catch (err) {
      if (mounted) {
        _showSnack(context, 'Match failed: ${err.message ?? err.code}');
      }
    } catch (err) {
      if (mounted) {
        _showSnack(context, 'Match failed: $err');
      }
    } finally {
      if (mounted) {
        setState(() {
          _continuityBusy = false;
        });
      }
    }
  }

  /// Smart Continuity's "Clear matches": every per-clip
  /// correction comes off; the project grade is untouched.
  Future<void> _clearContinuity() async {
    setState(() {
      _clips = <EditClip>[
        for (final EditClip c in _clips) c.copyWith(clearGrade: true),
      ];
      _continuitySummary = <String>[];
    });
    await _persistClips();
    _scheduleGradedStill();
    if (mounted) _showSnack(context, 'Matches cleared');
  }

  void _toggleTextPanel() {
    if (!_canTrim) {
      _showSnack(context, 'Import a video first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _textOpen = !_textOpen;
      // One panel at a time above the strip.
      if (_textOpen) {
        _trimOpen = false;
        _speedOpen = false;
      }
    });
  }

  /// Adds a text overlay at the playhead: the content dialog
  /// first, then the text lands centred on the stage with a 3s
  /// window from the playhead (or the edit's tail, when less
  /// than 3s remains), selected and with the panel open so its
  /// size, colour and window can be adjusted right away.
  Future<void> _addText() async {
    final String? content = await showDialog<String>(
      context: context,
      builder: (BuildContext context) =>
          const _TextContentDialog(title: 'Add text'),
    );
    if (content == null || content.trim().isEmpty || !mounted) return;
    final int editDuration = _editDurationMs;
    if (editDuration <= 0) return;
    final VideoPlayerController? controller = _controller;
    int startMs = 0;
    if (controller != null &&
        controller.value.isInitialized &&
        !_previewingExport) {
      startMs = _editPositionMs(controller.value.position.inMilliseconds);
    }
    int endMs = startMs + 3000;
    if (endMs > editDuration) {
      endMs = editDuration;
      startMs = (editDuration - 3000).clamp(0, editDuration).toInt();
    }
    if (endMs - startMs < 250) {
      // A very short edit: the text spans what there is.
      startMs = 0;
      endMs = editDuration;
    }
    final TextItem item = TextItem(
      id: '${DateTime.now().microsecondsSinceEpoch}',
      text: content.trim(),
      startMs: startMs,
      endMs: endMs,
      x: 0.5,
      y: 0.5,
      size: 1.0,
      colorArgb: 0xFFFFFFFF,
      bold: false,
    );
    setState(() {
      _texts = <TextItem>[..._texts, item];
      _selectedTextId = item.id;
      _textOpen = true;
      // Panel exclusivity: opening the Text panel closes
      // Trim/Speed, like every other Edit-tab panel path.
      _trimOpen = false;
      _speedOpen = false;
    });
    await _persistTexts();
  }

  /// Replaces the text overlay [id] with [update]'s result and
  /// persists. Continuous gestures (the stage drag) pass
  /// [persist] false and persist once at the end, so a drag does
  /// not rewrite the store on every move event.
  void _updateText(
    String id,
    TextItem Function(TextItem) update, {
    bool persist = true,
  }) {
    setState(() {
      _texts = <TextItem>[
        for (final TextItem item in _texts)
          item.id == id ? update(item) : item,
      ];
    });
    if (persist) _persistTexts();
  }

  /// One nudge-pad button (Text panel Position row): a small
  /// glass arrow that moves the selected text a step.
  Widget _nudgeButton(IconData icon, String tooltip, VoidCallback onTap) {
    return IconButton(
      icon: Icon(icon, size: 18),
      tooltip: tooltip,
      onPressed: onTap,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
      visualDensity: VisualDensity.compact,
      color: VydraColors.textSecondary,
    );
  }

  /// Moves [item] by (dx, dy) frame fractions, clamped to the
  /// frame — the nudge pad's step (the stage drag's fallback).
  void _nudgeText(TextItem item, double dx, double dy) {
    _updateText(
      item.id,
      (TextItem t) => t.copyWith(
        x: (t.x + dx).clamp(0.0, 1.0).toDouble(),
        y: (t.y + dy).clamp(0.0, 1.0).toDouble(),
      ),
    );
  }

  void _deleteSelectedText() {
    final TextItem? selected = _selectedText;
    if (selected == null) return;
    HapticFeedback.selectionClick();
    setState(() {
      _texts = _texts
          .where((TextItem item) => item.id != selected.id)
          .toList();
      _selectedTextId = null;
    });
    _persistTexts();
  }

  Future<void> _editSelectedTextContent() async {
    final TextItem? selected = _selectedText;
    if (selected == null) return;
    final String? content = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextContentDialog(
        title: 'Edit text',
        initial: selected.text,
      ),
    );
    if (content == null || !mounted) return;
    final String trimmed = content.trim();
    if (trimmed.isEmpty) {
      _deleteSelectedText();
      return;
    }
    _updateText(selected.id, (TextItem item) => item.copyWith(text: trimmed));
  }

  /// The swatches the text panel offers: white, black, silver,
  /// and a few caption-friendly colours.
  static const List<int> _textColors = <int>[
    0xFFFFFFFF,
    0xFF000000,
    0xFFC0C0C0,
    0xFFFFD60A,
    0xFFFF453A,
    0xFF32D74B,
    0xFF64D2FF,
    0xFFFF9F0A,
  ];

  /// The Text panel: Add button, and — when a text is selected —
  /// its content, size, colour, bold, window and delete controls.
  /// Position is edited on the stage itself (drag the text).
  Widget _buildTextCard() {
    final TextItem? selected = _selectedText;
    final int editDuration = _editDurationMs;
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: VydraColors.surfaceSheen,
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.text_fields,
                size: 18,
                color: VydraColors.silver,
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'Text',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _addText,
                icon: const Icon(Icons.add, size: 16),
                label: const Text('Add text'),
              ),
            ],
          ),
          if (selected == null)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'Add a text, then tap it on the video to edit it. '
                'Drag it to move it.',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textTertiary,
                ),
              ),
            )
          else ...<Widget>[
            const SizedBox(height: 4),
            InkWell(
              onTap: _editSelectedTextContent,
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        '“${selected.text}”',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          color: VydraColors.textPrimary,
                        ),
                      ),
                    ),
                    const Icon(
                      Icons.edit_outlined,
                      size: 16,
                      color: VydraColors.textSecondary,
                    ),
                  ],
                ),
              ),
            ),
            // Position: the nudge pad — precision placement
            // that works even when a stage drag is missed.
            // Each tap moves the text 2% of the frame; the
            // centre button puts it back in the middle.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const SizedBox(
                  width: 52,
                  child: Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'Position',
                      style: TextStyle(
                        fontSize: 12,
                        color: VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _nudgeButton(
                      Icons.keyboard_arrow_up,
                      'Nudge up',
                      () => _nudgeText(selected, 0, -0.02),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _nudgeButton(
                          Icons.keyboard_arrow_left,
                          'Nudge left',
                          () => _nudgeText(selected, -0.02, 0),
                        ),
                        _nudgeButton(
                          Icons.my_location,
                          'Back to centre',
                          () => _updateText(
                            selected.id,
                            (TextItem t) =>
                                t.copyWith(x: 0.5, y: 0.5),
                          ),
                        ),
                        _nudgeButton(
                          Icons.keyboard_arrow_right,
                          'Nudge right',
                          () => _nudgeText(selected, 0.02, 0),
                        ),
                      ],
                    ),
                    _nudgeButton(
                      Icons.keyboard_arrow_down,
                      'Nudge down',
                      () => _nudgeText(selected, 0, 0.02),
                    ),
                  ],
                ),
                const SizedBox(width: 10),
                const Expanded(
                  child: Padding(
                    padding: EdgeInsets.only(top: 8),
                    child: Text(
                      'Tip: drag the text on the video to place '
                      'it — or nudge it here.',
                      style: TextStyle(
                        fontSize: 11,
                        color: VydraColors.textTertiary,
                      ),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                const SizedBox(
                  width: 52,
                  child: Text(
                    'Size',
                    style: TextStyle(
                      fontSize: 12,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: selected.size.clamp(0.5, 2.5).toDouble(),
                    min: 0.5,
                    max: 2.5,
                    // Persist on release only (like the trim and
                    // grade sliders): one commit per drag, which
                    // also gives undo a sane one-step granularity.
                    onChanged: (double value) => _updateText(
                      selected.id,
                      (TextItem item) => item.copyWith(size: value),
                      persist: false,
                    ),
                    onChangeEnd: (_) => _persistTexts(),
                  ),
                ),
              ],
            ),
            Row(
              children: <Widget>[
                const SizedBox(
                  width: 52,
                  child: Text(
                    'Colour',
                    style: TextStyle(
                      fontSize: 12,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ),
                for (final int colorValue in _textColors)
                  GestureDetector(
                    onTap: () => _updateText(
                      selected.id,
                      (TextItem item) => item.copyWith(colorArgb: colorValue),
                    ),
                    child: Container(
                      width: 24,
                      height: 24,
                      margin: const EdgeInsets.only(right: 6),
                      decoration: BoxDecoration(
                        color: Color(colorValue),
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: selected.colorArgb == colorValue
                              ? VydraColors.silver
                              : VydraColors.border,
                          width: selected.colorArgb == colorValue ? 2 : 1,
                        ),
                      ),
                    ),
                  ),
                const Spacer(),
                GestureDetector(
                  onTap: () => _updateText(
                    selected.id,
                    (TextItem item) => item.copyWith(bold: !item.bold),
                  ),
                  child: Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      color: selected.bold
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: VydraColors.border),
                    ),
                    child: const Icon(
                      Icons.format_bold,
                      size: 18,
                      color: VydraColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
            Row(
              children: <Widget>[
                const SizedBox(
                  width: 52,
                  child: Text(
                    'From',
                    style: TextStyle(
                      fontSize: 12,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: selected.startMs
                        .clamp(0, editDuration)
                        .toDouble(),
                    min: 0,
                    max: editDuration <= 0 ? 1 : editDuration.toDouble(),
                    onChanged: (double value) {
                      final int start = value.round();
                      _updateText(
                        selected.id,
                        (TextItem item) => item.copyWith(
                          startMs: start
                              .clamp(
                                0,
                                item.endMs - 250 < 0
                                    ? 0
                                    : item.endMs - 250,
                              )
                              .toInt(),
                        ),
                        persist: false,
                      );
                    },
                    onChangeEnd: (_) => _persistTexts(),
                  ),
                ),
                Text(
                  _formatDuration(
                    Duration(milliseconds: selected.startMs),
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
            Row(
              children: <Widget>[
                const SizedBox(
                  width: 52,
                  child: Text(
                    'To',
                    style: TextStyle(
                      fontSize: 12,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ),
                Expanded(
                  child: Slider(
                    value: selected.endMs.clamp(0, editDuration).toDouble(),
                    min: 0,
                    max: editDuration <= 0 ? 1 : editDuration.toDouble(),
                    onChanged: (double value) {
                      final int end = value.round();
                      _updateText(
                        selected.id,
                        (TextItem item) => item.copyWith(
                          endMs: end
                              .clamp(
                                item.startMs + 250 > editDuration
                                    ? editDuration
                                    : item.startMs + 250,
                                editDuration,
                              )
                              .toInt(),
                        ),
                        persist: false,
                      );
                    },
                    onChangeEnd: (_) => _persistTexts(),
                  ),
                ),
                Text(
                  _formatDuration(
                    Duration(milliseconds: selected.endMs),
                  ),
                  style: const TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _deleteSelectedText,
                icon: const Icon(Icons.delete_outline, size: 16),
                label: const Text('Delete text'),
                style: TextButton.styleFrom(
                  foregroundColor: VydraColors.error,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The Color & Image tab's Adjust panel (M3): the twelve
  /// grade sliders in two groups — Light and Color — each
  /// −100..+100 with 0 neutral. Moving a slider re-grades the
  /// stage still live (throttled); releasing it persists.
  /// Long-pressing a slider's label resets just that parameter;
  /// the header's Reset clears the whole grade. The sliders
  /// drive a 3D LUT: the same values render the preview still
  /// and the export.
  Widget _buildGradeCard() {
    final Color hslBandColor = kHslBandColors[_hslBand];
    final Color curveChannelColor = _curveChannel == 1
        ? const Color(0xFFE53935)
        : _curveChannel == 2
        ? const Color(0xFF43A047)
        : _curveChannel == 3
        ? const Color(0xFF1E88E5)
        : const Color(0xFF9E9E9E);
    _GradeSliderRow slider(
      String label,
      int value,
      GradeSettings Function(GradeSettings g, int v) apply, {
      int min = -100,
      List<Color>? gradient,
    }) {
      return _GradeSliderRow(
        label: label,
        value: value,
        min: min,
        gradient: gradient,
        onChanged: (double v) => _setGrade(apply(_grade, v.round())),
        onChangeEnd: () => _persistGrade(),
        onReset: () {
          _setGrade(apply(_grade, 0));
          _persistGrade();
        },
      );
    }

    // A glass section card inside the Adjust panel: titled header,
    // hairline divider, then the section's rows. The group key
    // rides on the outer padding so the Color Tools shortcuts can
    // still scroll a section into view.
    Widget section(
      String title,
      IconData icon,
      String? group,
      List<Widget> children,
    ) {
      final bool focused = group != null && group == _gradeFocus;
      return Padding(
        key: group == null ? null : _gradeGroupKeys[group],
        padding: const EdgeInsets.only(top: 10),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 8),
          decoration: BoxDecoration(
            gradient: VydraColors.glassSheen,
            color: VydraColors.glassSurface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: VydraColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  Icon(
                    icon,
                    size: 14,
                    color: focused
                        ? VydraColors.silver
                        : VydraColors.textSecondary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: focused
                          ? VydraColors.silver
                          : VydraColors.textSecondary,
                    ),
                  ),
                ],
              ),
              const Divider(
                height: 14,
                thickness: 0.5,
                color: VydraColors.glassDivider,
              ),
              ...children,
            ],
          ),
        ),
      );
    }

    // An HSL band chip IN its band's colour: tinted when idle,
    // filled with a bright ring when selected; dark text on the
    // light bands (yellow, aqua...) so it stays readable.
    Widget bandChip(int band) {
      final Color c = kHslBandColors[band];
      final bool selected = _hslBand == band;
      final bool darkText = selected && c.computeLuminance() > 0.55;
      return GestureDetector(
        onTap: () => setState(() {
          _hslBand = band;
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? c : c.withValues(alpha: 0.20),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? Colors.white : c.withValues(alpha: 0.55),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            kHslBandNames[band],
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected
                  ? (darkText ? const Color(0xFF1A1A1A) : Colors.white)
                  : VydraColors.textSecondary,
            ),
          ),
        ),
      );
    }

    // A tone-curve channel chip in its channel's colour.
    Widget channelChip(int channel) {
      final Color c = channel == 0
          ? const Color(0xFF9E9E9E)
          : channel == 1
          ? const Color(0xFFE53935)
          : channel == 2
          ? const Color(0xFF43A047)
          : const Color(0xFF1E88E5);
      final bool selected = _curveChannel == channel;
      return GestureDetector(
        onTap: () => setState(() {
          _curveChannel = channel;
        }),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected ? c : c.withValues(alpha: 0.20),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? Colors.white : c.withValues(alpha: 0.55),
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Text(
            kCurveChannelNames[channel],
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: selected ? Colors.white : VydraColors.textSecondary,
            ),
          ),
        ),
      );
    }

    // The Looks strip: live thumbnails of the playhead frame
    // through each preset (Original first). Tapping one applies
    // it as a single undoable step.
    Widget looksRow() {
      return Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            const Text(
              'Looks',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(height: 6),
            SizedBox(
              height: 82,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: kGradeLooks.length,
                separatorBuilder: (BuildContext c, int i) =>
                    const SizedBox(width: 10),
                itemBuilder: (BuildContext c, int i) {
                  final GradeLook look = kGradeLooks[i];
                  final String? thumb = look.id == 'original'
                      ? _lookSource
                      : _lookThumbs[look.id];
                  final bool active = _grade.signature == look.grade.signature;
                  return GestureDetector(
                    onTap: () => _applyLook(look),
                    child: Column(
                      children: <Widget>[
                        Container(
                          width: 52,
                          height: 52,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: active
                                  ? VydraColors.silver
                                  : VydraColors.border,
                              width: active ? 2 : 1,
                            ),
                            color: VydraColors.surfaceFrosted,
                          ),
                          child: thumb == null
                              ? const Icon(
                                  Icons.image_outlined,
                                  size: 18,
                                  color: VydraColors.textTertiary,
                                )
                              : ClipRRect(
                                  borderRadius: BorderRadius.circular(9),
                                  child: Image.file(
                                    File(thumb),
                                    width: 52,
                                    height: 52,
                                    fit: BoxFit.cover,
                                  ),
                                ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          look.name,
                          style: TextStyle(
                            fontSize: 10,
                            fontWeight: active
                                ? FontWeight.w700
                                : FontWeight.w500,
                            color: active
                                ? VydraColors.textPrimary
                                : VydraColors.textSecondary,
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    }

    // The three colour wheels (Shadows / Midtones / Highlights).
    Widget wheelsRow() {
      const List<String> names = <String>[
        'Shadows',
        'Midtones',
        'Highlights',
      ];
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          for (int band = 0; band < 3; band++) ...<Widget>[
            if (band > 0) const SizedBox(width: 8),
            Expanded(
              child: _ColorWheel(
                label: names[band],
                tintR: _grade.wheelAt(band, 0),
                tintG: _grade.wheelAt(band, 1),
                tintB: _grade.wheelAt(band, 2),
                onChanged: (double r, double g, double b) =>
                    _setGrade(_grade.withWheelTint(band, r, g, b)),
                onChangeEnd: _persistGrade,
              ),
            ),
          ],
        ],
      );
    }

    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[VydraColors.surface, VydraColors.surfaceRaised],
        ),
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.palette_outlined,
                size: 18,
                color: VydraColors.silver,
              ),
              const SizedBox(width: 8),
              const Text(
                'Adjust',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textPrimary,
                ),
              ),
              const Spacer(),
              TextButton(
                onPressed: _grade.isNeutral ? null : _resetGrade,
                child: const Text('Reset'),
              ),
            ],
          ),
          looksRow(),
          // Hero dials (Premium Feel round): the four most-
          // reached-for parameters as rotary dials; the full
          // slider set stays in the sections below.
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                _DialControl(
                  label: 'Exposure',
                  value: _grade.exposure,
                  onChanged: (int v) =>
                      _setGrade(_grade.copyWith(exposure: v)),
                  onChangeEnd: _persistGrade,
                ),
                _DialControl(
                  label: 'Temperature',
                  value: _grade.temperature,
                  onChanged: (int v) =>
                      _setGrade(_grade.copyWith(temperature: v)),
                  onChangeEnd: _persistGrade,
                ),
                _DialControl(
                  label: 'Tint',
                  value: _grade.tint,
                  onChanged: (int v) =>
                      _setGrade(_grade.copyWith(tint: v)),
                  onChangeEnd: _persistGrade,
                ),
                _DialControl(
                  label: 'Saturation',
                  value: _grade.saturation,
                  onChanged: (int v) =>
                      _setGrade(_grade.copyWith(saturation: v)),
                  onChangeEnd: _persistGrade,
                ),
              ],
            ),
          ),
          section('Light', Icons.wb_sunny_outlined, 'light', <Widget>[
            slider(
              'Exposure',
              _grade.exposure,
              (GradeSettings g, int v) => g.copyWith(exposure: v),
              gradient: kGradLight,
            ),
            slider(
              'Contrast',
              _grade.contrast,
              (GradeSettings g, int v) => g.copyWith(contrast: v),
              gradient: kGradContrast,
            ),
            slider(
              'Highlights',
              _grade.highlights,
              (GradeSettings g, int v) => g.copyWith(highlights: v),
              gradient: kGradLight,
            ),
            slider(
              'Shadows',
              _grade.shadows,
              (GradeSettings g, int v) => g.copyWith(shadows: v),
              gradient: kGradLight,
            ),
            slider(
              'Whites',
              _grade.whites,
              (GradeSettings g, int v) => g.copyWith(whites: v),
              gradient: kGradLight,
            ),
            slider(
              'Blacks',
              _grade.blacks,
              (GradeSettings g, int v) => g.copyWith(blacks: v),
              gradient: kGradLight,
            ),
            slider(
              'Brilliance',
              _grade.brilliance,
              (GradeSettings g, int v) => g.copyWith(brilliance: v),
              gradient: kGradLight,
            ),
            slider(
              'Fade',
              _grade.fade,
              (GradeSettings g, int v) => g.copyWith(fade: v),
              gradient: kGradFade,
            ),
          ]),
          section('Color', Icons.color_lens_outlined, 'color', <Widget>[
            slider(
              'Saturation',
              _grade.saturation,
              (GradeSettings g, int v) => g.copyWith(saturation: v),
              gradient: kGradSaturation,
            ),
            slider(
              'Vibrance',
              _grade.vibrance,
              (GradeSettings g, int v) => g.copyWith(vibrance: v),
              gradient: kGradVibrance,
            ),
            slider(
              'Temperature',
              _grade.temperature,
              (GradeSettings g, int v) => g.copyWith(temperature: v),
              gradient: kGradTemperature,
            ),
            slider(
              'Tint',
              _grade.tint,
              (GradeSettings g, int v) => g.copyWith(tint: v),
              gradient: kGradTint,
            ),
          ]),
          section('Colour Wheels', Icons.blur_circular, null, <Widget>[
            wheelsRow(),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Drag a wheel\'s puck toward a colour to tint that '
                'range; double-tap a wheel to reset it.',
                style: TextStyle(
                  fontSize: 11,
                  color: VydraColors.textTertiary,
                ),
              ),
            ),
          ]),
          section('Color Tools', Icons.tune, 'tools', <Widget>[
                  const Padding(
                    padding: EdgeInsets.only(top: 4, bottom: 2),
                    child: Text(
                      'HSL mixer — pick a colour band, then bend it',
                      style: TextStyle(
                        fontSize: 11,
                        color: VydraColors.textTertiary,
                      ),
                    ),
                  ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (int b = 0; b < kHslBandNames.length; b++) bandChip(b),
              ],
            ),
            slider(
              'Hue',
              _grade.hslAt(_hslBand, 0),
              (GradeSettings g, int v) => g.withHsl(_hslBand, 0, v),
              gradient: kGradHue,
            ),
            slider(
              'Saturation',
              _grade.hslAt(_hslBand, 1),
              (GradeSettings g, int v) => g.withHsl(_hslBand, 1, v),
              gradient: <Color>[const Color(0xFF8E8E93), hslBandColor],
            ),
            slider(
              'Luminance',
              _grade.hslAt(_hslBand, 2),
              (GradeSettings g, int v) => g.withHsl(_hslBand, 2, v),
              gradient: <Color>[
                const Color(0xFF000000),
                hslBandColor,
                const Color(0xFFFFFFFF),
              ],
            ),
                  const Padding(
                    padding: EdgeInsets.only(top: 8, bottom: 2),
                    child: Text(
                      'Tone curves — pick a channel, then bend its '
                      'shadows, midtones and highlights',
                      style: TextStyle(
                        fontSize: 11,
                        color: VydraColors.textTertiary,
                      ),
                    ),
                  ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: <Widget>[
                for (int c = 0; c < kCurveChannelNames.length; c++)
                  channelChip(c),
              ],
            ),
            slider(
              'Shadows',
              _grade.curveAt(_curveChannel, 0),
              (GradeSettings g, int v) => g.withCurve(_curveChannel, 0, v),
              gradient: _curveChannel == 0
                  ? kGradLight
                  : <Color>[
                      const Color(0xFF000000),
                      curveChannelColor,
                      const Color(0xFFFFFFFF),
                    ],
            ),
            slider(
              'Midtones',
              _grade.curveAt(_curveChannel, 1),
              (GradeSettings g, int v) => g.withCurve(_curveChannel, 1, v),
              gradient: _curveChannel == 0
                  ? kGradLight
                  : <Color>[
                      const Color(0xFF000000),
                      curveChannelColor,
                      const Color(0xFFFFFFFF),
                    ],
            ),
            slider(
              'Highlights',
              _grade.curveAt(_curveChannel, 2),
              (GradeSettings g, int v) => g.withCurve(_curveChannel, 2, v),
              gradient: _curveChannel == 0
                  ? kGradLight
                  : <Color>[
                      const Color(0xFF000000),
                      curveChannelColor,
                      const Color(0xFFFFFFFF),
                    ],
            ),
          ]),
          section('Effects', Icons.auto_fix_high_outlined, 'effects', <Widget>[
            slider(
              'Vignette',
              _grade.vignette,
              (GradeSettings g, int v) => g.copyWith(vignette: v),
              min: 0,
              gradient: kGradVignette,
            ),
                  slider(
                    'Grain',
                    _grade.grain,
                    (GradeSettings g, int v) => g.copyWith(grain: v),
                    min: 0,
                  ),
                  slider(
                    'Clarity',
                    _grade.clarity,
                    (GradeSettings g, int v) => g.copyWith(clarity: v),
                    min: 0,
                  ),
                  slider(
                    'Noise Reduction',
                    _grade.noiseReduction,
                    (GradeSettings g, int v) =>
                        g.copyWith(noiseReduction: v),
                    min: 0,
                  ),
                  slider(
                    'Sharpen',
                    _grade.sharpen,
                    (GradeSettings g, int v) => g.copyWith(sharpen: v),
                    min: 0,
                  ),
          ]),
          section(
            'Geometry',
            Icons.crop_rotate_outlined,
            'geometry',
            <Widget>[
              slider(
                'Perspective V',
                _grade.perspectiveV,
                (GradeSettings g, int v) => g.copyWith(perspectiveV: v),
              ),
              slider(
                'Perspective H',
                _grade.perspectiveH,
                (GradeSettings g, int v) => g.copyWith(perspectiveH: v),
              ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Preview shows the grade on the frame at the playhead; '
            'export renders it into the video. Effects and '
            'Geometry render in the native grade pass (SDR) at '
            'export; the preview still uses the same math.',
            style: TextStyle(
              fontSize: 11,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
      ),
    );
  }


  /// Shared chrome for the Color sub-panels (Mask Blur, Color
  /// Scopes, Motion Blur, LockSteady, Smart Continuity): the
  /// same floating-glass card as the Adjust panel.
  Widget _colorPanelCard({
    required IconData icon,
    required String title,
    required List<Widget> children,
  }) {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[VydraColors.surface, VydraColors.surfaceRaised],
        ),
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(icon, size: 18, color: VydraColors.silver),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
              ),
              GestureDetector(
                onTap: () => _toggleColorPanel(_colorPanel ?? ''),
                child: const Icon(
                  Icons.close,
                  size: 18,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ...children,
        ],
      ),
    );
  }

  Widget _panelActionChip(
    String label, {
    required bool selected,
    required VoidCallback? onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: selected
              ? VydraColors.glassSelected
              : VydraColors.surfaceFrosted,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? VydraColors.silver : VydraColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: selected
                ? VydraColors.silver
                : VydraColors.textSecondary,
          ),
        ),
      ),
    );
  }

  /// The open Color sub-panel's card, by [_colorPanel].
  Widget _buildColorPanel() {
    switch (_colorPanel) {
      case 'mask':
        return _buildMaskCard();
      case 'scopes':
        return _buildScopesCard();
      case 'motion':
        if (_clips.isEmpty) {
          return _colorPanelCard(
            icon: Icons.blur_on,
            title: 'Motion Blur',
            children: const <Widget>[
              Text(
                'Import a video first.',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          );
        }
        return _buildPreRenderCard('motionBlur');
      case 'stabilize':
        if (_clips.isEmpty) {
          return _colorPanelCard(
            icon: Icons.center_focus_strong,
            title: 'LockSteady',
            children: const <Widget>[
              Text(
                'Import a video first.',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          );
        }
        return _buildPreRenderCard('stabilize');
      case 'continuity':
        return _buildContinuityCard();
      default:
        return const SizedBox.shrink();
    }
  }

  /// The open Effects & Tracking sub-panel's card, by [_fxPanel].
  Widget _buildFxPanel() {
    switch (_fxPanel) {
      case 'follow':
        return _buildFollowCard();
      case 'track':
        return _buildTrackCard();
      case 'overlays':
        return _buildOverlaysCard();
      case 'animation':
        return _buildAnimationCard();
      case 'cutout':
        return _buildCutoutCard();
      case 'particles':
        return _buildParticlesCard();
      case 'chroma':
        return _buildChromaCard();
      case 'split':
        return _buildSplitCard();
      default:
        return const SizedBox.shrink();
    }
  }

  /// One labelled slider row for the FX panels (the Text panel's
  /// row shape): live updates through [onChanged], one persist
  /// on release through [onChangeEnd].
  Widget _fxSliderRow({
    required String label,
    required double value,
    required double min,
    required double max,
    required String display,
    required ValueChanged<double> onChanged,
    required VoidCallback onChangeEnd,
  }) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 52,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max > min ? max : min + 1,
            onChanged: onChanged,
            onChangeEnd: (_) => onChangeEnd(),
          ),
        ),
        SizedBox(
          width: 40,
          child: Text(
            display,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }

  /// The From/To window rows shared by the Overlays, Particles
  /// and Animation-adjacent panels (the Text panel's window
  /// pattern): [startMs]/[endMs] on the edit clock, kept at
  /// least 250 ms apart inside the edit.
  List<Widget> _fxWindowRows({
    required int startMs,
    required int endMs,
    required void Function(int startMs, int endMs) onChange,
    required VoidCallback onChangeEnd,
  }) {
    final int editDuration = _editDurationMs;
    return <Widget>[
      _fxSliderRow(
        label: 'From',
        value: startMs.clamp(0, editDuration).toDouble(),
        min: 0,
        max: editDuration <= 0 ? 1 : editDuration.toDouble(),
        display: _formatDuration(Duration(milliseconds: startMs)),
        onChanged: (double v) {
          final int s = v.round().clamp(
            0,
            endMs - 250 < 0 ? 0 : endMs - 250,
          ).toInt();
          onChange(s, endMs);
        },
        onChangeEnd: onChangeEnd,
      ),
      _fxSliderRow(
        label: 'To',
        value: endMs.clamp(0, editDuration).toDouble(),
        min: 0,
        max: editDuration <= 0 ? 1 : editDuration.toDouble(),
        display: _formatDuration(Duration(milliseconds: endMs)),
        onChanged: (double v) {
          final int e = v.round().clamp(
            startMs + 250 > editDuration ? editDuration : startMs + 250,
            editDuration,
          ).toInt();
          onChange(startMs, e);
        },
        onChangeEnd: onChangeEnd,
      ),
    ];
  }

  /// Small muted copy line for the FX panels.
  Widget _fxNote(String text) {
    return Text(
      text,
      style: const TextStyle(
        fontSize: 12,
        color: VydraColors.textTertiary,
      ),
    );
  }

  /// The Auto Follow panel: aspect chips + the shared pre-render
  /// Apply/Remove/progress block (the clip carries ONE
  /// pre-render — the Phase A slot rules).
  Widget _buildFollowCard() {
    if (_clips.isEmpty) {
      return _colorPanelCard(
        icon: Icons.gps_fixed,
        title: 'Auto Follow',
        children: <Widget>[_fxNote('Import a video first.')],
      );
    }
    final int target = _speedTargetIndex;
    final EditClip clip = _clips[target];
    final bool hasThis = clip.preRenderKind == 'follow';
    final bool hasOther = clip.hasPreRender && !hasThis;
    return _colorPanelCard(
      icon: Icons.gps_fixed,
      title: 'Auto Follow · clip ${target + 1} of ${_clips.length}',
      children: <Widget>[
        Row(
          children: <Widget>[
            for (final String aspect in <String>['9:16', '1:1', '16:9']) ...<Widget>[
              _panelActionChip(
                aspect,
                selected: _followAspect == aspect,
                onTap: () {
                  setState(() {
                    _followAspect = aspect;
                  });
                },
              ),
              const SizedBox(width: 8),
            ],
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            _panelActionChip(
              _preRendering
                  ? 'Rendering…'
                  : hasThis
                      ? 'Re-render'
                      : 'Apply',
              selected: hasThis,
              onTap: _preRendering ? null : () => _applyPreRender('follow'),
            ),
            const SizedBox(width: 8),
            if (clip.hasPreRender)
              _panelActionChip(
                'Remove',
                selected: false,
                onTap: _preRendering ? null : _removePreRender,
              ),
          ],
        ),
        if (_preRendering) ...<Widget>[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: _preRenderProgress,
            color: VydraColors.silver,
            backgroundColor: VydraColors.surfaceFrosted,
          ),
          const SizedBox(height: 6),
          _fxNote('Rendering a new copy of the clip…'),
        ],
        if (hasOther) ...<Widget>[
          const SizedBox(height: 8),
          _fxNote(
            'This clip already carries a '
            '${_preRenderKindName(clip.preRenderKind)} render — '
            'applying this one replaces it.',
          ),
        ],
        if (clip.hasPreRender && clip.preRenderNoAudio) ...<Widget>[
          const SizedBox(height: 8),
          _fxNote(
            'The rendered copy has no sound — its audio could '
            'not be copied through the render.',
          ),
        ],
        const SizedBox(height: 8),
        _fxNote(
          'Renders a new copy of the clip reframed to the chosen '
          'shape, following the moving subject — translation and '
          'zoom only. Up to 1 minute per clip, 1080p max.',
        ),
      ],
    );
  }

  /// The Cutout panel: mode chips, background colour swatches
  /// (subject mode), and the shared pre-render Apply/Remove
  /// block. The model is the on-device Finder brain.
  Widget _buildCutoutCard() {
    if (_clips.isEmpty) {
      return _colorPanelCard(
        icon: Icons.person_remove,
        title: 'Cutout',
        children: <Widget>[_fxNote('Import a video first.')],
      );
    }
    final int target = _speedTargetIndex;
    final EditClip clip = _clips[target];
    final bool hasThis = clip.preRenderKind == 'cutout';
    final bool hasOther = clip.hasPreRender && !hasThis;
    return _colorPanelCard(
      icon: Icons.person_remove,
      title: 'Cutout · clip ${target + 1} of ${_clips.length}',
      children: <Widget>[
        Row(
          children: <Widget>[
            _panelActionChip(
              'Subject',
              selected: _cutoutMode == 'subject',
              onTap: () {
                setState(() {
                  _cutoutMode = 'subject';
                });
              },
            ),
            const SizedBox(width: 8),
            _panelActionChip(
              'Background',
              selected: _cutoutMode == 'background',
              onTap: () {
                setState(() {
                  _cutoutMode = 'background';
                });
              },
            ),
          ],
        ),
        if (_cutoutMode == 'subject') ...<Widget>[
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              const SizedBox(
                width: 52,
                child: Text(
                  'Backdrop',
                  style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ),
              for (final int colorValue in _textColors)
                GestureDetector(
                  onTap: () {
                    setState(() {
                      _cutoutColor = colorValue;
                    });
                  },
                  child: Container(
                    width: 24,
                    height: 24,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: Color(colorValue),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _cutoutColor == colorValue
                            ? VydraColors.silver
                            : VydraColors.border,
                        width: _cutoutColor == colorValue ? 2 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            _panelActionChip(
              _preRendering
                  ? 'Rendering…'
                  : hasThis
                      ? 'Re-render'
                      : 'Apply',
              selected: hasThis,
              onTap: _preRendering ? null : () => _applyPreRender('cutout'),
            ),
            const SizedBox(width: 8),
            if (clip.hasPreRender)
              _panelActionChip(
                'Remove',
                selected: false,
                onTap: _preRendering ? null : _removePreRender,
              ),
          ],
        ),
        if (_preRendering) ...<Widget>[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: _preRenderProgress,
            color: VydraColors.silver,
            backgroundColor: VydraColors.surfaceFrosted,
          ),
          const SizedBox(height: 6),
          _fxNote('Rendering a new copy of the clip…'),
        ],
        if (hasOther) ...<Widget>[
          const SizedBox(height: 8),
          _fxNote(
            'This clip already carries a '
            '${_preRenderKindName(clip.preRenderKind)} render — '
            'applying this one replaces it.',
          ),
        ],
        if (clip.hasPreRender && clip.preRenderNoAudio) ...<Widget>[
          const SizedBox(height: 8),
          _fxNote(
            'The rendered copy has no sound — its audio could '
            'not be copied through the render.',
          ),
        ],
        const SizedBox(height: 8),
        _fxNote(
          _cutoutMode == 'subject'
              ? 'Runs the on-device Finder model on every frame '
                  'and keeps the subject over the backdrop colour. '
                  'Processing is slow — the model looks at each '
                  'frame one by one. Up to 1 minute per clip, '
                  '1080p max.'
              : 'Runs the on-device Finder model on every frame '
                  'and strongly blurs the subject region out. '
                  'Full object removal is the AI Studio remover, '
                  'coming in M4. Processing is slow — the model '
                  'looks at each frame one by one. Up to 1 minute '
                  'per clip, 1080p max.',
        ),
      ],
    );
  }

  /// The Overlays panel: the image overlay list, Add image, and
  /// the selected overlay's window / scale / rotation / opacity
  /// controls. Position is edited on the stage (drag).
  Widget _buildOverlaysCard() {
    final ImageOverlay? selected = _selectedImageOverlay;
    return _colorPanelCard(
      icon: Icons.layers_outlined,
      title: 'Overlays',
      children: <Widget>[
        Row(
          children: <Widget>[
            _panelActionChip(
              _importing ? 'Importing…' : 'Add image',
              selected: false,
              onTap: _importing ? null : _addImageOverlay,
            ),
            const Spacer(),
            if (_imageOverlays.isNotEmpty)
              Text(
                '${_imageOverlays.length} on the edit',
                style: const TextStyle(
                  fontSize: 12,
                  color: VydraColors.textTertiary,
                ),
              ),
          ],
        ),
        if (_imageOverlays.isEmpty) ...<Widget>[
          const SizedBox(height: 8),
          _fxNote(
            'No image overlays yet. Add a still — a logo, a '
            'sticker, a photo — and drag it on the stage.',
          ),
        ],
        if (_imageOverlays.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (int i = 0; i < _imageOverlays.length; i++)
                _panelActionChip(
                  'Image ${i + 1}',
                  selected: _imageOverlays[i].id == _selectedImageOverlayId,
                  onTap: () {
                    setState(() {
                      _selectedImageOverlayId = _imageOverlays[i].id;
                    });
                  },
                ),
            ],
          ),
        ],
        if (selected != null) ...<Widget>[
          const SizedBox(height: 6),
          ..._fxWindowRows(
            startMs: selected.startMs,
            endMs: selected.endMs,
            onChange: (int s, int e) => _updateImageOverlay(
              selected.id,
              (ImageOverlay o) => o.copyWith(startMs: s, endMs: e),
              persist: false,
            ),
            onChangeEnd: _persistImageOverlays,
          ),
          _fxSliderRow(
            label: 'Scale',
            value: selected.scale * 100,
            min: 5,
            max: 100,
            display: '${(selected.scale * 100).round()}%',
            onChanged: (double v) => _updateImageOverlay(
              selected.id,
              (ImageOverlay o) => o.copyWith(scale: v / 100),
              persist: false,
            ),
            onChangeEnd: _persistImageOverlays,
          ),
          _fxSliderRow(
            label: 'Rotate',
            value: selected.rotationDeg,
            min: -180,
            max: 180,
            display: '${selected.rotationDeg.round()}°',
            onChanged: (double v) => _updateImageOverlay(
              selected.id,
              (ImageOverlay o) => o.copyWith(rotationDeg: v),
              persist: false,
            ),
            onChangeEnd: _persistImageOverlays,
          ),
          _fxSliderRow(
            label: 'Opacity',
            value: selected.opacity * 100,
            min: 0,
            max: 100,
            display: '${(selected.opacity * 100).round()}%',
            onChanged: (double v) => _updateImageOverlay(
              selected.id,
              (ImageOverlay o) => o.copyWith(opacity: v / 100),
              persist: false,
            ),
            onChangeEnd: _persistImageOverlays,
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: _deleteSelectedImageOverlay,
              icon: const Icon(Icons.delete_outline, size: 16),
              label: const Text('Delete overlay'),
              style: TextButton.styleFrom(
                foregroundColor: VydraColors.error,
              ),
            ),
          ),
        ],
        const SizedBox(height: 4),
        _fxNote(
          'Image overlays paint over the video and its PiP '
          'overlays, under the texts — the same order the export '
          'composites them in.',
        ),
      ],
    );
  }

  /// The Animation panel: pick a text or image overlay, then a
  /// preset and a ramp duration. Image overlays animate
  /// smoothly in the export's GL pass; texts render stepped
  /// (the panel does not belabour the difference).
  Widget _buildAnimationCard() {
    final List<({String key, String label})> targets =
        <({String key, String label})>[
      for (final TextItem t in _texts)
        (key: 'text:${t.id}', label: 'Text “${t.text}”'),
      for (int i = 0; i < _imageOverlays.length; i++)
        (key: 'image:${_imageOverlays[i].id}', label: 'Image ${i + 1}'),
    ];
    final String? targetKey = targets.any(
          (({String key, String label}) t) => t.key == _animTargetKey,
        )
        ? _animTargetKey
        : (targets.isEmpty ? null : targets.first.key);
    AnimSpec? current;
    if (targetKey != null) {
      if (targetKey.startsWith('text:')) {
        final String id = targetKey.substring(5);
        for (final TextItem t in _texts) {
          if (t.id == id) current = t.anim;
        }
      } else {
        final String id = targetKey.substring(6);
        for (final ImageOverlay o in _imageOverlays) {
          if (o.id == id) current = o.anim;
        }
      }
    }
    void applyAnim(AnimSpec next, {bool persist = true}) {
      if (targetKey == null) return;
      if (targetKey.startsWith('text:')) {
        final String id = targetKey.substring(5);
        if (persist) {
          _updateText(id, (TextItem t) => t.copyWith(anim: next));
        } else {
          // Slider drags update live and persist once on
          // release (the text panel's pattern).
          setState(() {
            _texts = <TextItem>[
              for (final TextItem t in _texts)
                t.id == id ? t.copyWith(anim: next) : t,
            ];
          });
        }
      } else {
        final String id = targetKey.substring(6);
        _updateImageOverlay(
          id,
          (ImageOverlay o) => o.copyWith(anim: next),
          persist: persist,
        );
      }
    }

    void persistAnimTarget() {
      if (targetKey == null) return;
      if (targetKey.startsWith('text:')) {
        _persistTexts();
      } else {
        _persistImageOverlays();
      }
    }

    const Map<String, String> presetLabels = <String, String>{
      'none': 'None',
      'fadeIn': 'Fade in',
      'slideUp': 'Slide up',
      'slideDown': 'Slide down',
      'slideLeft': 'Slide left',
      'slideRight': 'Slide right',
      'scaleIn': 'Scale in',
      'spinIn': 'Spin in',
      'bounce': 'Bounce',
      'fadeOut': 'Fade out',
    };
    return _colorPanelCard(
      icon: Icons.animation,
      title: 'Animation',
      children: <Widget>[
        if (targets.isEmpty)
          _fxNote(
            'Nothing to animate yet — add a text (Edit tab) or '
            'an image overlay first.',
          )
        else ...<Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final ({String key, String label}) t in targets)
                _panelActionChip(
                  t.label,
                  selected: t.key == targetKey,
                  onTap: () {
                    setState(() {
                      _animTargetKey = t.key;
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final String preset in kAnimPresets)
                _panelActionChip(
                  presetLabels[preset]!,
                  selected: (current?.preset ?? 'none') == preset,
                  onTap: () => applyAnim(
                    (current ?? const AnimSpec()).copyWith(preset: preset),
                  ),
                ),
            ],
          ),
          if (current != null && !current.isNone)
            _fxSliderRow(
              label: 'Duration',
              value: current.durationMs.toDouble(),
              min: 100,
              max: 3000,
              display:
                  '${(current.durationMs / 1000).toStringAsFixed(1)}s',
              onChanged: (double v) => applyAnim(
                current!.copyWith(durationMs: v.round()),
                persist: false,
              ),
              onChangeEnd: persistAnimTarget,
            ),
          const SizedBox(height: 4),
          _fxNote(
            'Entrances play over the first stretch of the '
            'overlay\'s window; Fade out plays over its last '
            'stretch. The duration never exceeds the window.',
          ),
        ],
      ],
    );
  }

  /// The Particles panel: layers with a preset, a window and an
  /// intensity. The export renders the real procedural
  /// particles in the composite pass; the stage preview is a
  /// lighter approximation of the same family.
  Widget _buildParticlesCard() {
    ParticleLayer? selected;
    for (final ParticleLayer p in _particles) {
      if (p.id == _selectedParticleId) selected = p;
    }
    void update(ParticleLayer Function(ParticleLayer) fn,
        {bool persist = true}) {
      final ParticleLayer? sel = selected;
      if (sel == null) return;
      setState(() {
        _particles = <ParticleLayer>[
          for (final ParticleLayer p in _particles)
            p.id == sel.id ? fn(p) : p,
        ];
      });
      if (persist) _persistParticles();
    }

    const Map<String, String> presetLabels = <String, String>{
      'dust': 'Dust',
      'sparkles': 'Sparkles',
      'snow': 'Snow',
    };
    return _colorPanelCard(
      icon: Icons.grain,
      title: 'Particles',
      children: <Widget>[
        Row(
          children: <Widget>[
            _panelActionChip(
              'Add layer',
              selected: false,
              onTap: () {
                final int editDuration = _editDurationMs;
                final ParticleLayer layer = ParticleLayer(
                  id: '${DateTime.now().microsecondsSinceEpoch}',
                  preset: 'dust',
                  startMs: 0,
                  endMs: editDuration <= 0 ? 5000 : editDuration,
                );
                setState(() {
                  _particles = <ParticleLayer>[..._particles, layer];
                  _selectedParticleId = layer.id;
                });
                _persistParticles();
              },
            ),
            const Spacer(),
            if (_particles.isNotEmpty)
              Text(
                '${_particles.length} layer(s)',
                style: const TextStyle(
                  fontSize: 12,
                  color: VydraColors.textTertiary,
                ),
              ),
          ],
        ),
        if (_particles.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (int i = 0; i < _particles.length; i++)
                _panelActionChip(
                  'Layer ${i + 1} · ${presetLabels[_particles[i].preset]}',
                  selected: _particles[i].id == _selectedParticleId,
                  onTap: () {
                    setState(() {
                      _selectedParticleId = _particles[i].id;
                    });
                  },
                ),
            ],
          ),
        ],
        if (selected != null) ...<Widget>[
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              for (final String preset in presetLabels.keys) ...<Widget>[
                _panelActionChip(
                  presetLabels[preset]!,
                  selected: selected.preset == preset,
                  onTap: () => update(
                    (ParticleLayer p) => p.copyWith(preset: preset),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
          ..._fxWindowRows(
            startMs: selected.startMs,
            endMs: selected.endMs,
            onChange: (int s, int e) => update(
              (ParticleLayer p) => p.copyWith(startMs: s, endMs: e),
              persist: false,
            ),
            onChangeEnd: _persistParticles,
          ),
          _fxSliderRow(
            label: 'Intensity',
            value: selected.intensity.toDouble(),
            min: 0,
            max: 100,
            display: '${selected.intensity}%',
            onChanged: (double v) => update(
              (ParticleLayer p) => p.copyWith(intensity: v.round()),
              persist: false,
            ),
            onChangeEnd: _persistParticles,
          ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: () {
                setState(() {
                  _particles = _particles
                      .where((ParticleLayer p) => p.id != selected!.id)
                      .toList();
                  _selectedParticleId = null;
                });
                _persistParticles();
              },
              icon: const Icon(Icons.delete_outline, size: 16),
              label: const Text('Delete layer'),
              style: TextButton.styleFrom(
                foregroundColor: VydraColors.error,
              ),
            ),
          ),
        ],
        const SizedBox(height: 4),
        _fxNote(
          'Decorative procedural particles, rendered into the '
          'export. The stage preview is an approximation of the '
          'same effect.',
        ),
      ],
    );
  }

  /// The Chroma Key panel: pick a video-track entry or an image
  /// overlay, enable the key, pick the colour, set tolerance.
  /// The preview is a keyed STILL (the live PiP cannot be
  /// shader-keyed in Flutter) — labelled as such.
  Widget _buildChromaCard() {
    // The target list: every video-track entry, then every
    // image overlay.
    final List<({String key, String label})> targets =
        <({String key, String label})>[
      for (int t = 0; t < _vTracks.length; t++)
        for (int i = 0; i < _vTracks[t].length; i++)
          (
            key: 'video:$t:$i',
            label: 'V${t + 2} clip ${i + 1}',
          ),
      for (int i = 0; i < _imageOverlays.length; i++)
        (key: 'image:${_imageOverlays[i].id}', label: 'Image ${i + 1}'),
    ];
    final String? targetKey = targets.any(
          (({String key, String label}) t) => t.key == _chromaTargetKey,
        )
        ? _chromaTargetKey
        : (targets.isEmpty ? null : targets.first.key);
    int? keyColor;
    int tolerance = 50;
    if (targetKey != null) {
      if (targetKey.startsWith('image:')) {
        final String id = targetKey.substring(6);
        for (final ImageOverlay o in _imageOverlays) {
          if (o.id == id) {
            keyColor = o.keyColorArgb;
            tolerance = o.keyTolerance;
          }
        }
      } else {
        final List<String> parts = targetKey.split(':');
        final int t = int.tryParse(parts[1]) ?? -1;
        final int i = int.tryParse(parts[2]) ?? -1;
        if (t >= 0 && t < _vTracks.length && i >= 0 && i < _vTracks[t].length) {
          keyColor = _vTracks[t][i].keyColorArgb;
          tolerance = _vTracks[t][i].keyTolerance;
        }
      }
    }
    void applyKey({
      int? color,
      int? tol,
      bool clear = false,
      bool persist = true,
    }) {
      if (targetKey == null) return;
      // Keep the state field in step with the panel's resolved
      // target (which defaults to the first target before the
      // user taps a chip), so the keyed-still refresh reads the
      // same target the panel is editing.
      _chromaTargetKey = targetKey;
      if (targetKey.startsWith('image:')) {
        final String id = targetKey.substring(6);
        _updateImageOverlay(
          id,
          (ImageOverlay o) => clear
              ? o.copyWith(clearKey: true)
              : o.copyWith(
                  keyColorArgb: color ?? o.keyColorArgb,
                  keyTolerance: tol ?? o.keyTolerance,
                ),
          persist: persist,
        );
        if (!persist) return;
      } else {
        final List<String> parts = targetKey.split(':');
        final int t = int.tryParse(parts[1]) ?? -1;
        final int i = int.tryParse(parts[2]) ?? -1;
        if (t < 0 || t >= _vTracks.length || i < 0 || i >= _vTracks[t].length) {
          return;
        }
        setState(() {
          _vTracks = <List<OverlayClip>>[
            for (int tt = 0; tt < _vTracks.length; tt++)
              <OverlayClip>[
                for (int ii = 0; ii < _vTracks[tt].length; ii++)
                  if (tt == t && ii == i)
                    clear
                        ? _vTracks[tt][ii].copyWith(clearKey: true)
                        : _vTracks[tt][ii].copyWith(
                            keyColorArgb:
                                color ?? _vTracks[tt][ii].keyColorArgb,
                            keyTolerance:
                                tol ?? _vTracks[tt][ii].keyTolerance,
                          )
                  else
                    _vTracks[tt][ii],
              ],
          ];
        });
        if (!persist) return;
        _persistOverlays();
      }
      _refreshKeyedStill();
    }

    const List<({int color, String label})> swatches =
        <({int color, String label})>[
      (color: 0xFF00FF00, label: 'Green'),
      (color: 0xFF0000FF, label: 'Blue'),
      (color: 0xFFFF00FF, label: 'Magenta'),
      (color: 0xFF00FFFF, label: 'Cyan'),
    ];
    return _colorPanelCard(
      icon: Icons.gradient,
      title: 'Chroma Key',
      children: <Widget>[
        if (targets.isEmpty)
          _fxNote(
            'Nothing to key yet — add a video overlay track '
            '(timeline + Track) or an image overlay first.',
          )
        else ...<Widget>[
          // Plain-words explainer (2026-12-05), same
          // treatment as Color Scopes: the panel never said
          // what keying actually does.
          _fxNote(
            'Chroma Key knocks out one colour so you can see '
            'through it — the green-screen trick. Pick the '
            'colour to remove below; Tolerance widens or '
            'narrows the net.',
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final ({String key, String label}) t in targets)
                _panelActionChip(
                  t.label,
                  selected: t.key == targetKey,
                  onTap: () {
                    setState(() {
                      _chromaTargetKey = t.key;
                      _keyedStillPath = null;
                    });
                    _refreshKeyedStill();
                  },
                ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              _panelActionChip(
                keyColor == null ? 'Enable key' : 'Key on',
                selected: keyColor != null,
                onTap: () {
                  if (keyColor == null) {
                    applyKey(color: 0xFF00FF00);
                  } else {
                    applyKey(clear: true);
                  }
                },
              ),
              const SizedBox(width: 8),
              for (final ({int color, String label}) s in swatches)
                GestureDetector(
                  onTap: () => applyKey(color: s.color),
                  child: Container(
                    width: 24,
                    height: 24,
                    margin: const EdgeInsets.only(right: 6),
                    decoration: BoxDecoration(
                      color: Color(s.color),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: keyColor == s.color
                            ? VydraColors.silver
                            : VydraColors.border,
                        width: keyColor == s.color ? 2 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          if (keyColor != null)
            _fxSliderRow(
              label: 'Tolerance',
              value: tolerance.toDouble(),
              min: 0,
              max: 100,
              display: '$tolerance',
              onChanged: (double v) =>
                  applyKey(tol: v.round(), persist: false),
              onChangeEnd: () {
                // One persist for the whole drag, then the
                // keyed still re-renders at the final tolerance.
                if (targetKey != null &&
                    targetKey.startsWith('image:')) {
                  _persistImageOverlays();
                } else {
                  _persistOverlays();
                }
                _refreshKeyedStill();
              },
            ),
          if (keyColor != null && Platform.isAndroid) ...<Widget>[
            const SizedBox(height: 6),
            if (_keyedStillBusy)
              _fxNote('Rendering the key preview…')
            else if (_keyedStillPath != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.file(
                  File(_keyedStillPath!),
                  fit: BoxFit.contain,
                  errorBuilder: (
                    BuildContext context,
                    Object error,
                    StackTrace? stackTrace,
                  ) {
                    return _fxNote('The key preview could not be shown.');
                  },
                ),
              )
            else
              _fxNote('No key preview yet for this frame.'),
            const SizedBox(height: 4),
            _fxNote(
              'Key preview (still): the frame at the playhead, '
              'keyed with the same math the export uses. The live '
              'PiP preview cannot be keyed, so it keeps showing '
              'the un-keyed inset.',
            ),
          ],
          if (keyColor != null && !Platform.isAndroid)
            _fxNote(
              'The key applies in Android exports; the keyed '
              'preview still is Android only in this build.',
            ),
          const SizedBox(height: 4),
          _fxNote(
            'Pixels near the key colour fade out with a soft '
            'edge — wider tolerance eats more of the colour\'s '
            'neighbourhood.',
          ),
        ],
      ],
    );
  }

  /// The Split Screen panel: choose the partner overlay entry
  /// and the layout. The split runs over the partner's window
  /// only.
  Widget _buildSplitCard() {
    final List<({int track, int index, OverlayClip entry})> entries =
        <({int track, int index, OverlayClip entry})>[
      for (int t = 0; t < _vTracks.length; t++)
        for (int i = 0; i < _vTracks[t].length; i++)
          (track: t, index: i, entry: _vTracks[t][i]),
    ];
    return _colorPanelCard(
      icon: Icons.splitscreen,
      title: 'Split Screen',
      children: <Widget>[
        if (entries.isEmpty)
          _fxNote(
            'No overlay video to split with yet — add a video '
            'overlay track first (timeline + Track).',
          )
        else ...<Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final ({int track, int index, OverlayClip entry}) e
                  in entries)
                _panelActionChip(
                  'V${e.track + 2} clip ${e.index + 1}',
                  selected: _splitScreen?.matches(e.track, e.entry) ?? false,
                  onTap: () {
                    setState(() {
                      _splitScreen = SplitScreenSpec(
                        layout: _splitScreen?.layout ?? 'side',
                        trackIndex: e.track,
                        entryStartMs: e.entry.startOffsetMs,
                        entrySourcePath: e.entry.sourcePath,
                      );
                    });
                    _persistSplitScreen();
                  },
                ),
            ],
          ),
          if (_splitScreen != null) ...<Widget>[
            const SizedBox(height: 8),
            // Wrap, not Row (panel layout round, 2026-12-05):
            // the two layout chips + Clear sum to ~312dp —
            // inside the panel on wide phones, over it on
            // narrow ones. Same defect class as the Mask Blur
            // row; wrapping removes the risk.
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                _panelActionChip(
                  'Side by side',
                  selected: _splitScreen!.layout == 'side',
                  onTap: () {
                    setState(() {
                      _splitScreen =
                          _splitScreen!.copyWith(layout: 'side');
                    });
                    _persistSplitScreen();
                  },
                ),
                _panelActionChip(
                  'Top / bottom',
                  selected: _splitScreen!.layout == 'top',
                  onTap: () {
                    setState(() {
                      _splitScreen = _splitScreen!.copyWith(layout: 'top');
                    });
                    _persistSplitScreen();
                  },
                ),
                TextButton(
                  onPressed: () {
                    setState(() {
                      _splitScreen = null;
                    });
                    _persistSplitScreen();
                  },
                  child: const Text('Clear'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 4),
          _fxNote(
            'Applies over the partner clip\'s window only: the '
            'main video and the partner each fill one half, '
            'centre-cropped. Outside the window the partner '
            'plays as a normal overlay inset.',
          ),
        ],
      ],
    );
  }

  /// The 3D Track panel — honestly a 2D point track (the tab
  /// keeps the toolbox name): tap a point on the stage, the
  /// native pass follows it across the target clip, then attach
  /// an image overlay or a text to ride the path.
  Widget _buildTrackCard() {
    if (_clips.isEmpty) {
      return _colorPanelCard(
        icon: Icons.view_in_ar,
        title: '3D Track',
        children: <Widget>[_fxNote('Import a video first.')],
      );
    }
    final int target = _speedTargetIndex;
    return _colorPanelCard(
      icon: Icons.view_in_ar,
      title: '3D Track · clip ${target + 1} of ${_clips.length}',
      children: <Widget>[
        _fxNote(
          'This tracks a point in 2D: tap a point on the clip '
          'and Vydra follows it frame by frame (a template '
          'match, like LockSteady\'s estimator). Attach an image '
          'overlay or a text and it rides the point. It is not a '
          '3D camera solve.',
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            _panelActionChip(
              _tracking
                  ? 'Tracking…'
                  : _trackTapMode
                      ? 'Now tap the point on the stage'
                      : 'Tap the point on the stage',
              selected: _trackTapMode,
              onTap: _tracking
                  ? null
                  : () {
                      setState(() {
                        _trackTapMode = !_trackTapMode;
                      });
                    },
            ),
          ],
        ),
        if (_tracking) ...<Widget>[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: _trackProgress,
            color: VydraColors.silver,
            backgroundColor: VydraColors.surfaceFrosted,
          ),
          const SizedBox(height: 6),
          _fxNote('Following the point across the clip…'),
        ],
        if (_trackedPoints.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          const Text(
            'Tracked points',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          for (final TrackedPoint tp in _trackedPoints)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          'Point at ${(tp.pointX * 100).round()}%, '
                          '${(tp.pointY * 100).round()}% · '
                          '${tp.path.length} frames',
                          style: const TextStyle(
                            fontSize: 12,
                            color: VydraColors.textPrimary,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _trackedPoints = _trackedPoints
                                .where((TrackedPoint t) => t.id != tp.id)
                                .toList();
                            // Detach anything riding it.
                            _texts = <TextItem>[
                              for (final TextItem t in _texts)
                                t.trackId == tp.id
                                    ? t.copyWith(clearTrack: true)
                                    : t,
                            ];
                            _imageOverlays = <ImageOverlay>[
                              for (final ImageOverlay o in _imageOverlays)
                                o.trackId == tp.id
                                    ? o.copyWith(clearTrack: true)
                                    : o,
                            ];
                          });
                          _persistTrackedPoints();
                          _persistTexts();
                          _persistImageOverlays();
                        },
                        child: const Text('Delete'),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final TextItem t in _texts)
                        _panelActionChip(
                          'Text “${t.text}”',
                          selected: t.trackId == tp.id,
                          onTap: () {
                            _updateText(
                              t.id,
                              (TextItem item) => item.trackId == tp.id
                                  ? item.copyWith(clearTrack: true)
                                  : item.copyWith(trackId: tp.id),
                            );
                          },
                        ),
                      for (int i = 0; i < _imageOverlays.length; i++)
                        _panelActionChip(
                          'Image ${i + 1}',
                          selected: _imageOverlays[i].trackId == tp.id,
                          onTap: () {
                            _updateImageOverlay(
                              _imageOverlays[i].id,
                              (ImageOverlay o) => o.trackId == tp.id
                                  ? o.copyWith(clearTrack: true)
                                  : o.copyWith(trackId: tp.id),
                            );
                          },
                        ),
                    ],
                  ),
                ],
              ),
            ),
        ],
      ],
    );
  }

  /// The Mask Blur panel: shape toggle, strength + feather
  /// sliders, the stage draw-mode toggle, and Clear. The region
  /// itself is set by dragging on the stage in draw mode; the
  /// stage outlines it whenever the Color tab is active, and
  /// the graded still shows the blur.
  Widget _buildMaskCard() {
    final MaskBlurRegion region = _maskBlur ??
        const MaskBlurRegion(
          shape: 'rect',
          x: 0.25,
          y: 0.25,
          w: 0.5,
          h: 0.5,
        );
    void updateRegion(MaskBlurRegion next) {
      setState(() {
        _maskBlur = next;
      });
      _scheduleGradedStill();
    }

    return _colorPanelCard(
      icon: Icons.blur_circular,
      title: 'Mask Blur',
      children: <Widget>[
        if (_maskBlur == null)
          const Text(
            'No region yet — turn on Draw region and drag on the '
            'stage to mark the area to blur. (Entering draw mode '
            'resets the stage zoom to fit, and zoom stays paused '
            'while you draw.)',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        const SizedBox(height: 4),
        // A Wrap, not a Row (panel layout round, 2026-12-05):
        // the four controls — Draw region (whose label grows
        // to "Drawing… tap the stage" while active), Rect,
        // Oval, Clear — summed wider than the panel on real
        // phones and painted the "RIGHT OVERFLOWED" stripe
        // over the Strength row. Wrapping moves the overflow
        // to a second line instead.
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            _panelActionChip(
              _maskDrawMode ? 'Drawing… tap the stage' : 'Draw region',
              selected: _maskDrawMode,
              onTap: () {
                setState(() {
                  _maskDrawMode = !_maskDrawMode;
                  if (_maskDrawMode) {
                    // Drawing works at fit zoom: reset the
                    // stage transform (it stays paused while
                    // draw mode is on).
                    _stageScale = 1.0;
                    _stageOffset = Offset.zero;
                  }
                });
              },
            ),
            _panelActionChip(
              'Rect',
              selected: region.shape == 'rect',
              onTap: () {
                updateRegion(region.copyWith(shape: 'rect'));
                _persistMaskBlur();
              },
            ),
            _panelActionChip(
              'Oval',
              selected: region.shape == 'oval',
              onTap: () {
                updateRegion(region.copyWith(shape: 'oval'));
                _persistMaskBlur();
              },
            ),
            TextButton(
              onPressed: _maskBlur == null
                  ? null
                  : () {
                      setState(() {
                        _maskBlur = null;
                        _maskDrawMode = false;
                      });
                      _persistMaskBlur();
                      _scheduleGradedStill();
                    },
              child: const Text('Clear'),
            ),
          ],
        ),
        _GradeSliderRow(
          label: 'Strength',
          value: region.strength,
          min: 0,
          onChanged: (double v) =>
              updateRegion(region.copyWith(strength: v.round())),
          onChangeEnd: () => _persistMaskBlur(),
          onReset: () {
            updateRegion(region.copyWith(strength: 60));
            _persistMaskBlur();
          },
        ),
        _GradeSliderRow(
          label: 'Feather',
          value: region.feather,
          min: 0,
          onChanged: (double v) =>
              updateRegion(region.copyWith(feather: v.round())),
          onChangeEnd: () => _persistMaskBlur(),
          onReset: () {
            updateRegion(region.copyWith(feather: 30));
            _persistMaskBlur();
          },
        ),
        const SizedBox(height: 6),
        const Text(
          'The grade pass blurs inside the region with a '
          'feathered edge; the preview still shows the same blur.',
          style: TextStyle(
            fontSize: 11,
            color: VydraColors.textTertiary,
          ),
        ),
      ],
    );
  }

  /// The Color Scopes panel: waveform, RGB parade and
  /// histogram of the playhead frame, painted from the native
  /// scopes payload. While a grade applies, the payload is
  /// read from the graded frame (see _refreshScopes) and the
  /// panel says so. Refreshes on scrub (throttled, like the
  /// graded still).
  Widget _buildScopesCard() {
    return _colorPanelCard(
      icon: Icons.show_chart,
      title: 'Color Scopes',
      children: <Widget>[
        // Plain-words explainer first (2026-12-05): scopes
        // are pro instruments and a first-time user cannot
        // tell what they are FOR from the graphs alone.
        const Text(
          'These graphs READ your picture — they don’t edit '
          'it. Top graph: brightness across the frame. Bottom: '
          'red, green and blue levels — if one sits higher, '
          'your picture leans that colour. Grade in Adjust, '
          'then watch these move.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        if (!Platform.isAndroid)
          const Text(
            'Color Scopes are not available in the iOS build yet.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          )
        else if (_scopes == null)
          Row(
            children: <Widget>[
              const Expanded(
                child: Text(
                  'Reading the playhead frame…',
                  style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ),
              _panelActionChip(
                'Refresh',
                selected: false,
                onTap: () {
                  setState(() {
                    _scopesKey = null;
                  });
                  _refreshScopes();
                },
              ),
            ],
          )
        else ...<Widget>[
          const Text(
            'Waveform (luma)',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 104,
            width: double.infinity,
            child: CustomPaint(
              painter: _ScopesPainter(_scopes!, parade: false),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'RGB parade',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 104,
            width: double.infinity,
            child: CustomPaint(
              painter: _ScopesPainter(_scopes!, parade: true),
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'Histogram',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 4),
          SizedBox(
            height: 84,
            width: double.infinity,
            child: CustomPaint(
              painter: _HistogramPainter(_scopes!),
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  _scopesGraded
                      ? 'The frame at the playhead, after the '
                          'grade — as the export will show it. '
                          'Scrub to refresh.'
                      : 'The frame at the playhead, before the '
                          'grade (no grade is applied). Scrub to '
                          'refresh.',
                  style: const TextStyle(
                    fontSize: 11,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ),
              _panelActionChip(
                'Refresh',
                selected: false,
                onTap: () {
                  setState(() {
                    _scopesKey = null;
                  });
                  _refreshScopes();
                },
              ),
            ],
          ),
        ],
      ],
    );
  }

  /// The Motion Blur / LockSteady panel (one builder, [kind]
  /// picks the pass): shutter slider for motion blur, Apply /
  /// Remove for the target clip's pre-render, progress while
  /// rendering, and the honest cost/limits copy.
  Widget _buildPreRenderCard(String kind) {
    final bool isMotion = kind == 'motionBlur';
    final int target = _speedTargetIndex;
    final EditClip clip = _clips[target];
    final bool hasThis = clip.preRenderKind == kind;
    final bool hasOther = clip.hasPreRender && !hasThis;
    return _colorPanelCard(
      icon: isMotion ? Icons.blur_on : Icons.center_focus_strong,
      title: isMotion
          ? 'Motion Blur · clip ${target + 1} of ${_clips.length}'
          : 'LockSteady · clip ${target + 1} of ${_clips.length}',
      children: <Widget>[
        if (isMotion)
          _GradeSliderRow(
            label: 'Shutter',
            value: _motionShutter,
            min: 0,
            onChanged: (double v) {
              setState(() {
                _motionShutter = v.round();
              });
            },
            onChangeEnd: () {},
            onReset: () {
              setState(() {
                _motionShutter = 50;
              });
            },
          ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            _panelActionChip(
              _preRendering
                  ? 'Rendering…'
                  : hasThis
                      ? 'Re-render'
                      : 'Apply',
              selected: hasThis,
              onTap: _preRendering
                  ? null
                  : () => _applyPreRender(kind),
            ),
            const SizedBox(width: 8),
            if (clip.hasPreRender)
              _panelActionChip(
                'Remove',
                selected: false,
                onTap: _preRendering ? null : _removePreRender,
              ),
          ],
        ),
        if (_preRendering) ...<Widget>[
          const SizedBox(height: 10),
          LinearProgressIndicator(
            value: _preRenderProgress,
            color: VydraColors.silver,
            backgroundColor: VydraColors.surfaceFrosted,
          ),
          const SizedBox(height: 6),
          const Text(
            'Rendering a new copy of the clip…',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
        if (hasOther) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            'This clip already carries a '
            '${_preRenderKindName(clip.preRenderKind)} '
            'render — applying this one replaces it.',
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
        if (clip.hasPreRender && clip.preRenderNoAudio) ...<Widget>[
          const SizedBox(height: 8),
          const Text(
            'The rendered copy has no sound — its audio could '
            'not be copied through the render.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          isMotion
              ? 'Renders a new copy of the clip with neighbouring '
                  'frames blended over the shutter window. Longer '
                  'clips take longer — up to 1 minute per clip, '
                  '1080p max. Trimming or reversing the clip '
                  'afterwards removes the render.'
              : 'Renders a new copy of the clip steadied by '
                  'TRANSLATION ONLY — no rotation, scale or '
                  'rolling-shutter correction. Up to 1 minute per '
                  'clip, 1080p max, with a slight crop. Trimming '
                  'or reversing the clip afterwards removes the '
                  'render.',
          style: const TextStyle(
            fontSize: 12,
            color: VydraColors.textTertiary,
          ),
        ),
      ],
    );
  }

  /// The Smart Continuity panel: match every clip toward the
  /// first, list the corrections in plain numbers, clear them.
  Widget _buildContinuityCard() {
    final List<String> lines = _continuitySummary.isNotEmpty
        ? _continuitySummary
        : <String>[
            for (int i = 0; i < _clips.length; i++)
              if (i == 0)
                'Clip 1: reference — unchanged'
              else if (_clips[i].grade != null &&
                  !_clips[i].grade!.isNeutral)
                'Clip ${i + 1}: exposure '
                    '${_clips[i].grade!.exposure >= 0 ? '+' : ''}'
                    '${_clips[i].grade!.exposure} · contrast '
                    '${_clips[i].grade!.contrast >= 0 ? '+' : ''}'
                    '${_clips[i].grade!.contrast} · temperature '
                    '${_clips[i].grade!.temperature >= 0 ? '+' : ''}'
                    '${_clips[i].grade!.temperature} · tint '
                    '${_clips[i].grade!.tint >= 0 ? '+' : ''}'
                    '${_clips[i].grade!.tint}'
              else
                'Clip ${i + 1}: no correction',
          ];
    final bool anyCorrection = _clips.any(
      (EditClip c) => c.grade != null && !c.grade!.isNeutral,
    );
    return _colorPanelCard(
      icon: Icons.compare,
      title: 'Smart Continuity',
      children: <Widget>[
        const Text(
          'Matches every clip toward clip 1 (the reference, '
          'never changed): exposure and colour cast, measured '
          'on each clip\'s middle frame. Corrections ride on '
          'each clip\'s own grade and compose with the project '
          'grade in preview and export.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            _panelActionChip(
              _continuityBusy ? 'Matching…' : 'Match clips',
              selected: false,
              onTap: (_continuityBusy || _clips.length < 2)
                  ? null
                  : _applyContinuity,
            ),
            const SizedBox(width: 8),
            _panelActionChip(
              'Clear matches',
              selected: false,
              onTap: anyCorrection ? _clearContinuity : null,
            ),
          ],
        ),
        if (_continuityBusy) ...<Widget>[
          const SizedBox(height: 10),
          const LinearProgressIndicator(
            color: VydraColors.silver,
            backgroundColor: VydraColors.surfaceFrosted,
          ),
        ],
        const SizedBox(height: 10),
        if (_clips.length < 2)
          const Text(
            'Add at least two clips to the timeline to match them.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          )
        else
          for (final String line in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: 3),
              child: Text(
                line,
                style: const TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ),
      ],
    );
  }

  /// Whether the timeline bar shows: Edit tab, a video project
  /// with an imported clip whose player is initialized.
  bool get _showTimeline =>
      _tab == 0 &&
      !widget.project.isPhoto &&
      _videoReady &&
      !_videoMissing &&
      _controller != null &&
      _durationMs > 0;

  /// The tab set the glass bar shows: the photo workspace's
  /// six tabs for a photo project with a layer document, the
  /// video editor's six otherwise (Phase 6a).
  List<EditorTab> get _activeTabs =>
      (widget.project.isPhoto && _photoDoc != null)
          ? kPhotoTabs
          : kEditorTabs;

  /// True while the photo workspace (layer document) is live.
  bool get _photoMode => widget.project.isPhoto && _photoDoc != null;

  /// Seeks the preview to an EDIT-clock position: the position
  /// maps to (clip, source position) — inside the current clip it
  /// is a plain seek; in another clip it swaps the controller to
  /// that clip, keeping the play state.
  void _seekToEditMs(int editMs) {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (_clips.isEmpty) return;
    final int clamped = editMs.clamp(0, _editDurationMs).toInt();
    final int index = _clipIndexAtEditMs(clamped) ?? 0;
    final EditClip clip = _clips[index];
    // Edit distance into the clip becomes source distance at the
    // clip's rate.
    final double rate = clip.speed > 0 ? clip.speed : 1.0;
    final int sourceMs = clip.startMs +
        ((clamped - _clipStartOffset(index)) * rate).round();
    if (index == _currentClipIndex) {
      // [sourceMs] is on the ORIGINAL clock; the live controller
      // runs on the effective clock (a reversed clip's derived
      // file is 0-based).
      controller.seekTo(
        Duration(milliseconds: clip.toEffectiveMs(sourceMs)),
      );
      _syncOverlayPlayers();
    } else {
      _loadClipAt(
        index,
        sourceMs,
        playAfter: controller.value.isPlaying,
      );
    }
  }

  void _seekToFraction(double fraction) {
    if (_timelinePinching) return;
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (_previewingExport) {
      // The exported file's preview seeks freely on its own clock.
      final int durationMs = controller.value.duration.inMilliseconds;
      if (durationMs <= 0) return;
      final int targetMs =
          (fraction.clamp(0.0, 1.0) * durationMs).round();
      controller.seekTo(Duration(milliseconds: targetMs));
      return;
    }
    if (_editDurationMs <= 0) return;
    _seekToEditMs((fraction.clamp(0.0, 1.0) * _editDurationMs).round());
  }

  /// A1 lane tap (drag start): A1 is the AUDIO lane — the tap
  /// selects the audio SEGMENT under the finger (never a dead
  /// tap, and never the V1 clip: the picture's selection lives
  /// on the V1 lane) and seeks. The action row and the Audio
  /// tab then target that segment's sound.
  void _onA1LaneTap(double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      final int? clipIndex = _clipIndexAtEditMs(editMs);
      if (clipIndex != null) {
        final EditClip clip = _clips[clipIndex];
        final int spanMs = ((editMs - _clipStartOffset(clipIndex)) *
                (clip.speed > 0 ? clip.speed : 1.0))
            .round()
            .clamp(0, clip.durationMs)
            .toInt();
        final List<({int startMs, int endMs, bool muted})> segs =
            clip.resolvedAudioSegs();
        int found = segs.length - 1;
        for (int i = 0; i < segs.length; i++) {
          if (spanMs >= segs[i].startMs && spanMs < segs[i].endMs) {
            found = i;
            break;
          }
        }
        setState(() {
          _a1Sel = (clip: clipIndex, seg: found);
          _selectedClip = null;
          _selectedOverlay = null;
        });
      }
    }
    _seekToFraction(fraction);
  }

  /// A completed TAP on the A1 lane: tapping the already
  /// selected segment again deselects it (the V1 lane's rule);
  /// anything else selects like [_onA1LaneTap].
  void _onA1LaneTapUp(double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      final int? clipIndex = _clipIndexAtEditMs(editMs);
      final ({int clip, int seg})? sel = _validA1Sel;
      if (clipIndex != null && sel != null && sel.clip == clipIndex) {
        final EditClip clip = _clips[clipIndex];
        final int spanMs = ((editMs - _clipStartOffset(clipIndex)) *
                (clip.speed > 0 ? clip.speed : 1.0))
            .round()
            .clamp(0, clip.durationMs)
            .toInt();
        final List<({int startMs, int endMs, bool muted})> segs =
            clip.resolvedAudioSegs();
        if (sel.seg < segs.length &&
            spanMs >= segs[sel.seg].startMs &&
            spanMs < segs[sel.seg].endMs) {
          setState(() {
            _a1Sel = null;
          });
          _seekToFraction(fraction);
          _ensureFractionVisible(fraction);
          return;
        }
      }
    }
    _onA1LaneTap(fraction);
    _ensureFractionVisible(fraction);
  }

  /// The Text lane's tap (VYDRA STUDIO): selects the text
  /// item under the tap on the edit clock (clearing the clip /
  /// overlay / A1 selections, like every other lane's
  /// selection) and seeks — the lanes' shared tap behaviour.
  /// Tapping empty lane space clears the text selection.
  void _onTextLaneTap(double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      TextItem? found;
      for (final TextItem t in _texts) {
        if (editMs >= t.startMs && editMs < t.endMs) {
          found = t;
          break;
        }
      }
      setState(() {
        _selectedTextId = found?.id;
        if (found != null) {
          _selectedClip = null;
          _selectedOverlay = null;
          _a1Sel = null;
        }
      });
    }
    _seekToFraction(fraction);
  }

  /// A completed TAP on the Text lane: tapping the already
  /// selected text again deselects it (the other lanes' rule);
  /// anything else selects like [_onTextLaneTap].
  void _onTextLaneTapUp(double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      for (final TextItem t in _texts) {
        if (editMs >= t.startMs &&
            editMs < t.endMs &&
            t.id == _selectedTextId) {
          setState(() {
            _selectedTextId = null;
          });
          _seekToFraction(fraction);
          _ensureFractionVisible(fraction);
          return;
        }
      }
    }
    _onTextLaneTap(fraction);
    _ensureFractionVisible(fraction);
  }

  /// When the timeline is zoomed and [fraction] sits outside
  /// the visible window, scroll so it lands mid-window. A no-op
  /// at fit zoom — the whole edit is always visible there.
  void _ensureFractionVisible(double fraction) {
    if (_timelinePinching || _timelinePps == null) return;
    if (!_timelineScroll.hasClients || _tlTotalMs <= 0) return;
    final double contentWidth = _tlTotalMs / 1000 * _timelinePps!;
    final double headPx =
        fraction.clamp(0.0, 1.0).toDouble() * contentWidth;
    final double viewL = _timelineScroll.offset;
    final double viewR = viewL + _tlLaneWidth;
    if (headPx >= viewL && headPx <= viewR) return;
    final double target = (headPx - _tlLaneWidth / 2)
        .clamp(0.0, math.max(0.0, contentWidth - _tlLaneWidth))
        .toDouble();
    _timelineScroll.jumpTo(target);
  }

  /// Playback follow: while playing zoomed-in, page the view
  /// so the playhead stays visible (it re-enters at the left
  /// quarter when it runs off an edge).
  void _followPlayhead(
    double fraction,
    double contentWidth,
    double laneWidth,
  ) {
    if (!_timelineScroll.hasClients || _timelinePinching) return;
    final double headPx = fraction * contentWidth;
    final double viewL = _timelineScroll.offset;
    final double viewR = viewL + laneWidth;
    if (headPx >= viewL && headPx <= viewR - 8) return;
    final double target = (headPx - laneWidth * 0.25)
        .clamp(0.0, math.max(0.0, contentWidth - laneWidth))
        .toDouble();
    _timelineScroll.jumpTo(target);
  }

  void _persistTimelineZoom() {
    widget.project.timelineZoom = _timelinePps;
    widget.store.update(widget.project);
  }

  /// Sets the zoom scale (null = fit), keeping [anchorFraction]
  /// of the edit centred in the lane window, and persists it
  /// as the project's view setting.
  void _setTimelinePps(double? pps, {required double anchorFraction}) {
    if (_tlTotalMs <= 0 || _tlLaneWidth <= 0) return;
    final double totalSec = _tlTotalMs / 1000;
    final double fit = _tlLaneWidth / totalSec;
    double? next = pps;
    if (next != null) {
      next = next.clamp(fit, 300.0).toDouble();
      if (next <= fit * 1.001) next = null;
    }
    setState(() {
      _timelinePps = next;
    });
    _persistTimelineZoom();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_timelineScroll.hasClients) return;
      final double contentWidth = totalSec * (next ?? fit);
      final double target =
          (anchorFraction * contentWidth - _tlLaneWidth / 2)
              .clamp(0.0, math.max(0.0, contentWidth - _tlLaneWidth))
              .toDouble();
      _timelineScroll.jumpTo(target);
    });
  }

  void _zoomTimelineBy(double factor) {
    if (_tlTotalMs <= 0 || _tlLaneWidth <= 0) return;
    final double totalSec = _tlTotalMs / 1000;
    final double fit = _tlLaneWidth / totalSec;
    final double current = _timelinePps ?? fit;
    double anchor = 0.5;
    if (_timelineScroll.hasClients) {
      final double contentWidth = totalSec * current;
      if (contentWidth > 0) {
        anchor = ((_timelineScroll.offset + _tlLaneWidth / 2) /
                contentWidth)
            .clamp(0.0, 1.0)
            .toDouble();
      }
    }
    _setTimelinePps(current * factor, anchorFraction: anchor);
  }

  void _resetTimelineZoom() {
    setState(() {
      _timelinePps = null;
    });
    _persistTimelineZoom();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_timelineScroll.hasClients) _timelineScroll.jumpTo(0);
    });
  }

  // Timeline pinch tracking (raw pointers via a Listener — the
  // lanes' own drag recognizers keep owning single-finger
  // seeks; a two-finger pinch zooms around its centroid and
  // pans with it, and lane seeks are suppressed while it lasts
  // via _timelinePinching).
  void _timelinePointerDown(PointerDownEvent e) {
    _timelinePointers[e.pointer] = e.localPosition;
    if (_timelinePointers.length == 2) {
      _timelinePinching = true;
      final List<Offset> pts = _timelinePointers.values.toList();
      _lastPinchDistance = (pts[0] - pts[1]).distance;
      _lastPinchCentroid = (pts[0] + pts[1]) / 2;
    }
  }

  void _timelinePointerMove(PointerMoveEvent e) {
    if (!_timelinePointers.containsKey(e.pointer)) return;
    _timelinePointers[e.pointer] = e.localPosition;
    if (_timelinePointers.length != 2 || !_timelinePinching) return;
    final List<Offset> pts = _timelinePointers.values.toList();
    final double dist = (pts[0] - pts[1]).distance;
    final Offset centroid = (pts[0] + pts[1]) / 2;
    final double? lastDist = _lastPinchDistance;
    final Offset? lastCentroid = _lastPinchCentroid;
    _lastPinchDistance = dist;
    _lastPinchCentroid = centroid;
    if (lastDist == null || lastCentroid == null) return;
    if (_tlTotalMs <= 0 || _tlLaneWidth <= 0) return;
    final double totalSec = _tlTotalMs / 1000;
    final double fit = _tlLaneWidth / totalSec;
    final double current = _timelinePps ?? fit;
    double next = current;
    if (lastDist > 0) {
      next = (current * dist / lastDist).clamp(fit, 300.0).toDouble();
    }
    final double oldContent = totalSec * current;
    final double newContent = totalSec * next;
    final double offset =
        _timelineScroll.hasClients ? _timelineScroll.offset : 0.0;
    final double fraction =
        oldContent > 0 ? (offset + lastCentroid.dx) / oldContent : 0.0;
    final double newOffset = (fraction * newContent - centroid.dx)
        .clamp(0.0, math.max(0.0, newContent - _tlLaneWidth))
        .toDouble();
    setState(() {
      _timelinePps = next <= fit * 1.001 ? null : next;
    });
    if (_timelineScroll.hasClients) {
      _timelineScroll.jumpTo(newOffset);
    }
  }

  void _timelinePointerUp(PointerUpEvent e) =>
      _endTimelinePointer(e.pointer);

  void _timelinePointerCancel(PointerCancelEvent e) =>
      _endTimelinePointer(e.pointer);

  void _endTimelinePointer(int pointer) {
    _timelinePointers.remove(pointer);
    if (_timelinePointers.length < 2 && _timelinePinching) {
      _timelinePinching = false;
      _lastPinchDistance = null;
      _lastPinchCentroid = null;
      _persistTimelineZoom();
    }
  }

  // ---------------------------------------------------------------
  // Stage preview zoom (Phase 5): a preview-only transform over
  // the stage picture. The zoom/pan is driven by RAW pointer
  // events (a Listener), not a scale recognizer: a
  // ScaleGestureRecognizer under the content still joined the
  // gesture arena and claimed one-finger drags that started on
  // overlays (at fit zoom its pan was a no-op, so a text drag
  // felt dead — "stuck on the centre"). With no recognizer of
  // its own, the stage can never out-compete an overlay's drag:
  // pinch (two fingers) zooms anywhere, a one-finger drag pans
  // only while zoomed and only when no overlay has claimed the
  // sequence (_overlayDragActive), and at fit zoom one-finger
  // drags belong to the overlays alone. Because the transform
  // wraps the whole content stack, the framework's hit-test
  // inversion keeps every inner gesture's local coordinates in
  // the content's own space — overlay and mask math is
  // unchanged while zoomed. Export geometry never sees any of
  // this. Double-tap is detected from the same raw events, so
  // the picture's tap-to-play is never delayed by a double-tap
  // recognizer.
  // ---------------------------------------------------------------

  void _stagePointerDown(PointerDownEvent e) {
    _stagePointers[e.pointer] = e.localPosition;
    _lastStageFocal = e.localPosition;
    if (_stagePointers.length == 2) {
      final List<Offset> pts = _stagePointers.values.toList();
      _stagePinchDist = (pts[0] - pts[1]).distance;
    }
    final int now = DateTime.now().millisecondsSinceEpoch;
    if (_stageScale > 1.0 &&
        now - _lastStageTapStamp < 350 &&
        (e.localPosition - _lastStageTapPos).distance < 48) {
      setState(() {
        _stageScale = 1.0;
        _stageOffset = Offset.zero;
      });
      _lastStageTapStamp = 0;
      return;
    }
    _lastStageTapStamp = now;
    _lastStageTapPos = e.localPosition;
  }

  /// Raw-pointer stage gestures (the Listener in
  /// _withStageZoom): pinch zooms anywhere; a one-finger drag
  /// pans ONLY while zoomed in, and only when no overlay has
  /// claimed the drag. At fit zoom a one-finger drag belongs
  /// to the overlays (or the tap-to-play) entirely — there is
  /// no stage recognizer left to steal it.
  void _stagePointerMove(PointerMoveEvent e, Size size) {
    if (_maskDrawMode) return;
    if (!_stagePointers.containsKey(e.pointer)) return;
    _stagePointers[e.pointer] = e.localPosition;
    if (_stagePointers.length >= 2) {
      final List<Offset> pts = _stagePointers.values.toList();
      final double dist = (pts[0] - pts[1]).distance;
      final Offset focal = (pts[0] + pts[1]) / 2;
      if (_stagePinchDist > 0) {
        _applyStageGesture(focal, dist / _stagePinchDist, size);
      }
      _stagePinchDist = dist;
      return;
    }
    // One finger: pan only while zoomed, armed after the pan
    // slop — and never when an overlay's drag owns the
    // sequence (its onPanStart sets _overlayDragActive in the
    // same event batch that crosses the slop; the arming check
    // below runs on the NEXT move, by which time the flag is
    // set, so an overlay drag can never be hijacked).
    if (_stageScale <= 1.01 || _overlayDragActive) return;
    final Offset? lastFocal = _lastStageFocal;
    _lastStageFocal = e.localPosition;
    if (lastFocal == null) return;
    if (!_stagePanArmed) {
      _stagePanTravel += (e.localPosition - lastFocal).distance;
      if (_stagePanTravel > 20) {
        _stagePanArmed = true;
        _lastStageFocal = e.localPosition;
      }
      return;
    }
    _applyStageGesture(e.localPosition, 1.0, size);
  }

  void _stagePointerUp(PointerEvent e) {
    _stagePointers.remove(e.pointer);
    if (_stagePointers.length < 2) _stagePinchDist = 0.0;
    if (_stagePointers.isEmpty) {
      _stagePanArmed = false;
      _stagePanTravel = 0.0;
      _lastStageFocal = null;
    }
  }

  /// Applies one gesture step: [focal] is the gesture's centre
  /// in stage coordinates, [ds] the scale ratio since the last
  /// step (1.0 for a pure pan).
  void _applyStageGesture(Offset focal, double ds, Size size) {
    // Zoom is paused while the mask region is being drawn (the
    // stage was reset to fit when draw mode was entered).
    if (_maskDrawMode) return;
    final Offset? lastFocal = _lastStageFocal;
    _lastStageFocal = focal;
    if (lastFocal == null) return;
    if (ds <= 0) return;
    final Offset center = Offset(size.width / 2, size.height / 2);
    final double newScale =
        (_stageScale * ds).clamp(1.0, 4.0).toDouble();
    // The content point that sat under the previous focal point
    // follows the focal point, rescaled about the stage centre.
    final Offset p =
        (lastFocal - center - _stageOffset) / _stageScale;
    Offset newOffset = focal - center - p * newScale;
    if (newScale <= 1.0) {
      newOffset = Offset.zero;
    } else {
      final double maxX = (newScale - 1) * size.width / 2 + 48;
      final double maxY = (newScale - 1) * size.height / 2 + 48;
      newOffset = Offset(
        newOffset.dx.clamp(-maxX, maxX).toDouble(),
        newOffset.dy.clamp(-maxY, maxY).toDouble(),
      );
    }
    setState(() {
      _stageScale = newScale;
      _stageOffset = newOffset;
    });
  }

  void _resetStageZoom() {
    if (_stageScale == 1.0 && _stageOffset == Offset.zero) return;
    setState(() {
      _stageScale = 1.0;
      _stageOffset = Offset.zero;
    });
  }

  /// Wraps the (video) stage content in the preview zoom.
  /// Photo projects pass through untouched — the photo canvas
  /// gets its own treatment with the photo workspace.
  Widget _withStageZoom(Widget child) {
    if (widget.project.isPhoto) return child;
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size size =
            Size(constraints.maxWidth, constraints.maxHeight);
        final Offset center = Offset(size.width / 2, size.height / 2);
        final Matrix4 transform = Matrix4.identity()
          ..translate(
              center.dx + _stageOffset.dx, center.dy + _stageOffset.dy)
          ..scale(_stageScale)
          ..translate(-center.dx, -center.dy);
        return Listener(
          onPointerDown: _stagePointerDown,
          onPointerMove: (PointerMoveEvent e) =>
              _stagePointerMove(e, size),
          onPointerUp: _stagePointerUp,
          onPointerCancel: _stagePointerUp,
          child: Stack(
            children: <Widget>[
              // No scale recognizer under the content any
              // more: pinch + zoomed pan are driven by the raw
              // Listener above, so an overlay's one-finger drag
              // has NO competitor in the gesture arena and
              // always moves the overlay (the "text stuck at
              // centre" fix). A drag on the bare picture at fit
              // zoom simply does nothing, as before.
              Positioned.fill(
                child: Transform(transform: transform, child: child),
              ),
              if (_stageScale > 1.01)
                Positioned(
                  right: 8,
                  top: 8,
                  child: IgnorePointer(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: VydraColors.glassSurface,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: VydraColors.border),
                      ),
                      child: Text(
                        '${_stageScale.toStringAsFixed(1)}× — '
                        'double-tap to reset',
                        style: const TextStyle(
                          fontSize: 10,
                          color: VydraColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// A tap (or drag start) on the V1 lane: selects the clip under
  /// the finger, then seeks like any other timeline tap. While an
  /// export is previewed it just seeks (the lanes show the file,
  /// not the edit).
  void _onTimelineTap(double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      final int? index = _clipIndexAtEditMs(editMs);
      if (index != _selectedClip || _selectedOverlay != null) {
        setState(() {
          _selectedClip = index;
          _selectedOverlay = null;
          _a1Sel = null;
        });
        if (index != null) {
          _probeSourceDuration(_clips[index].sourcePath);
        }
      }
    }
    _seekToFraction(fraction);
  }

  /// A tap on an extra track's lane: selects the entry under the
  /// finger (empty timeline space on that lane clears the
  /// selection), then seeks like any other timeline tap.
  void _onOverlayLaneTap(bool video, int track, double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      final List<OverlayClip> entries =
          video ? _vTracks[track] : _aTracks[track];
      int? found;
      for (int i = 0; i < entries.length; i++) {
        if (editMs >= entries[i].startOffsetMs &&
            editMs < entries[i].endOffsetMs) {
          found = i;
        }
      }
      setState(() {
        _selectedOverlay = found == null
            ? null
            : (video: video, track: track, index: found);
        if (found != null) _selectedClip = null;
        _a1Sel = null;
      });
    }
    _seekToFraction(fraction);
  }

  /// A completed TAP on the V1 lane — drag starts keep the
  /// select-always behaviour of [_onTimelineTap]; only a tap
  /// toggles: tapping the already-selected clip again deselects
  /// it. With the action row's Cancel button gone, this (and
  /// tapping empty timeline space, which selects nothing) is
  /// how a selection is dismissed. Any other tap selects and
  /// seeks exactly like a drag start.
  void _onTimelineTapUp(double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      final int? index = _clipIndexAtEditMs(editMs);
      if (index != null &&
          index == _selectedClip &&
          _selectedOverlay == null) {
        setState(() {
          _selectedClip = null;
        });
        _seekToFraction(fraction);
        _ensureFractionVisible(fraction);
        return;
      }
    }
    _onTimelineTap(fraction);
    _ensureFractionVisible(fraction);
  }

  /// A completed TAP on an extra track's lane: tapping the
  /// already-selected entry again deselects it; everything else
  /// behaves like [_onOverlayLaneTap] — which already clears
  /// the selection when the tap lands on empty space.
  void _onOverlayLaneTapUp(bool video, int track, double fraction) {
    if (_timelinePinching) return;
    if (!_previewingExport && _editDurationMs > 0) {
      final int editMs =
          (fraction.clamp(0.0, 1.0) * _editDurationMs).round();
      final List<OverlayClip> entries =
          video ? _vTracks[track] : _aTracks[track];
      int? found;
      for (int i = 0; i < entries.length; i++) {
        if (editMs >= entries[i].startOffsetMs &&
            editMs < entries[i].endOffsetMs) {
          found = i;
        }
      }
      final ({bool video, int track, int index})? selection =
          _selectedOverlay;
      if (found != null &&
          selection != null &&
          selection.video == video &&
          selection.track == track &&
          selection.index == found) {
        setState(() {
          _selectedOverlay = null;
        });
        _seekToFraction(fraction);
        _ensureFractionVisible(fraction);
        return;
      }
    }
    _onOverlayLaneTap(video, track, fraction);
    _ensureFractionVisible(fraction);
  }

  /// The timeline's action row, shown while anything is selected
  /// or the edit holds several clips: the selection's description
  /// with the delete (dustbin) button, a per-part speaker toggle
  /// (a V1 clip, or an extra-AUDIO entry — overlay video has no
  /// sound to mute, so it gets none), and the undo/redo pair,
  /// plus Reset whenever anything is cut away. (There is no
  /// Cancel button: tapping the selected clip again — or empty
  /// timeline space — deselects.) The selection may be a V1
  /// clip or an extra-track entry —
  /// the row serves whichever is live.
  /// Zooms the timeline so the given edit-clock span fills
  /// the lane width (the floating bar's Zoom action), then
  /// scrolls the span into view. Never zooms out past fit —
  /// a span as wide as the edit simply returns to Fit.
  void _zoomToSelection(int startMs, int endMs) {
    final int totalMs = _editDurationMs;
    if (totalMs <= 0 || endMs <= startMs || _tlLaneWidth <= 0) return;
    final double fitPps = _tlLaneWidth / (totalMs / 1000);
    final double targetPps =
        (_tlLaneWidth / ((endMs - startMs) / 1000)).clamp(0.0, 300.0);
    setState(() {
      _timelinePps = targetPps <= fitPps * 1.01 ? null : targetPps;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_timelineScroll.hasClients) return;
      final double pps = _timelinePps ?? fitPps;
      final double contentWidth = totalMs / 1000 * pps;
      final double x = startMs / 1000 * pps;
      _timelineScroll.jumpTo(
        (x - 8)
            .clamp(0.0, math.max(0.0, contentWidth - _tlLaneWidth))
            .toDouble(),
      );
    });
  }

  /// One action in the floating clip bar: a compact icon
  /// button; [danger] paints it in the delete red.
  Widget _barAction(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed, {
    bool danger = false,
  }) {
    return IconButton(
      icon: Icon(
        icon,
        size: 18,
        color: danger ? VydraColors.error : VydraColors.textPrimary,
      ),
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
      visualDensity: VisualDensity.compact,
    );
  }

  /// The floating clip bar (VYDRA STUDIO): a glass pill that
  /// floats ON the timeline at the selection (layout rescue:
  /// it no longer takes a row of its own), naming the current
  /// selection and carrying
  /// its contextual actions — Split, Delete (red), Speed,
  /// Reverse, Zoom-to-selection, plus the per-part mute and
  /// Separate-audio actions for sound selections and Edit for
  /// text. It replaces the old flat action row; every action
  /// is the same real handler the row used.
  Widget _buildFloatingClipBar() {
    final int? selected = _validSelectedClip;
    final EditClip? clip = selected != null ? _clips[selected] : null;
    final ({bool video, int track, int index})? overlay = _selectedOverlay;
    final List<OverlayClip>? overlayEntries = (overlay != null &&
            overlay.track >= 0 &&
            overlay.track < (overlay.video ? _vTracks : _aTracks).length)
        ? (overlay.video ? _vTracks[overlay.track] : _aTracks[overlay.track])
        : null;
    final OverlayClip? overlayClip = (overlayEntries != null &&
            overlay!.index >= 0 &&
            overlay.index < overlayEntries.length)
        ? overlayEntries[overlay.index]
        : null;
    final ({int clip, int seg})? a1 = _validA1Sel;
    final ({int startMs, int endMs, bool muted})? a1Seg =
        a1 == null ? null : _clips[a1.clip].resolvedAudioSegs()[a1.seg];
    TextItem? selText;
    if (_selectedTextId != null) {
      for (final TextItem t in _texts) {
        if (t.id == _selectedTextId) {
          selText = t;
          break;
        }
      }
    }
    final String label;
    if (a1 != null && a1Seg != null) {
      label = 'Audio (A1) · part ${a1.seg + 1} of '
          '${_clips[a1.clip].resolvedAudioSegs().length} · '
          '${_formatDuration(Duration(milliseconds: a1Seg.endMs - a1Seg.startMs))}'
          ' of sound';
    } else if (overlayClip != null) {
      final String overlayKind = overlay!.video
          ? 'Overlay (${_videoTrackLabel(overlay.track)})'
          : 'Audio (${_audioTrackLabel(overlay.track)})';
      label = '$overlayKind clip · starts '
          '${_formatDuration(Duration(milliseconds: overlayClip.startOffsetMs))}'
          ' · '
          '${_formatDuration(Duration(milliseconds: overlayClip.durationMs))}'
          ' long';
    } else if (selText != null) {
      label = 'Text · starts '
          '${_formatDuration(Duration(milliseconds: selText.startMs))}'
          ' · '
          '${_formatDuration(Duration(milliseconds: selText.endMs - selText.startMs))}'
          ' long';
    } else if (clip != null) {
      label = 'Clip ${selected! + 1} of ${_clips.length} · '
          '${_formatDuration(Duration(milliseconds: clip.editDurationMs))}'
          ' long';
    } else {
      label = '${_clips.length} clips — tap a clip to select it';
    }
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 2, 4, 2),
      decoration: BoxDecoration(
        gradient: VydraColors.glassSheen,
        color: VydraColors.glassSurface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: VydraColors.border),
        boxShadow: const <BoxShadow>[
          BoxShadow(
            color: Color(0x66000000),
            blurRadius: 10,
            offset: Offset(0, 3),
          ),
        ],
      ),
        child: Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ),
            if (a1 != null && a1Seg != null) ...<Widget>[
              // A1 segment actions: Split cuts the segment at
              // the playhead (the split action routes to the
              // audio-segment split when A1 is selected);
              // Separate lifts this stretch of sound onto an
              // A-track; the speaker toggles THIS segment's
              // mute; the dustbin silences it (the picture
              // keeps playing — see _silenceSelectedAudioSeg).
              _barAction(Icons.content_cut, 'Split at playhead',
                  _splitAtPlayhead),
              _barAction(Icons.call_split, 'Separate audio', _separateAudio),
              _barAction(
                a1Seg.muted ? Icons.volume_off : Icons.volume_up,
                a1Seg.muted ? 'Unmute part' : 'Mute part',
                _toggleSelectedAudioSegMuted,
              ),
              _barAction(
                Icons.zoom_in,
                'Zoom to selection',
                () {
                  final EditClip c = _clips[a1.clip];
                  final double rate = c.speed > 0 ? c.speed : 1.0;
                  _zoomToSelection(
                    _clipStartOffset(a1.clip) +
                        (a1Seg.startMs / rate).round(),
                    _clipStartOffset(a1.clip) +
                        (a1Seg.endMs / rate).round(),
                  );
                },
              ),
              _DeleteIconButton(onPressed: _silenceSelectedAudioSeg),
            ] else if (overlayClip != null) ...<Widget>[
              if (!overlay!.video)
                _barAction(
                  overlayClip.muted ? Icons.volume_off : Icons.volume_up,
                  overlayClip.muted ? 'Unmute part' : 'Mute part',
                  _toggleSelectedOverlayMuted,
                ),
              _barAction(
                Icons.zoom_in,
                'Zoom to selection',
                () => _zoomToSelection(
                  overlayClip.startOffsetMs,
                  overlayClip.startOffsetMs + overlayClip.durationMs,
                ),
              ),
              _DeleteIconButton(onPressed: _deleteSelectedOverlay),
            ] else if (selText != null) ...<Widget>[
              _barAction(Icons.edit, 'Edit text', _toggleTextPanel),
              _barAction(
                Icons.zoom_in,
                'Zoom to selection',
                () => _zoomToSelection(selText!.startMs, selText!.endMs),
              ),
              _DeleteIconButton(onPressed: _deleteSelectedText),
            ] else if (clip != null) ...<Widget>[
              _barAction(Icons.content_cut, 'Split at playhead',
                  _splitAtPlayhead),
              _barAction(Icons.call_split, 'Separate audio', _separateAudio),
              _barAction(Icons.speed, 'Speed', _toggleSpeedPanel),
              if (Platform.isAndroid)
                _barAction(Icons.swap_horiz, 'Reverse', _toggleReverse),
              _barAction(
                clip.muted ? Icons.volume_off : Icons.volume_up,
                clip.muted ? 'Unmute part' : 'Mute part',
                _toggleSelectedClipMuted,
              ),
              _barAction(
                Icons.zoom_in,
                'Zoom to selection',
                () => _zoomToSelection(
                  _clipStartOffset(selected!),
                  _clipStartOffset(selected) + clip.editDurationMs,
                ),
              ),
              _DeleteIconButton(onPressed: _deleteSelectedClip),
            ],
            if (_hasCuts)
              TextButton(
                onPressed: _resetClips,
                child: const Text('Reset'),
              ),
          ],
        ),
    );
  }

  /// Opens a panel on another tab (quick-dock shortcuts):
  /// switch first — [_onTabSelected] applies synchronously —
  /// then run the panel toggle, which the tab's own resolver
  /// picks up.
  void _dockGo(int tab, VoidCallback open) {
    if (_tab != tab) _onTabSelected(tab);
    open();
  }

  /// One quick-dock shortcut: gold line icon over a tiny
  /// label; [pass] appends the Pass diamond.
  Widget _dockItem(
    IconData icon,
    String label,
    VoidCallback onTap, {
    bool pass = false,
  }) {
    return Expanded(
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        borderRadius: BorderRadius.circular(10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(icon, size: 20, color: VydraColors.accent),
            const SizedBox(height: 3),
            Text(
              pass ? '$label 💎' : label,
              maxLines: 2,
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 8,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// One row inside a sub-dock card: slim gold icon, label,
  /// chevron — the row opens the real panel it names.
  Widget _dockRow(
    IconData icon,
    String label,
    VoidCallback onTap, {
    bool pass = false,
  }) {
    return InkWell(
      onTap: () {
        HapticFeedback.selectionClick();
        onTap();
      },
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: <Widget>[
            Icon(icon, size: 13, color: VydraColors.silver),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                pass ? '$label 💎' : label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 10.5,
                  color: VydraColors.textPrimary,
                ),
              ),
            ),
            const Icon(
              Icons.chevron_right,
              size: 14,
              color: VydraColors.textTertiary,
            ),
          ],
        ),
      ),
    );
  }

  /// A categorised sub-dock card in the mockup's style: glass
  /// surface, tiny gold caps header, real shortcuts inside.
  Widget _dockCard(String title, List<Widget> children) {
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 7, 10, 6),
      decoration: BoxDecoration(
        gradient: VydraColors.glassSheen,
        color: VydraColors.glassSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: const TextStyle(
              fontSize: 9,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.6,
              color: VydraColors.accent,
            ),
          ),
          const SizedBox(height: 3),
          ...children,
        ],
      ),
    );
  }

  /// One visual mini-tile in the Adjust card: a small glass
  /// square carrying an iconic glyph (drawn, never fake data)
  /// over its label.
  Widget _dockMiniTile(String label, Widget glyph, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        borderRadius: BorderRadius.circular(10),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              height: 26,
              decoration: BoxDecoration(
                color: VydraColors.surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: VydraColors.border),
              ),
              child: Center(child: glyph),
            ),
            const SizedBox(height: 2),
            Text(
              label,
              style: const TextStyle(
                fontSize: 8.5,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The quick dock (VYDRA STUDIO): a slim shortcut row under
  /// the timeline plus the categorised sub-dock cards. Shown
  /// only in the Edit tab's no-panel state (a panel opening
  /// replaces it, per the panel rules). Layout rescue: the
  /// cards sit in ONE row of three compact cards at a fixed
  /// height the layout budget approved ([cardsHeight] > 0);
  /// on shorter screens the budget passes 0 and the dock is
  /// just the icon row, so the zone can never overflow the
  /// column — every card destination stays reachable through
  /// the tools strip either way. Every shortcut opens the
  /// real panel or runs the real action it names; Pass
  /// features keep their 💎 and their gating inside their
  /// own panels.
  Widget _buildQuickDock({double cardsHeight = 0}) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 3, 16, 3),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _dockItem(Icons.cut, 'Cut', _toggleTrim),
              _dockItem(Icons.content_cut, 'Split', _splitAtPlayhead),
              _dockItem(Icons.speed, 'Speed', _toggleSpeedPanel),
              _dockItem(
                Icons.blur_on,
                'Motion Blur',
                () => _dockGo(1, () => _toggleColorPanel('motion')),
              ),
              _dockItem(
                Icons.gps_fixed,
                'Tracking',
                () => _dockGo(2, () => _toggleFxPanel('track')),
              ),
              _dockItem(
                Icons.graphic_eq,
                'Beat Grid',
                () => _dockGo(3, () => _toggleAudioPanel('grid')),
              ),
              _dockItem(
                Icons.show_chart,
                'Envelope',
                () => _dockGo(3, () => _toggleAudioPanel('envelope')),
                pass: true,
              ),
              _dockItem(
                Icons.volume_up,
                'Sound',
                () => _dockGo(3, () => _toggleAudioPanel('tools')),
              ),
            ],
          ),
          if (cardsHeight > 0) ...<Widget>[
            const SizedBox(height: 5),
            // The three sub-dock cards in ONE row (the
            // mockup's arrangement), at a fixed compact
            // height the layout budget approved — the zone
            // never grows the column; on shorter screens the
            // budget collapses the dock to the icon row
            // above and every card destination stays one
            // tap away through the tools strip.
            SizedBox(
              height: cardsHeight,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: _dockCard(
                      'ADJUST',
                      <Widget>[
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            _dockMiniTile(
                              'Curves',
                              CustomPaint(
                                size: const Size(26, 17),
                                painter: _MiniCurvePainter(),
                              ),
                              () => _dockGo(
                                  1, () => _openGradePanelAt('tools')),
                            ),
                            const SizedBox(width: 6),
                            _dockMiniTile(
                              'Scopes',
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment:
                                    CrossAxisAlignment.end,
                                children: <Widget>[
                                  for (final double h in <double>[
                                    5,
                                    10,
                                    7,
                                    13,
                                    9
                                  ])
                                    Container(
                                      width: 3,
                                      height: h,
                                      margin: const EdgeInsets.symmetric(
                                          horizontal: 1),
                                      color: VydraColors.accent,
                                    ),
                                ],
                              ),
                              () => _dockGo(
                                  1, () => _toggleColorPanel('scopes')),
                            ),
                            const SizedBox(width: 6),
                            _dockMiniTile(
                              'HSL',
                              Container(
                                width: 26,
                                height: 11,
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(3),
                                  gradient: const LinearGradient(
                                    colors: <Color>[
                                      Color(0xFFE74C3C),
                                      Color(0xFFF1C40F),
                                      Color(0xFF2ECC71),
                                      Color(0xFF3498DB),
                                      Color(0xFF9B59B6),
                                    ],
                                  ),
                                ),
                              ),
                              () => _dockGo(
                                  1, () => _openGradePanelAt('tools')),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        _dockRow(
                          Icons.tune,
                          'Grade tools',
                          () => _dockGo(1, () => _openGradePanelAt('tools')),
                        ),
                        _dockRow(
                          Icons.blur_circular,
                          'Mask blur',
                          () => _dockGo(1, () => _toggleColorPanel('mask')),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _dockCard(
                      'FX & BEAT',
                      <Widget>[
                        _dockRow(
                          Icons.auto_fix_high,
                          'FX overlays',
                          () => _dockGo(2, () => _toggleFxPanel('overlays')),
                        ),
                        _dockRow(
                          Icons.view_in_ar,
                          '3D Track',
                          () => _dockGo(2, () => _toggleFxPanel('track')),
                        ),
                        _dockRow(
                          Icons.music_note,
                          'Beat Pump',
                          () => _dockGo(3, () => _toggleAudioPanel('pump')),
                          pass: true,
                        ),
                        _dockRow(
                          Icons.album,
                          'DJ Blend',
                          () => _dockGo(3, () => _toggleAudioPanel('blend')),
                          pass: true,
                        ),
                        _dockRow(
                          Icons.record_voice_over,
                          'Voice Enhance',
                          () => _dockGo(3, () => _toggleAudioPanel('voice')),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: _dockCard(
                      'AI SESSION',
                      <Widget>[
                        _dockRow(
                          Icons.chat_bubble_outline,
                          'Describe your edit',
                          () => _dockGo(4, () => _toggleAiPanel('session')),
                          pass: true,
                        ),
                        _dockRow(
                          Icons.copy_all_outlined,
                          'Match This Edit',
                          () => _dockGo(4, () => _toggleAiPanel('match')),
                          pass: true,
                        ),
                        _dockRow(
                          Icons.key,
                          'Connect API key',
                          () => _dockGo(4, () => _toggleAiPanel('connect')),
                        ),
                        _dockRow(
                          Icons.image_search,
                          'Best Thumbnail',
                          () => _dockGo(4, () => _toggleAiPanel('thumb')),
                        ),
                        _dockRow(
                          Icons.brush,
                          'Brush Tracker',
                          () => _onTabSelected(4),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
  /// Seeks to the previous / next clip boundary on the edit
  /// clock (the transport's skip buttons). Boundaries are the
  /// clip start offsets plus 0 and the total duration; a small
  /// dead zone keeps "previous" from sticking on the boundary
  /// the playhead just crossed.
  void _seekToBoundary(bool next, int positionMs) {
    if (_clips.isEmpty) return;
    final List<int> bounds = <int>[
      0,
      for (int i = 0; i < _clips.length; i++) _clipStartOffset(i),
      _editDurationMs,
    ]..sort();
    int? target;
    if (next) {
      for (final int b in bounds) {
        if (b > positionMs + 30) {
          target = b;
          break;
        }
      }
      target ??= _editDurationMs;
    } else {
      for (final int b in bounds.reversed) {
        if (b < positionMs - 300) {
          target = b;
          break;
        }
      }
      if (target == null) {
        // Within the first 300 ms of a clip: its own start.
        for (final int b in bounds.reversed) {
          if (b <= positionMs) {
            target = b;
            break;
          }
        }
      }
      target ??= 0;
    }
    _seekToEditMs(target);
  }

  /// One aspect chip in the transport (9:16 / 16:9 / 1:1),
  /// wired to the project's export preset — the same value
  /// the Export card's preset picker writes. Tapping the
  /// active chip returns the preset to Source.
  Widget _aspectChip(String id, String label) {
    final bool active = widget.project.exportPreset == id;
    return GestureDetector(
      onTap: () {
        HapticFeedback.selectionClick();
        setState(() {
          widget.project.exportPreset = active ? 'source' : id;
        });
        widget.store.update(widget.project);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        decoration: BoxDecoration(
          gradient: active ? VydraColors.silverGradient : null,
          color: active ? null : VydraColors.glassSurface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? Colors.transparent : VydraColors.border,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w700,
            color: active ? const Color(0xFF1A1409) : VydraColors.textSecondary,
          ),
        ),
      ),
    );
  }

  /// The VYDRA STUDIO transport (design phase; layout rescue
  /// revision): ONE slim gold row docked in the timeline
  /// block — play, previous / next clip boundary, the rotary
  /// SPEED dial inline (0.25x – 4x, drag vertically,
  /// double-tap resets to 1x; it sets the selected / current
  /// clip's speed through the same [_applySpeed] the Speed
  /// panel uses), and THE undo/redo pair at right (its one
  /// home). The Phase 1 two-row split (a second row for the
  /// dial + aspect chips) cost the stage ~40px, so the
  /// timeline zoom group and the aspect chips moved to the
  /// timeline's bottom control row. No seek slider — the
  /// lanes seek, tapping the stage toggles play, and the
  /// timecode lives in the stage info row under the preview.
  Widget _buildTransportHeader() {
    final VideoPlayerController controller = _controller!;
    return ValueListenableBuilder<VideoPlayerValue>(
      valueListenable: controller,
      builder: (
        BuildContext context,
        VideoPlayerValue value,
        Widget? child,
      ) {
        final bool editClock = !_previewingExport && _clips.isNotEmpty;
        final int positionMs = editClock
            ? _editPositionMs(value.position.inMilliseconds)
            : value.position.inMilliseconds;
        final int speedTarget = _speedTargetIndex;
        final double dialSpeed =
            speedTarget >= 0 && speedTarget < _clips.length
                ? _clips[speedTarget].speed
                : 1.0;
        return SizedBox(
          height: 46,
          child: Row(
            children: <Widget>[
              IconButton(
                icon: Icon(
                  value.isPlaying ? Icons.pause : Icons.play_arrow,
                  size: 20,
                  color: VydraColors.accent,
                ),
                tooltip: value.isPlaying ? 'Pause' : 'Play',
                onPressed: _togglePlay,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(
                  minWidth: 36,
                  minHeight: 36,
                ),
                visualDensity: VisualDensity.compact,
              ),
              _HistoryButton(
                icon: Icons.skip_previous,
                tooltip: 'Previous clip',
                onPressed: editClock
                    ? () => _seekToBoundary(false, positionMs)
                    : null,
              ),
              const SizedBox(width: 2),
              _HistoryButton(
                icon: Icons.skip_next,
                tooltip: 'Next clip',
                onPressed: editClock
                    ? () => _seekToBoundary(true, positionMs)
                    : null,
              ),
              const SizedBox(width: 8),
              _SpeedDial(
                speed: dialSpeed,
                enabled: _clips.isNotEmpty && !_previewingExport,
                onApply: _applySpeed,
              ),
              const Spacer(),
              // THE undo/redo pair — its one home (Premium
              // Feel dedupe): always visible here in the
              // transport header, so it also serves right
              // after a delete, when the selection row may
              // have closed.
              _HistoryButton(
                icon: Icons.undo,
                tooltip: 'Undo',
                onPressed: _undoStack.isEmpty ? null : _undo,
              ),
              const SizedBox(width: 4),
              _HistoryButton(
                icon: Icons.redo,
                tooltip: 'Redo',
                onPressed: _redoStack.isEmpty ? null : _redo,
              ),
            ],
          ),
        );
      },
    );
  }

  /// The + Track menu: add the NEXT extra video track (V2, then
  /// V3, …) or audio track (A2, then A3, …) — tracks are
  /// repeatable up to [_maxExtraVideoTracks] /
  /// [_maxExtraAudioTracks] of each kind, and a row at its cap
  /// says so instead of silently doing nothing. Tracks are
  /// filled from the Import chooser once they exist; an EMPTY
  /// extra track is removed by long-pressing its lane header.
  Future<void> _openAddTrackMenu() async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: VydraColors.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(VydraRadii.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        void choose(bool video) {
          Navigator.of(sheetContext).pop();
          _addTrack(video: video);
        }

        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: VydraColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Add track',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                _SettingsRow(
                  icon: Icons.layers_outlined,
                  label: _vTracks.length >= _maxExtraVideoTracks
                      ? 'Video tracks full — max '
                          '$_maxExtraVideoTracks extra'
                      : 'Add video track '
                          '(${_videoTrackLabel(_vTracks.length)})',
                  onTap: () => choose(true),
                ),
                _SettingsRow(
                  icon: Icons.audiotrack,
                  label: _aTracks.length >= _maxExtraAudioTracks
                      ? 'Audio tracks full — max '
                          '$_maxExtraAudioTracks extra'
                      : 'Add audio track '
                          '(${_audioTrackLabel(_aTracks.length)})',
                  onTap: () => choose(false),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Long-press an extra track\'s lane label to '
                  'remove the track while it is empty.',
                  style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Adds the next extra track of the kind (with its preview
  /// player), or explains the cap when the kind is full.
  void _addTrack({required bool video}) {
    if (video && _vTracks.length >= _maxExtraVideoTracks) {
      _showSnack(
        context,
        'Already at the max of $_maxExtraVideoTracks extra '
        'video tracks',
      );
      return;
    }
    if (!video && _aTracks.length >= _maxExtraAudioTracks) {
      _showSnack(
        context,
        'Already at the max of $_maxExtraAudioTracks extra '
        'audio tracks',
      );
      return;
    }
    final String label = video
        ? _videoTrackLabel(_vTracks.length)
        : _audioTrackLabel(_aTracks.length);
    setState(() {
      if (video) {
        _vTracks = <List<OverlayClip>>[
          ..._vTracks,
          <OverlayClip>[],
        ];
        _vPlayers = <_TrackPlayer>[..._vPlayers, _TrackPlayer()];
      } else {
        _aTracks = <List<OverlayClip>>[
          ..._aTracks,
          <OverlayClip>[],
        ];
        // A new track starts live; the mute list grows with it
        // (rebuilt fitted to the new track count — the new last
        // entry reads as live).
        _aTrackMuted = <bool>[
          for (int i = 0; i < _aTracks.length; i++) _aTrackMutedAt(i),
        ];
        _aPlayers = <_TrackPlayer>[..._aPlayers, _TrackPlayer()];
      }
    });
    _persistOverlays();
    _showSnack(
      context,
      video
          ? '$label track added — Import can now add overlay clips'
          : '$label track added — Import can now add audio clips',
    );
  }

  /// Removes ONE extra track (video track [track], or audio
  /// track [track]) — only while it holds no clips; a track with
  /// clips keeps them until they are deleted one by one from the
  /// lane. Tracks above the removed one shift down a number, and
  /// the selection follows its own track.
  void _removeTrack({required bool video, required int track}) {
    final List<List<OverlayClip>> tracks =
        video ? _vTracks : _aTracks;
    final String label =
        video ? _videoTrackLabel(track) : _audioTrackLabel(track);
    if (tracks[track].isNotEmpty) {
      _showSnack(
        context,
        'Delete its clips first — tap a clip on the lane, then '
        'the dustbin button',
      );
      return;
    }
    final _TrackPlayer player =
        (video ? _vPlayers : _aPlayers)[track];
    player.controller?.dispose();
    setState(() {
      if (video) {
        _vTracks = <List<OverlayClip>>[
          ..._vTracks.sublist(0, track),
          ..._vTracks.sublist(track + 1),
        ];
        _vPlayers = <_TrackPlayer>[
          ..._vPlayers.sublist(0, track),
          ..._vPlayers.sublist(track + 1),
        ];
      } else {
        _aTracks = <List<OverlayClip>>[
          ..._aTracks.sublist(0, track),
          ..._aTracks.sublist(track + 1),
        ];
        // The removed track's mute flag goes with it; the
        // tracks above it keep theirs (they shift down a
        // number, flags and all).
        _aTrackMuted = <bool>[
          for (int i = 0; i < _aTrackMuted.length; i++)
            if (i != track) _aTrackMuted[i],
        ];
        _aPlayers = <_TrackPlayer>[
          ..._aPlayers.sublist(0, track),
          ..._aPlayers.sublist(track + 1),
        ];
      }
      final ({bool video, int track, int index})? selection =
          _selectedOverlay;
      if (selection != null && selection.video == video) {
        if (selection.track == track) {
          _selectedOverlay = null;
        } else if (selection.track > track) {
          _selectedOverlay = (
            video: selection.video,
            track: selection.track - 1,
            index: selection.index,
          );
        }
      }
    });
    _persistOverlays();
    _showSnack(context, '$label track removed');
  }

  /// The multi-track timeline, pinned under the preview just
  /// above the tools strip: Premiere-style lanes on one shared
  /// EDIT-clock scale (the clips back to back), with ONE playhead
  /// spanning every lane (knob on top, line through all lanes).
  /// Lane stacking is Premiere's: extra video tracks above V1
  /// (the highest-numbered on top, V2 just above V1), extra
  /// audio tracks below A1 (A2, A3, … in order); the extra lanes
  /// appear once their track is added from the + chip at the
  /// bottom of the lane-header column (see [_addTrackChip]) —
  /// the chip itself never disappears, because tracks are
  /// repeatable.
  ///   V2… — overlay clips as blocks at their edit positions.
  ///        Tap selects the entry under the finger (and seeks);
  ///        drag seeks.
  ///   V1 — the video lane: one block per clip, width ∝ its
  ///        duration, a divider at every join, the selected clip
  ///        outlined. The rounded arrow at its top-left corner
  ///        opens the frame-by-frame filmstrip (see
  ///        _buildVideoTrack): extracted frames tiled across each
  ///        block, metallic black-and-white unless the project
  ///        chose colour. Tap selects; drag seeks.
  ///   A1 — the V1 clips' own audio, linked to V1: same block
  ///        joins, drawn as a waveform (see _buildAudioTrack's
  ///        honesty note). Tap/drag seeks; selection lives on
  ///        the clip lanes.
  ///   A2… — extra-audio clips as blocks at their edit
  ///        positions; selection works like the video tracks'.
  /// While an export is being previewed the lanes show the
  /// exported file instead: V1/A1 span its full range and the
  /// extra lanes hide (the file has no tracks to show). The live
  /// position readout lives in the transport header at the top of
  /// this block, so the lanes carry only the static end labels.
  /// Lanes are assembled from a small spec list so future lanes
  /// slot in as extra rows.
  Widget _buildTimeline({bool slim = false, bool mini = false}) {
    final VideoPlayerController controller = _controller!;
    final int totalMs =
        _previewingExport ? _durationMs : _editDurationMs;
    final int? selectedClip =
        !_previewingExport ? _validSelectedClip : null;
    final ({bool video, int track, int index})? selectedOverlay =
        !_previewingExport ? _selectedOverlay : null;
    const double headerWidth = 30;
    const double headerGap = 6;
    // Lane heights by budget tier (layout rescue): the rack
    // slims on short screens, and a scale guard caps the
    // lanes' total height, so no combination of screen size
    // and track count can push the stage off screen or
    // overflow the column — extra tracks shrink the lanes
    // a little instead of eating the preview.
    final double gapH = (mini || slim) ? 3 : 4;
    double v1Height = (_filmstripOpen && !_previewingExport)
        ? (mini ? 40 : (slim ? 44 : _filmstripLaneHeight))
        : (mini ? 32 : 34);
    double textHeight = mini ? 24 : (slim ? 27 : 30);
    double laneHeight = mini ? 30 : (slim ? 32 : 34);
    {
      double heightsSum = v1Height +
          laneHeight *
              (1 +
                  (_previewingExport
                      ? 0
                      : _vTracks.length + _aTracks.length));
      if (!_previewingExport) heightsSum += textHeight;
      final int laneCount = 2 +
          (_previewingExport
              ? 0
              : 1 + _vTracks.length + _aTracks.length);
      final double natural = heightsSum + gapH * (laneCount - 1);
      final double allowance =
          MediaQuery.sizeOf(context).longestSide * 0.40;
      if (natural > allowance && natural > 0) {
        final double s = allowance / natural;
        v1Height = math.max(16, v1Height * s);
        textHeight = math.max(16, textHeight * s);
        laneHeight = math.max(16, laneHeight * s);
      }
    }
    final bool showBar = !_previewingExport &&
        (selectedClip != null ||
            selectedOverlay != null ||
            _validA1Sel != null ||
            _selectedTextId != null ||
            _partsMode);

    return Padding(
      padding: EdgeInsets.fromLTRB(16, mini ? 5 : 7, 16, 5),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildTransportHeader(),
          const SizedBox(height: 2),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double laneWidth =
                  constraints.maxWidth - headerWidth - headerGap;
              // Timeline zoom (Phase 5): the lanes render at
              // [contentWidth] — the fit width at the fit scale,
              // wider when zoomed in — inside a horizontal scroll
              // view. Every lane builder and every tap fraction
              // uses contentWidth, so one scale drives clip
              // widths, the playhead, the filmstrip density and
              // the seek/split math alike.
              final double totalSec = totalMs / 1000;
              final double fitPps =
                  totalSec > 0 ? laneWidth / totalSec : 120;
              final double pps = (_timelinePps ?? fitPps)
                  .clamp(fitPps, 300.0)
                  .toDouble();
              final double contentWidth =
                  math.max(laneWidth, totalSec * pps);
              _tlLaneWidth = laneWidth;
              _tlTotalMs = totalMs;
              final bool audioMuted =
                  !_previewingExport && widget.project.muted;
              // One spec per lane, top to bottom: the extra
              // video tracks highest-numbered first (so V2 sits
              // just above V1), then V1 and A1, then the extra
              // audio tracks in order. Each spec carries its own
              // height (V1 grows in filmstrip mode), tap handler
              // (select on the clip lanes, seek-only on A1) and
              // long-press (extra tracks remove themselves). The
              // AUDIO lanes (A1 and the extra A-tracks) are mute
              // lanes: their header chip carries the speaker
              // glyph and tapping it toggles that lane's own
              // mute — the video lanes have no sound of their
              // own to mute.
              final List<_LaneSpec> lanes = <_LaneSpec>[];
              if (!_previewingExport) {
                for (int t = _vTracks.length - 1; t >= 0; t--) {
                  lanes.add((
                    label: _videoTrackLabel(t),
                    height: laneHeight,
                    muted: false,
                    muteControl: false,
                    track: _buildOverlayTrack(
                      contentWidth,
                      totalMs,
                      _vTracks[t],
                      height: laneHeight,
                      selectedIndex: (selectedOverlay != null &&
                              selectedOverlay.video &&
                              selectedOverlay.track == t)
                          ? selectedOverlay.index
                          : null,
                    ),
                    onTap: (double fraction) =>
                        _onOverlayLaneTap(true, t, fraction),
                    onTapUp: (double fraction) =>
                        _onOverlayLaneTapUp(true, t, fraction),
                    onLongPress: () =>
                        _removeTrack(video: true, track: t),
                    onHeaderTap: null,
                  ));
                }
              }
              lanes.add((
                label: 'V1',
                height: v1Height,
                muted: false,
                muteControl: false,
                track: _buildVideoTrack(
                  contentWidth,
                  totalMs,
                  laneHeight: v1Height,
                ),
                onTap: _onTimelineTap,
                onTapUp: _onTimelineTapUp,
                onLongPress: null,
                onHeaderTap: null,
              ));
              if (!_previewingExport)
                lanes.add((
                  label: 'Text',
                  height: textHeight,
                  muted: false,
                  muteControl: false,
                  track: _buildTextTrack(
                    contentWidth,
                    totalMs,
                    height: textHeight,
                  ),
                  onTap: _onTextLaneTap,
                  onTapUp: _onTextLaneTapUp,
                  onLongPress: null,
                  onHeaderTap: null,
                ));
              lanes.add((
                label: 'A1',
                height: laneHeight,
                muted: audioMuted,
                muteControl: true,
                track: _buildAudioTrack(
                  contentWidth,
                  totalMs,
                  height: laneHeight,
                  muted: audioMuted,
                ),
                onTap: _onA1LaneTap,
                onTapUp: _onA1LaneTapUp,
                onLongPress: null,
                onHeaderTap: _toggleMute,
              ));
              if (!_previewingExport) {
                for (int t = 0; t < _aTracks.length; t++) {
                  lanes.add((
                    label: _audioTrackLabel(t),
                    height: laneHeight,
                    muted: _aTrackMutedAt(t),
                    muteControl: true,
                    track: _buildOverlayTrack(
                      contentWidth,
                      totalMs,
                      _aTracks[t],
                      height: laneHeight,
                      video: false,
                      muted: _aTrackMutedAt(t),
                      selectedIndex: (selectedOverlay != null &&
                              !selectedOverlay.video &&
                              selectedOverlay.track == t)
                          ? selectedOverlay.index
                          : null,
                    ),
                    onTap: (double fraction) =>
                        _onOverlayLaneTap(false, t, fraction),
                    onTapUp: (double fraction) =>
                        _onOverlayLaneTapUp(false, t, fraction),
                    onLongPress: () =>
                        _removeTrack(video: false, track: t),
                    onHeaderTap: () => _toggleTrackMute(t),
                  ));
                }
              }
              return Stack(
                children: <Widget>[
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      // The fixed header column: one chip per
                      // lane, aligned with the scrolled lanes
                      // beside it (same heights, same gaps).
                      Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          for (int i = 0; i < lanes.length; i++)
                            ...<Widget>[
                              if (i > 0) SizedBox(height: gapH),
                              _laneHeader(
                                lanes[i].label,
                                lanes[i].height,
                                muted: lanes[i].muted,
                                muteControl: lanes[i].muteControl,
                                onTap: lanes[i].onHeaderTap,
                                onLongPress: lanes[i].onLongPress,
                              ),
                            ],
                        ],
                      ),
                      const SizedBox(width: headerGap),
                      // The lanes at [contentWidth] inside a
                      // horizontal scroll view. Scrolling is
                      // programmatic only (pinch pan, playback
                      // follow, tap-to-seek snap): the lanes'
                      // own drag recognizers keep owning
                      // horizontal drags for seeking, exactly as
                      // before zoom existed. A raw-pointer
                      // Listener rides on top for the pinch —
                      // it never joins the gesture arena, so
                      // single-finger seeks are untouched.
                      Expanded(
                        child: Listener(
                          onPointerDown: _timelinePointerDown,
                          onPointerMove: _timelinePointerMove,
                          onPointerUp: _timelinePointerUp,
                          onPointerCancel: _timelinePointerCancel,
                          child: SingleChildScrollView(
                            controller: _timelineScroll,
                            scrollDirection: Axis.horizontal,
                            physics:
                                const NeverScrollableScrollPhysics(),
                            child: SizedBox(
                              width: contentWidth,
                              child: Stack(
                                children: <Widget>[
                                  Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.stretch,
                                    children: <Widget>[
                                      for (int i = 0;
                                          i < lanes.length;
                                          i++) ...<Widget>[
                                        if (i > 0)
                                          SizedBox(height: gapH),
                                        SizedBox(
                                          height: lanes[i].height,
                                          child: GestureDetector(
                                            behavior:
                                                HitTestBehavior.opaque,
                                            onTapUp: (TapUpDetails
                                                    details) =>
                                                lanes[i].onTapUp(
                                                  details.localPosition
                                                          .dx /
                                                      contentWidth,
                                                ),
                                            onHorizontalDragStart:
                                                (DragStartDetails
                                                        details) =>
                                                    lanes[i].onTap(
                                                      details.localPosition
                                                              .dx /
                                                          contentWidth,
                                                    ),
                                            onHorizontalDragUpdate:
                                                (DragUpdateDetails
                                                        details) =>
                                                    _seekToFraction(
                                                      details.localPosition
                                                              .dx /
                                                          contentWidth,
                                                    ),
                                            child: lanes[i].track,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                  // The single shared playhead over
                                  // all lanes — inside the scrolled
                                  // content now, so it travels with
                                  // the clips. IgnorePointer: the
                                  // lanes below own the gestures.
                                  // Its position is read on the same
                                  // clock the lanes are drawn on.
                                  Positioned(
                                    left: 0,
                                    right: 0,
                                    top: 0,
                                    bottom: 0,
                                    child: IgnorePointer(
                                      child: ValueListenableBuilder<
                                          VideoPlayerValue>(
                                        valueListenable: controller,
                                        builder: (
                                          BuildContext context,
                                          VideoPlayerValue value,
                                          Widget? child,
                                        ) {
                                          final double playFraction;
                                          if (_previewingExport) {
                                            final int durMs = value
                                                .duration
                                                .inMilliseconds;
                                            playFraction = durMs > 0
                                                ? (value.position
                                                            .inMilliseconds /
                                                        durMs)
                                                    .clamp(0.0, 1.0)
                                                    .toDouble()
                                                : 0.0;
                                          } else if (totalMs > 0) {
                                            playFraction =
                                                (_editPositionMs(
                                                      value.position
                                                          .inMilliseconds,
                                                    ) /
                                                    totalMs)
                                                    .clamp(0.0, 1.0)
                                                    .toDouble();
                                          } else {
                                            playFraction = 0.0;
                                          }
                                          if (value.isPlaying &&
                                              _timelinePps != null) {
                                            WidgetsBinding.instance
                                                .addPostFrameCallback(
                                              (_) => _followPlayhead(
                                                playFraction,
                                                contentWidth,
                                                laneWidth,
                                              ),
                                            );
                                          }
                                          final double headX =
                                              (playFraction *
                                                      contentWidth)
                                                  .clamp(
                                                    6.0,
                                                    contentWidth - 6.0,
                                                  )
                                                  .toDouble();
                                          final int chipMs =
                                              _previewingExport
                                                  ? value.position
                                                      .inMilliseconds
                                                  : _editPositionMs(
                                                      value.position
                                                          .inMilliseconds,
                                                    );
                                          return Stack(
                                            children: <Widget>[
                                              Positioned(
                                                left: headX - 6,
                                                top: 0,
                                                bottom: 0,
                                                width: 12,
                                                child: Column(
                                                  children: <Widget>[
                                                    // The diamond
                                                    // handle (Premium
                                                    // Feel round): the
                                                    // playhead wears the
                                                    // accent metal with
                                                    // a shaped grip.
                                                    Transform.rotate(
                                                      angle: math.pi / 4,
                                                      child: Container(
                                                        width: 9,
                                                        height: 9,
                                                        decoration:
                                                            BoxDecoration(
                                                          color: VydraColors
                                                              .silver,
                                                          border: Border.all(
                                                            color: const Color(
                                                              0xFF09090B,
                                                            ),
                                                            width: 1,
                                                          ),
                                                          borderRadius:
                                                              BorderRadius
                                                                  .circular(
                                                                    2,
                                                                  ),
                                                        ),
                                                      ),
                                                    ),
                                                    Expanded(
                                                      child: Center(
                                                        child: Container(
                                                          width: 2,
                                                          color:
                                                              VydraColors
                                                                  .silver,
                                                        ),
                                                      ),
                                                    ),
                                                  ],
                                                ),
                                              ),
                                              // The playhead's timecode
                                              // chip (display only —
                                              // the transport header
                                              // keeps the full pair).
                                              Positioned(
                                                left: (headX - 23)
                                                    .clamp(
                                                      0.0,
                                                      contentWidth - 46,
                                                    )
                                                    .toDouble(),
                                                top: 13,
                                                width: 46,
                                                child: Center(
                                                  child: Container(
                                                    padding: const EdgeInsets
                                                        .symmetric(
                                                      horizontal: 6,
                                                      vertical: 2,
                                                    ),
                                                    decoration: BoxDecoration(
                                                      color: const Color(
                                                        0xB809090B,
                                                      ),
                                                      borderRadius:
                                                          BorderRadius
                                                              .circular(999),
                                                      border: Border.all(
                                                        color: VydraColors
                                                            .border,
                                                      ),
                                                    ),
                                                    child: Text(
                                                      _formatDuration(
                                                        Duration(
                                                          milliseconds:
                                                              chipMs,
                                                        ),
                                                      ),
                                                      style: const TextStyle(
                                                        fontSize: 8.5,
                                                        fontWeight:
                                                            FontWeight.w600,
                                                        color: VydraColors
                                                            .silver,
                                                        fontFeatures: <FontFeature>[
                                                          FontFeature
                                                              .tabularFigures(),
                                                        ],
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                            ],
                                          );
                                        },
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              // The floating clip bar (layout rescue): the
              // mockup floats it ON the timeline at the
              // selection instead of giving it a row of its
              // own — the reclaimed row height goes to the
              // stage. It overlays the lanes' top, aligned to
              // the selected span's visible centre; deselect
              // (or an export preview) dismisses it.
              if (showBar)
                Positioned(
                  top: 0,
                  left: headerWidth + headerGap,
                  right: 0,
                  child: Align(
                    alignment: Alignment(
                      _barAlignX(contentWidth, laneWidth, totalMs),
                      -1,
                    ),
                    child: _buildFloatingClipBar(),
                  ),
                ),
            ],
          );
            },
          ),
          const SizedBox(height: 4),
          // The bottom control row (layout rescue): the +
          // Track chip (it never disappears — tracks are
          // repeatable), the ruler's end labels, the timeline
          // zoom group and the aspect chips — the two groups
          // the one-row transport no longer had room for.
          SizedBox(
            height: mini ? 26 : 28,
            child: Row(
              children: <Widget>[
                _addTrackChip(),
                const SizedBox(width: headerGap),
                const Text(
                  '0:00',
                  style: TextStyle(
                    fontSize: 10,
                    color: VydraColors.textTertiary,
                  ),
                ),
                const Spacer(),
                _miniTransportButton(
                  Icons.remove,
                  'Zoom timeline out',
                  totalMs > 0 ? () => _zoomTimelineBy(1 / 1.5) : null,
                ),
                const SizedBox(width: 2),
                GestureDetector(
                  onTap: _timelinePps == null ? null : _resetTimelineZoom,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      gradient: VydraColors.glassSheen,
                      color: VydraColors.glassSurface,
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(color: VydraColors.border),
                    ),
                    child: Text(
                      _timelinePps == null
                          ? 'Fit'
                          : '${_timelinePps!.toStringAsFixed(0)} px/s',
                      style: TextStyle(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w600,
                        color: _timelinePps == null
                            ? VydraColors.textTertiary
                            : VydraColors.silver,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                _miniTransportButton(
                  Icons.add,
                  'Zoom timeline in',
                  totalMs > 0 ? () => _zoomTimelineBy(1.5) : null,
                ),
                const SizedBox(width: 10),
                Flexible(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _aspectChip('reels', '9:16'),
                        const SizedBox(width: 4),
                        _aspectChip('youtube', '16:9'),
                        const SizedBox(width: 4),
                        _aspectChip('square', '1:1'),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  _formatDuration(Duration(milliseconds: totalMs)),
                  style: const TextStyle(
                    fontSize: 10,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The current selection's span as edit-clock fractions of
  /// the whole edit — the floating clip bar is placed over
  /// it. Mirrors the bar's own priority (A1 segment, overlay
  /// entry, text, V1 clip); null when nothing with a span is
  /// selected (parts mode, no selection).
  ({double start, double end})? _selectionSpanFrac(int totalMs) {
    if (totalMs <= 0 || _previewingExport) return null;
    final ({int clip, int seg})? a1 = _validA1Sel;
    if (a1 != null && a1.clip >= 0 && a1.clip < _clips.length) {
      final EditClip c = _clips[a1.clip];
      final List<({int startMs, int endMs, bool muted})> segs =
          c.resolvedAudioSegs();
      if (a1.seg >= 0 && a1.seg < segs.length) {
        final double rate = c.speed > 0 ? c.speed : 1.0;
        final int base = _clipStartOffset(a1.clip);
        return (
          start: (base + (segs[a1.seg].startMs / rate).round()) / totalMs,
          end: (base + (segs[a1.seg].endMs / rate).round()) / totalMs,
        );
      }
    }
    final ({bool video, int track, int index})? ov = _selectedOverlay;
    if (ov != null) {
      final List<List<OverlayClip>> tracks =
          ov.video ? _vTracks : _aTracks;
      if (ov.track >= 0 && ov.track < tracks.length) {
        final List<OverlayClip> entries = tracks[ov.track];
        if (ov.index >= 0 && ov.index < entries.length) {
          final OverlayClip e = entries[ov.index];
          return (
            start: e.startOffsetMs / totalMs,
            end: e.endOffsetMs / totalMs,
          );
        }
      }
    }
    if (_selectedTextId != null) {
      for (final TextItem t in _texts) {
        if (t.id == _selectedTextId) {
          return (start: t.startMs / totalMs, end: t.endMs / totalMs);
        }
      }
    }
    final int? sel = _validSelectedClip;
    if (sel != null) {
      return (
        start: _clipStartOffset(sel) / totalMs,
        end: (_clipStartOffset(sel) + _clips[sel].editDurationMs) /
            totalMs,
      );
    }
    return null;
  }

  /// Where the floating clip bar sits horizontally over the
  /// lanes: the selected span's centre in the visible
  /// viewport's coordinates, as an [Alignment] x in [-1, 1].
  /// Centre when the span or the scroll state is unavailable.
  double _barAlignX(double contentWidth, double laneWidth, int totalMs) {
    final ({double start, double end})? span = _selectionSpanFrac(totalMs);
    if (span == null || laneWidth <= 0) return 0;
    final double scroll =
        _timelineScroll.hasClients ? _timelineScroll.offset : 0;
    final double centrePx =
        (span.start + span.end) / 2 * contentWidth - scroll;
    return ((centrePx / laneWidth) * 2 - 1).clamp(-0.92, 0.92).toDouble();
  }

  /// A compact 26px transport button for the timeline's
  /// bottom control row (the zoom group lives there now).
  Widget _miniTransportButton(
    IconData icon,
    String tooltip,
    VoidCallback? onPressed,
  ) {
    final bool enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            gradient: VydraColors.glassSheen,
            color: VydraColors.glassSurface,
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: VydraColors.border),
          ),
          child: Icon(
            icon,
            size: 15,
            color: enabled
                ? VydraColors.silver
                : VydraColors.textTertiary,
          ),
        ),
      ),
    );
  }

  /// A lane's fixed header chip (V1, A1, …) in the timeline's
  /// left column, aligned with its lane. An AUDIO lane's chip
  /// ([muteControl]) is that lane's own mute switch: it carries
  /// a tiny speaker glyph next to its label — speaker when live,
  /// speaker-off when muted — and the whole chip is the tap
  /// target for [onTap] (the mute toggle). A muted lane also
  /// gets a dimmer label colour. The extra tracks' chips take
  /// [onLongPress] as well — long-pressing removes the track
  /// (see [_removeTrack]). Video lanes get neither: their clips
  /// carry no audio of their own (V1's sound is A1's).
  Widget _laneHeader(
    String label,
    double height, {
    bool muted = false,
    bool muteControl = false,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    // Type tints: video lane chips wear a plum wash, audio
    // lane chips a deep green one (the mockup's audio
    // colours), the Text lane violet — the same colours as
    // their lanes' contents.
    final bool isVideoLane = label.startsWith('V');
    final Widget chip = Container(
      width: 30,
      height: height,
      decoration: BoxDecoration(
        color: isVideoLane
            ? const Color(0xFF2C2136)
            : (label.startsWith('A')
                ? const Color(0xFF16261D)
                : const Color(0xFF231A33)),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.5,
                color: muted
                    ? VydraColors.textTertiary
                    : VydraColors.textSecondary,
              ),
            ),
            if (muteControl) ...<Widget>[
              const SizedBox(width: 2),
              Icon(
                muted ? Icons.volume_off : Icons.volume_up,
                size: 9,
                color: muted
                    ? VydraColors.textTertiary
                    : VydraColors.textSecondary,
              ),
            ],
          ],
        ),
      ),
    );
    if (onTap == null && onLongPress == null) return chip;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      onLongPress: onLongPress,
      child: chip,
    );
  }

  /// The + chip at the bottom of the lane-header column, under
  /// the bottom-most lane's chip: it adds an extra track (see
  /// [_openAddTrackMenu]) from beside the tracks themselves, not
  /// from the transport header. It wears the lane chips' styling
  /// (same 30px column, surface, border, radius) at a compact
  /// 28px height, and it NEVER disappears — tracks are
  /// repeatable, so there is always another to add (the menu
  /// explains the caps when a kind is full). While an export is
  /// previewed it stays visible but inert — the extra lanes are
  /// hidden then, so there is nothing to add to.
  Widget _addTrackChip() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _previewingExport ? null : _openAddTrackMenu,
      child: Container(
        width: 30,
        height: 28,
        decoration: BoxDecoration(
          color: VydraColors.surfaceRaised,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: VydraColors.border),
        ),
        child: const Center(
          child: Icon(
            Icons.add,
            size: 14,
            color: VydraColors.textSecondary,
          ),
        ),
      ),
    );
  }

  /// The filmstrip arrow on the V1 lane: opens/closes the
  /// frame-by-frame view of the lane.
  void _toggleFilmstrip() {
    setState(() {
      _filmstripOpen = !_filmstripOpen;
    });
  }

  /// The circle beside the filmstrip arrow: flips the frames
  /// between metallic black-and-white and normal colour, and
  /// persists the choice on the project (the mute toggle's
  /// pattern).
  void _toggleFilmstripColor() {
    setState(() {
      widget.project.filmstripColor = !widget.project.filmstripColor;
    });
    widget.store.update(widget.project);
  }

  /// How many frames tile [clip]'s block of [blockWidth] px:
  /// one frame per frame-width, the frame width following the
  /// clip source's aspect at the filmstrip lane's height.
  int _filmstripFrameCount(EditClip clip, double blockWidth) {
    final Size? size = _sourceSizes[clip.effectiveSourcePath];
    double aspect = (size != null && size.height > 0)
        ? size.width / size.height
        : (_controller?.value.aspectRatio ?? (16 / 9));
    if (aspect.isNaN || aspect <= 0) aspect = 16 / 9;
    final double cellWidth = (_filmstripLaneHeight - 4) * aspect;
    if (cellWidth <= 0 || blockWidth <= 0) return 1;
    return (blockWidth / cellWidth).ceil().clamp(1, 40).toInt();
  }

  /// The in-memory cache key for one clip's frame batch. The
  /// EFFECTIVE source keys it: a reversed clip's frames come
  /// from its derived file (and read in reverse order, as they
  /// should).
  String _filmstripKey(EditClip clip, int count) =>
      '${clip.effectiveSourcePath}|${clip.effectiveStartMs}|'
      '${clip.effectiveEndMs}|$count';

  /// Kicks off the frame batch for [clip] at [count] frames
  /// unless it is cached or already in flight. Completion lands
  /// in [_filmstripFrames] and rebuilds; a failed batch caches
  /// all-null frames, so the lane simply stays neutral instead
  /// of retrying on every rebuild. Timestamps sit at the
  /// midpoints of the clip's kept range — a midpoint is never a
  /// cut edge, so it avoids the black frames joins often start
  /// with.
  void _ensureFilmstripFrames(EditClip clip, int count) {
    final String key = _filmstripKey(clip, count);
    if (_filmstripFrames.containsKey(key) ||
        _filmstripLoading.contains(key)) {
      return;
    }
    _filmstripLoading.add(key);
    final List<int> timestamps = <int>[
      for (int i = 0; i < count; i++)
        (clip.effectiveStartMs + (i + 0.5) * clip.durationMs / count)
            .round()
            .clamp(clip.effectiveStartMs, clip.effectiveEndMs - 1),
    ];
    MobileVideoFrames.extractFrames(
      clip.effectiveSourcePath,
      timestamps,
      heightPx: _filmstripFrameHeightPx,
    ).then((List<String?> paths) {
      _filmstripLoading.remove(key);
      _filmstripFrames[key] = paths;
      if (mounted) setState(() {});
    }).catchError((Object _) {
      _filmstripLoading.remove(key);
      _filmstripFrames[key] =
          List<String?>.filled(timestamps.length, null);
      if (mounted) setState(() {});
    });
  }

  /// One clip's filmstrip block: its extracted frames tiled
  /// edge-to-edge across the block, in metallic black-and-white
  /// unless the project chose colour. Until the batch lands —
  /// and wherever a single frame could not be grabbed — the cell
  /// is the neutral block fill, so the lane never changes size
  /// while frames load.
  Widget _buildFilmstripBlock(EditClip clip, double blockWidth) {
    final int count = _filmstripFrameCount(clip, blockWidth);
    _ensureFilmstripFrames(clip, count);
    final List<String?>? frames =
        _filmstripFrames[_filmstripKey(clip, count)];
    // With a grade set, the thumbnails grade too — one batch
    // through the same native LUT call as the stage still;
    // cells fall back to the raw frame until their copy lands.
    if (frames != null) _ensureGradedFilmstripFrames(frames);
    final bool metallic = !widget.project.filmstripColor;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        for (int i = 0; i < count; i++)
          Expanded(
            child: (frames == null || frames[i] == null)
                ? const ColoredBox(color: Color(0xFF3D2C46))
                : _filmstripCell(frames[i]!, metallic),
          ),
      ],
    );
  }

  /// One filmstrip frame cell: the JPEG cover-filling its cell,
  /// run through the metallic matrix while the project is in
  /// metallic mode, plain in colour mode.
  Widget _filmstripCell(String path, bool metallic) {
    // The graded copy of this frame when one exists for the
    // current grade; the raw frame otherwise. The metallic
    // chrome treatment below is the filmstrip's own display
    // style and layers over whichever frame shows.
    final String effectivePath = _grade.isNeutral
        ? path
        : (_gradedFramePaths['$path|${_grade.signature}'] ?? path);
    final Widget image = Image.file(
      File(effectivePath),
      fit: BoxFit.cover,
      gaplessPlayback: true,
    );
    if (!metallic) return image;
    return ColorFiltered(
      colorFilter: const ColorFilter.matrix(_metallicFrameMatrix),
      child: image,
    );
  }

  /// A small round control overlaid on the V1 lane (the
  /// filmstrip arrow and its colour circle): a dark disc with a
  /// hairline border, sized to sit inside the lane's corner. Its
  /// own gesture detector wins taps over the lane's seek handler
  /// beneath it (the deepest recogniser takes the arena).
  Widget _filmstripButton({
    required VoidCallback onTap,
    required Widget child,
  }) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        width: 22,
        height: 22,
        decoration: BoxDecoration(
          color: const Color(0xD9161616),
          shape: BoxShape.circle,
          border: Border.all(color: VydraColors.border),
        ),
        child: Center(child: child),
      ),
    );
  }

  /// The colour circle's face: a hollow silver ring while the
  /// frames are metallic, a filled silver disc in colour mode —
  /// the circle itself shows which mode is live.
  Widget _filmstripColorDot() {
    final bool color = widget.project.filmstripColor;
    return Container(
      width: 11,
      height: 11,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color ? VydraColors.silver : Colors.transparent,
        border: Border.all(color: VydraColors.silver, width: 1.5),
      ),
    );
  }

  /// The V1 video lane's track: one block per clip on the edit's
  /// clock — width ∝ the clip's duration, a silver divider at
  /// every join, the selected clip outlined in silver. While an
  /// export is previewed the lane is the file's single full span.
  /// (The shared playhead is drawn over all lanes by
  /// _buildTimeline.)
  ///
  /// In filmstrip mode (the rounded-arrow button at the lane's
  /// top-left corner) the lane grows to [_filmstripLaneHeight]
  /// and each block fills with the clip's extracted frames — see
  /// _buildFilmstripBlock. The circle button beside the arrow
  /// appears only in filmstrip mode and flips the frames between
  /// metallic black-and-white and colour.
  Widget _buildVideoTrack(
    double width,
    int totalMs, {
    double? laneHeight,
  }) {
    double xFor(double fraction) =>
        (fraction * width).clamp(0.0, width).toDouble();
    final int? selected = !_previewingExport ? _validSelectedClip : null;
    final bool filmstrip = _filmstripOpen && !_previewingExport;
    return Container(
      height: laneHeight ?? _v1LaneHeight,
      decoration: BoxDecoration(
        color: VydraColors.surfaceRaised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          children: <Widget>[
            // Tick marks every tenth of the edit.
            Positioned.fill(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  for (int i = 0; i < 11; i++)
                    Container(
                      width: 1,
                      height: i % 5 == 0 ? 12 : 7,
                      color: VydraColors.border,
                    ),
                ],
              ),
            ),
            if (!_previewingExport && totalMs > 0)
              for (int i = 0; i < _clips.length; i++) ...<Widget>[
                // The clip's block: a slightly lifted fill over
                // its span — or, in filmstrip mode, its frames.
                // (The join dividers below separate neighbouring
                // blocks.)
                Positioned(
                  left: xFor(_clipStartOffset(i) / totalMs),
                  top: 2,
                  bottom: 2,
                  width: xFor(
                        (_clipStartOffset(i) + _clips[i].editDurationMs) /
                            totalMs,
                      ) -
                      xFor(_clipStartOffset(i) / totalMs),
                  child: filmstrip
                      ? _buildFilmstripBlock(
                          _clips[i],
                          xFor(
                                (_clipStartOffset(i) +
                                        _clips[i].editDurationMs) /
                                    totalMs,
                              ) -
                              xFor(_clipStartOffset(i) / totalMs),
                        )
                      : const ColoredBox(color: Color(0xFF3D2C46)),
                ),
                // A silver divider on every join between clips.
                if (i > 0)
                  Positioned(
                    left: (xFor(_clipStartOffset(i) / totalMs) - 1)
                        .clamp(0.0, width - 2)
                        .toDouble(),
                    top: 0,
                    bottom: 0,
                    child: Container(
                      width: 2,
                      color: VydraColors.silver,
                    ),
                  ),
                // The selected clip, outlined in silver.
                if (selected == i)
                  Positioned(
                    left: xFor(_clipStartOffset(i) / totalMs),
                    top: 0,
                    bottom: 0,
                    width: xFor(
                          (_clipStartOffset(i) + _clips[i].editDurationMs) /
                              totalMs,
                        ) -
                        xFor(_clipStartOffset(i) / totalMs),
                    child: Container(
                      decoration: BoxDecoration(
                        color: const Color(0x14FFFFFF),
                        border: Border.all(
                          color: VydraColors.silver,
                          width: 1.5,
                        ),
                        borderRadius: BorderRadius.circular(6),
                      ),
                    ),
                  ),
                // A reversed clip wears a small REV badge at its
                // block's top-right corner.
                if (_clips[i].isReversed)
                  Positioned(
                    left: (xFor(
                              (_clipStartOffset(i) +
                                      _clips[i].editDurationMs) /
                                  totalMs,
                            ) -
                            34)
                        .clamp(0.0, width)
                        .toDouble(),
                    top: 4,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 4,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xD9161616),
                        borderRadius: BorderRadius.circular(4),
                        border: Border.all(color: VydraColors.silver),
                      ),
                      child: const Text(
                        'REV',
                        style: TextStyle(
                          fontSize: 8,
                          fontWeight: FontWeight.w700,
                          color: VydraColors.silver,
                        ),
                      ),
                    ),
                  ),
              ],
            // The filmstrip controls, overlaid at the lane's
            // top-left corner: the rounded arrow opens/closes
            // the filmstrip; the circle beside it — present only
            // while the filmstrip is open — flips the frames
            // between metallic black-and-white and colour.
            if (!_previewingExport && totalMs > 0 && _clips.isNotEmpty)
              Positioned(
                left: 4,
                top: 4,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    _filmstripButton(
                      onTap: _toggleFilmstrip,
                      child: Icon(
                        Icons.replay,
                        size: 13,
                        color: _filmstripOpen
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                    if (_filmstripOpen) ...<Widget>[
                      const SizedBox(width: 6),
                      _filmstripButton(
                        onTap: _toggleFilmstripColor,
                        child: _filmstripColorDot(),
                      ),
                    ],
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The source span [clip]'s A1 peaks are decoded from: the
  /// raw source file at its kept range, or — when the clip's
  /// effective source is a derived render (reversed / pre-
  /// rendered / audio-rendered) — that file's own full span,
  /// since a render file holds exactly the clip's kept range.
  ({String path, int startMs, int endMs, bool reversed}) _a1PeaksSpan(
    EditClip clip,
  ) {
    final String effective = clip.effectiveSourcePath;
    if (effective == clip.sourcePath) {
      return (
        path: effective,
        startMs: clip.startMs,
        endMs: clip.startMs + clip.durationMs,
        reversed: false,
      );
    }
    return (
      path: effective,
      startMs: 0,
      endMs: clip.durationMs,
      reversed: clip.reversedPath != null && effective == clip.reversedPath,
    );
  }

  String _a1PeaksKey(EditClip clip) {
    final ({String path, int startMs, int endMs, bool reversed}) span =
        _a1PeaksSpan(clip);
    return '${span.path}|${span.startMs}|${span.endMs}';
  }

  /// Lazily fetches [clip]'s A1 peaks (240 buckets, the Audio
  /// Editor's density) and caches them; failures cache an
  /// empty list so the span keeps its fallback styling without
  /// retrying on every build.
  void _ensureA1Peaks(EditClip clip) {
    final String key = _a1PeaksKey(clip);
    if (_a1Peaks.containsKey(key) || _a1PeaksInFlight.contains(key)) {
      return;
    }
    _a1PeaksInFlight.add(key);
    final ({String path, int startMs, int endMs, bool reversed}) span =
        _a1PeaksSpan(clip);
    computePeaksNative(
      sourcePath: span.path,
      startMs: span.startMs,
      endMs: span.endMs,
      buckets: 240,
    ).then((List<double> peaks) {
      _a1PeaksInFlight.remove(key);
      if (!mounted) return;
      setState(() {
        // A reversed clip's render plays its span backwards:
        // flip the buckets so bar order matches the picture.
        _a1Peaks[key] =
            span.reversed ? peaks.reversed.toList() : peaks;
      });
    }).catchError((Object _) {
      _a1PeaksInFlight.remove(key);
      if (!mounted) return;
      setState(() {
        _a1Peaks[key] = const <double>[];
      });
    });
  }

  /// The source span an A-track [entry]'s peaks are decoded
  /// from: its audio render when one exists (the render file
  /// holds exactly the entry's span), else the raw source at
  /// its kept range. Key format matches [_a1PeaksKey]'s.
  String _entryPeaksKey(OverlayClip entry) {
    final String path = entry.audioRenderPath ?? entry.sourcePath;
    final int startMs =
        entry.audioRenderPath != null ? 0 : entry.sourceInMs;
    return '$path|$startMs|${startMs + entry.durationMs}';
  }

  /// Lazily fetches an A-track [entry]'s peaks into
  /// [_entryPeaks] — the same pattern as [_ensureA1Peaks].
  void _ensureEntryPeaks(OverlayClip entry) {
    final String key = _entryPeaksKey(entry);
    if (_entryPeaks.containsKey(key) ||
        _entryPeaksInFlight.contains(key)) {
      return;
    }
    _entryPeaksInFlight.add(key);
    final String path = entry.audioRenderPath ?? entry.sourcePath;
    final int startMs =
        entry.audioRenderPath != null ? 0 : entry.sourceInMs;
    computePeaksNative(
      sourcePath: path,
      startMs: startMs,
      endMs: startMs + entry.durationMs,
      buckets: 240,
    ).then((List<double> peaks) {
      _entryPeaksInFlight.remove(key);
      if (!mounted) return;
      setState(() {
        _entryPeaks[key] = peaks;
      });
    }).catchError((Object _) {
      _entryPeaksInFlight.remove(key);
      if (!mounted) return;
      setState(() {
        _entryPeaks[key] = const <double>[];
      });
    });
  }

  /// One A-track entry's waveform bars: real peaks once
  /// cached, hashed styling until then — mint and full
  /// height, like A1's bars.
  Widget _entryWaveBars(
    OverlayClip entry,
    double blockWidth,
    double laneHeight, {
    bool muted = false,
  }) {
    _ensureEntryPeaks(entry);
    final List<double>? peaks = _entryPeaks[_entryPeaksKey(entry)];
    final int barCount = (blockWidth / 4).floor();
    if (barCount <= 0) return const SizedBox.shrink();
    final Color barColor =
        muted ? const Color(0xFF46685A) : const Color(0xFF7FE7B2);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        for (int j = 0; j < barCount; j++)
          Container(
            width: 2,
            height: (peaks != null && peaks.isNotEmpty)
                ? 2.0 +
                    (peaks[(j * peaks.length ~/ barCount)
                                .clamp(0, peaks.length - 1)]
                            .clamp(0.0, 1.0) *
                        (laneHeight - 4))
                : _waveBarHeight(j + entry.startOffsetMs, laneHeight),
            color: barColor,
          ),
      ],
    );
  }

  /// One clip's span of A1 bars: real peak heights when the
  /// span's peaks are cached, the hashed styling otherwise.
  Widget _a1ClipBars(
    int clipIndex,
    double clipWidth, {
    required double laneHeight,
    bool muted = false,
  }) {
    final EditClip clip = _clips[clipIndex];
    _ensureA1Peaks(clip);
    final List<double>? peaks = _a1Peaks[_a1PeaksKey(clip)];
    final int barCount = (clipWidth / 4).floor();
    if (barCount <= 0) return const SizedBox.shrink();
    // Mint green (layout rescue, Sheroz's word over the Feel
    // violet): the mockup's audio lanes are green, and the
    // bars fill the lane edge-to-edge like its waveforms.
    final Color barColor =
        muted ? const Color(0xFF46685A) : const Color(0xFF7FE7B2);
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: <Widget>[
        for (int j = 0; j < barCount; j++)
          Container(
            width: 2,
            height: (peaks != null && peaks.isNotEmpty)
                ? 2.0 +
                    (peaks[(j * peaks.length ~/ barCount)
                                .clamp(0, peaks.length - 1)]
                            .clamp(0.0, 1.0) *
                        (laneHeight - 4))
                : _waveBarHeight(j + clipIndex * 131, laneHeight),
            color: barColor,
          ),
      ],
    );
  }

  /// The Text lane's track (VYDRA STUDIO): the project's text
  /// items as violet blocks on the edit clock, labelled with
  /// their words; the selected text wears a gold frame. An
  /// empty lane carries a plain hint — it is a hint, not data.
  Widget _buildTextTrack(
    double width,
    int totalMs, {
    double height = 30,
  }) {
    double xFor(int ms) => totalMs > 0
        ? (ms / totalMs * width).clamp(0.0, width).toDouble()
        : 0.0;
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFF1B1530),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          children: <Widget>[
            if (_texts.isEmpty)
              const Center(
                child: Text(
                  'Text items appear here',
                  style: TextStyle(
                    fontSize: 9,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ),
            if (totalMs > 0)
              for (final TextItem t in _texts)
                Positioned(
                  left: xFor(t.startMs),
                  width: math.max(xFor(t.endMs) - xFor(t.startMs), 24.0),
                  top: 4,
                  bottom: 4,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 5),
                    decoration: BoxDecoration(
                      color: const Color(0xFF4A3F78),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: t.id == _selectedTextId
                            ? VydraColors.accent
                            : const Color(0xFF8E7CC3),
                        width: t.id == _selectedTextId ? 1.4 : 0.8,
                      ),
                    ),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        t.text,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 9,
                          color: Color(0xFFF2EDFF),
                        ),
                      ),
                    ),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  /// The A1 audio lane's track: the V1 clips' own audio, linked
  /// to V1 — same clips, same joins (marked with a darker line at
  /// every clip boundary). A muted CLIP's span is shaded with a
  /// speaker-off glyph (per-part mute); [muted] here is A1's
  /// track-level mute, which dims every bar.
  ///
  /// WAVEFORM: real peaks (VYDRA STUDIO stretch, shipped).
  /// Each clip's span draws the native decoder's per-bucket
  /// peak levels for the clip's effective source — the same
  /// computePeaks route the Audio Editor uses — fetched lazily
  /// and cached per source span ([_ensureA1Peaks]). A span
  /// whose peaks have not arrived yet, or whose source cannot
  /// be decoded, draws the older hashed bar styling as a
  /// silent fallback, so the lane never blocks on the decoder.
  Widget _buildAudioTrack(
    double width,
    int totalMs, {
    double height = 34,
    bool muted = false,
  }) {
    double xFor(double fraction) =>
        (fraction * width).clamp(0.0, width).toDouble();
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: const Color(0xFF101D16),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          children: <Widget>[
            // Export preview (or an empty edit): the lane does
            // not map to _clips spans, so it keeps the plain
            // hashed styling fill.
            if (_previewingExport || _clips.isEmpty)
              Positioned.fill(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: <Widget>[
                    for (int i = 0; i < (width / 4).floor(); i++)
                      Container(
                        width: 2,
                        height: _waveBarHeight(i, height),
                        color: muted
                            ? const Color(0xFF46685A)
                            : const Color(0xFF7FE7B2),
                      ),
                  ],
                ),
              ),
            // The waveform bars, one span per V1 clip: real
            // peak heights once the span's peaks are cached,
            // the hashed styling until then (see the note
            // above _buildAudioTrack).
            if (totalMs > 0)
              for (int i = 0; i < _clips.length; i++)
                Positioned(
                  left: xFor(_clipStartOffset(i) / totalMs),
                  width: xFor(
                        (_clipStartOffset(i) + _clips[i].editDurationMs) /
                            totalMs,
                      ) -
                      xFor(_clipStartOffset(i) / totalMs),
                  top: 0,
                  bottom: 0,
                  child: _a1ClipBars(
                    i,
                    xFor(
                          (_clipStartOffset(i) + _clips[i].editDurationMs) /
                              totalMs,
                        ) -
                        xFor(_clipStartOffset(i) / totalMs),
                    laneHeight: height,
                    muted: muted,
                  ),
                ),
            // Per-part mute: a muted clip's span on A1 draws
            // dimmed under a translucent shade, with a tiny
            // speaker-off glyph at its start. (The track-level
            // mute above dims the WHOLE lane's bars instead;
            // the two states stay distinguishable.)
            if (!_previewingExport && totalMs > 0)
              for (int i = 0; i < _clips.length; i++)
                if (_clips[i].muted) ...<Widget>[
                  Positioned(
                    left: xFor(_clipStartOffset(i) / totalMs),
                    width: xFor(
                          (_clipStartOffset(i) +
                                  _clips[i].editDurationMs) /
                              totalMs,
                        ) -
                        xFor(_clipStartOffset(i) / totalMs),
                    top: 0,
                    bottom: 0,
                    child: Container(color: const Color(0xB3101010)),
                  ),
                  Positioned(
                    left: xFor(_clipStartOffset(i) / totalMs) + 2,
                    top: 0,
                    bottom: 0,
                    child: const Center(
                      child: Icon(
                        Icons.volume_off,
                        size: 9,
                        color: VydraColors.textTertiary,
                      ),
                    ),
                  ),
                ],
            // A1 audio segments: a muted segment's span shades
            // like a muted clip's (with its own speaker glyph);
            // segment boundaries draw as thin light lines
            // inside the clip; the SELECTED segment gets a gold
            // wash + frame so the audio selection is visible on
            // the lane itself.
            if (!_previewingExport && totalMs > 0)
              for (int i = 0; i < _clips.length; i++)
                if (_clips[i].hasAudioSegs) ...<Widget>[
                  for (final ({int startMs, int endMs, bool muted}) s
                      in _clips[i].resolvedAudioSegs()) ...<Widget>[
                    if (s.muted && !_clips[i].muted)
                      Positioned(
                        left: xFor((_clipStartOffset(i) +
                                (s.startMs /
                                        (_clips[i].speed > 0
                                            ? _clips[i].speed
                                            : 1.0))
                                    .round()) /
                            totalMs),
                        width: xFor((_clipStartOffset(i) +
                                    (s.endMs /
                                            (_clips[i].speed > 0
                                                ? _clips[i].speed
                                                : 1.0))
                                        .round()) /
                                totalMs) -
                            xFor((_clipStartOffset(i) +
                                    (s.startMs /
                                            (_clips[i].speed > 0
                                                ? _clips[i].speed
                                                : 1.0))
                                        .round()) /
                                totalMs),
                        top: 0,
                        bottom: 0,
                        child:
                            Container(color: const Color(0xB3101010)),
                      ),
                    if (s.endMs < _clips[i].durationMs)
                      Positioned(
                        left: (xFor((_clipStartOffset(i) +
                                        (s.endMs /
                                                (_clips[i].speed > 0
                                                    ? _clips[i].speed
                                                    : 1.0))
                                            .round()) /
                                    totalMs) -
                                0.5)
                            .clamp(0.0, width - 1)
                            .toDouble(),
                        top: 0,
                        bottom: 0,
                        child: Container(
                          width: 1,
                          color: const Color(0x99E8E8F0),
                        ),
                      ),
                  ],
                  if (_validA1Sel != null &&
                      _validA1Sel!.clip == i &&
                      _validA1Sel!.seg <
                          _clips[i].resolvedAudioSegs().length)
                    Positioned(
                      left: xFor((_clipStartOffset(i) +
                              (_clips[i]
                                          .resolvedAudioSegs()[
                                      _validA1Sel!.seg]
                                          .startMs /
                                      (_clips[i].speed > 0
                                          ? _clips[i].speed
                                          : 1.0))
                                  .round()) /
                          totalMs),
                      width: xFor((_clipStartOffset(i) +
                                  (_clips[i]
                                              .resolvedAudioSegs()[
                                          _validA1Sel!.seg]
                                              .endMs /
                                          (_clips[i].speed > 0
                                              ? _clips[i].speed
                                              : 1.0))
                                      .round()) /
                              totalMs) -
                          xFor((_clipStartOffset(i) +
                                  (_clips[i]
                                              .resolvedAudioSegs()[
                                          _validA1Sel!.seg]
                                              .startMs /
                                          (_clips[i].speed > 0
                                              ? _clips[i].speed
                                              : 1.0))
                                      .round()) /
                              totalMs),
                      top: 0,
                      bottom: 0,
                      child: Container(
                        decoration: BoxDecoration(
                          color: const Color(0x26D9BB8E),
                          border: Border.all(
                            color: VydraColors.silver,
                            width: 1,
                          ),
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                ],
            // Beat-grid markers: a thin silver line on every
            // grid line while a beat grid exists.
            if (!_previewingExport &&
                totalMs > 0 &&
                widget.project.beatGrid != null)
              for (int beatMs = widget.project.beatGrid!.offsetMs;
                  beatMs <= totalMs;
                  beatMs += (60000 / widget.project.beatGrid!.bpm).round())
                Positioned(
                  left: (xFor(beatMs / totalMs) - 0.5)
                      .clamp(0.0, width - 1)
                      .toDouble(),
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 1,
                    color: const Color(0x66C0C0C8),
                  ),
                ),
            // A darker line on every clip join, matching V1's
            // dividers.
            if (!_previewingExport && totalMs > 0)
              for (int i = 1; i < _clips.length; i++)
                Positioned(
                  left: (xFor(_clipStartOffset(i) / totalMs) - 1)
                      .clamp(0.0, width - 2)
                      .toDouble(),
                  top: 0,
                  bottom: 0,
                  child: Container(
                    width: 2,
                    color: const Color(0xFF000000),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  /// An extra track's lane (an overlay video track / an extra
  /// audio track): each entry drawn as a block at its absolute
  /// edit position — these tracks are sparse, so most of the lane
  /// is empty rail. The selected entry is outlined in silver,
  /// like V1's clips. A muted extra AUDIO track (its own mute,
  /// see [_toggleTrackMute]) draws its blocks dimmed; video
  /// tracks never pass [muted].
  Widget _buildOverlayTrack(
    double width,
    int totalMs,
    List<OverlayClip> entries, {
    double height = 34,
    int? selectedIndex,
    bool muted = false,
    bool video = true,
  }) {
    double xFor(double fraction) =>
        (fraction * width).clamp(0.0, width).toDouble();
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: VydraColors.surfaceRaised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          children: <Widget>[
            if (totalMs > 0)
              for (int i = 0; i < entries.length; i++)
                Positioned(
                  left: xFor(entries[i].startOffsetMs / totalMs),
                  top: 2,
                  bottom: 2,
                  width: xFor(entries[i].endOffsetMs / totalMs) -
                      xFor(entries[i].startOffsetMs / totalMs),
                  child: Container(
                    decoration: BoxDecoration(
                      // Type tints: video blocks plum; audio
                      // blocks deep green (layout rescue — the
                      // mockup's audio lanes are green, mint
                      // waveforms inside, like A1's).
                      color: muted
                          ? (video
                              ? const Color(0xFF241B2C)
                              : const Color(0xFF14231B))
                          : (video
                              ? const Color(0xFF3D2C46)
                              : const Color(0xFF1E3329)),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(
                        color: selectedIndex == i
                            ? VydraColors.silver
                            : VydraColors.border,
                        width: selectedIndex == i ? 1.5 : 1,
                      ),
                    ),
                    child: video
                        ? null
                        : ClipRRect(
                            borderRadius: BorderRadius.circular(4),
                            child: _entryWaveBars(
                              entries[i],
                              xFor(entries[i].endOffsetMs / totalMs) -
                                  xFor(entries[i].startOffsetMs / totalMs),
                              height - 4,
                              muted: muted || entries[i].muted,
                            ),
                          ),
                  ),
                ),
          ],
        ),
      ),
    );
  }

  /// Deterministic faux-waveform bar height for bar [i],
  /// scaled to fill [laneHeight] (decorative — see
  /// _buildAudioTrack's honesty note).
  double _waveBarHeight(int i, double laneHeight) {
    int hash = (i * 1103515245 + 12345) & 0x7fffffff;
    hash = (hash >> 9) % 100;
    return 3 + hash / 100.0 * (laneHeight - 6);
  }

  /// The tools strip: ONE horizontally scrollable row of compact
  /// tiles in a floating glass bar at the bottom of the editor
  /// body, just above the floating tab bar. It renders on every
  /// tab except Export & License, whose export card takes its
  /// place (see the scaffolds). Its
  /// contents are the tools of the currently selected tab —
  /// switching tabs cross-fades the strip's rows inside the bar
  /// (see the note in the builder) and the other categories'
  /// tools disappear. CapCut-style: tools live in the bottom line,
  /// never in a list in the center.
  /// The tools strip. [reserveNavSpace] is the portrait layout's
  /// clearance for the floating tab bar beneath it; in landscape
  /// the tab bar sits in the column flow, so the clearance
  /// collapses to a small gap.
  Widget _buildToolsStrip({bool reserveNavSpace = true}) {
    // Floating glass (reference look): the strip is a rounded bar
    // with side margins over a frosted blur, floating in the same
    // bottom area it used to fill — the page background shows
    // around it. The clearance below it is unpainted on purpose:
    // it reserves the floating tab bar's zone (~89px, see
    // _buildNavBar) plus a ~7px gap, so the two glass bars never
    // collide.
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(24),
            child: BackdropFilter(
              filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
              child: Container(
                decoration: BoxDecoration(
                  gradient: VydraColors.glassSheen,
                  borderRadius: BorderRadius.circular(24),
                  border: Border.all(color: VydraColors.border),
                ),
                // Height fit, worst case tile: 28 icon + 3 gap +
                // two-line label (2 x 9 x 1.1 = 19.8) + 4 tile
                // padding = 54.8, inside 68 - 10 ListView padding
                // = 58 — ~3px of slack, so the strip keeps its
                // no-clipped-labels guarantee while reading
                // clearly smaller than the ~79px tab bar beneath
                // it (visual hierarchy: the strip is the child
                // panel, the tab bar the mother panel).
                //
                // The tab swap animates INSIDE the strip only: a
                // short fade between the two tile rows. Three
                // details keep it from shaking the way the old
                // cross-fade/slide did: (1) fade only — no slide,
                // so labels never travel through each other;
                // (2) the layoutBuilder stacks the outgoing row
                // in a Positioned.fill, so ONLY the incoming row
                // affects layout and the bar's size never moves;
                // (3) the whole swap is clipped by the strip's
                // rounded ClipRRect above, so nothing paints
                // outside the bar. The ListView is keyed by tab,
                // which also gives every tab a fresh scroll state
                // — each tab's strip starts at its first tool, at
                // offset 0, every time. Nothing outside the strip
                // animates on a tab change (see the body builder).
                child: SizedBox(
                  height: 68,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 180),
                    switchInCurve: Curves.easeOut,
                    switchOutCurve: Curves.easeIn,
                    layoutBuilder: (
                      Widget? currentChild,
                      List<Widget> previousChildren,
                    ) {
                      return Stack(
                        alignment: Alignment.centerLeft,
                        children: <Widget>[
                          for (final Widget child in previousChildren)
                            Positioned.fill(child: child),
                          if (currentChild != null) currentChild,
                        ],
                      );
                    },
                    transitionBuilder:
                        (Widget child, Animation<double> animation) {
                      return FadeTransition(
                        opacity: animation,
                        child: child,
                      );
                    },
                    child: ListView(
                      key: ValueKey<int>(_tab),
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 7, vertical: 5),
                      children: _stripTiles(),
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(height: reserveNavSpace ? 96 : 6),
        ],
      ),
    );
  }

  /// The strip's tiles for the selected tab. Edit leads with its
  /// real actions — Trim (video projects only; its sliders expand in
  /// the center stage above the strip), Split (at the playhead, on
  /// the timeline's clips model) and Import (a chooser once media
  /// exists) — then the tab's tools; every other tab is just its
  /// tools.
  List<Widget> _stripTiles() {
    if (_photoMode) return _photoStripTiles();
    if (_tab == 0) {
      return <Widget>[
        if (!widget.project.isPhoto)
          _DockTile(
            icon: Icons.content_cut,
            label: 'Trim',
            selected: _trimOpen,
            onTap: _toggleTrim,
          ),
        if (!widget.project.isPhoto)
          _DockTile(
            icon: Icons.call_split,
            label: 'Split',
            onTap: _splitAtPlayhead,
          ),
        // Import opens the chooser once media exists (Add clip /
        // Add overlay / Add audio / Replace); before that it
        // imports directly. Photo projects import a still.
        _DockTile(
          icon: Icons.file_upload_outlined,
          label: 'Import',
          onTap: _importing ? null : _onImportTileTap,
        ),
        for (final EditorTool tool in kEditorTabs[0].tools)
          if (tool.name == 'Speed') ...<Widget>[
            // The real Speed tool (video projects only — a still
            // has no rate to change): its chips expand in the
            // center stage above the strip, like Trim's sliders.
            // (Spread blocks, not a bare nested if: in a chain
            // like this an inner if would capture the outer
            // else-if/else — the dangling-else trap that once
            // swallowed every tile after Speed.)
            if (!widget.project.isPhoto)
              _DockTile(
                icon: Icons.speed,
                label: 'Speed & Reverse',
                selected: _speedOpen,
                onTap: _toggleSpeedPanel,
              ),
          ] else if (tool.name == 'Text Editor') ...<Widget>[
            // The real Text tool (video projects only): its
            // panel expands above the strip; the texts themselves
            // are placed and dragged on the stage.
            if (!widget.project.isPhoto)
              _DockTile(
                icon: Icons.text_fields,
                label: 'Text',
                selected: _textOpen,
                onTap: _toggleTextPanel,
              ),
          ] else
            _toolTile(tool),
      ];
    }
    if (_tab == 1) {
      // The Color & Image tab: every tool is real. Color Studio
      // expands to Adjust / Auto Grade / Reset; Clarity &
      // Sharpen, Perspective and Color Tools open the Adjust
      // panel at their group; Mask Blur, Color Scopes, Motion
      // Blur, LockSteady and Smart Continuity open their own
      // panels. The video-only tools (Motion Blur, LockSteady,
      // Smart Continuity) are omitted on photo projects, like
      // Trim on the Edit tab.
      return <Widget>[
        for (final EditorTool tool in kEditorTabs[1].tools)
          if (tool.name == 'Color Studio') ...<Widget>[
            _DockTile(
              icon: Icons.tune,
              label: 'Adjust',
              selected: _gradeOpen,
              onTap: _toggleGradePanel,
            ),
            _DockTile(
              icon: Icons.auto_fix_high,
              label: 'Auto Grade',
              onTap: _autoGrading ? null : _applyAutoGrade,
            ),
            _DockTile(
              icon: Icons.restart_alt,
              label: 'Reset',
              onTap: _grade.isNeutral ? null : _resetGrade,
            ),
          ] else if (tool.name == 'Clarity & Sharpen') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _gradeOpen && _gradeFocus == 'effects',
              onTap: () => _openGradePanelAt('effects'),
            ),
          ] else if (tool.name == 'Perspective') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _gradeOpen && _gradeFocus == 'geometry',
              onTap: () => _openGradePanelAt('geometry'),
            ),
          ] else if (tool.name == 'Color Tools') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _gradeOpen && _gradeFocus == 'tools',
              onTap: () => _openGradePanelAt('tools'),
            ),
          ] else if (tool.name == 'Mask Blur') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _colorPanel == 'mask',
              onTap: () => _toggleColorPanel('mask'),
            ),
          ] else if (tool.name == 'Color Scopes') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _colorPanel == 'scopes',
              onTap: () => _toggleColorPanel('scopes'),
            ),
          ] else if (tool.name == 'Motion Blur') ...<Widget>[
            if (!widget.project.isPhoto)
              _DockTile(
                icon: tool.icon,
                label: tool.name,
                selected: _colorPanel == 'motion',
                onTap: () => _toggleColorPanel('motion'),
              ),
          ] else if (tool.name == 'LockSteady') ...<Widget>[
            if (!widget.project.isPhoto)
              _DockTile(
                icon: tool.icon,
                label: tool.name,
                selected: _colorPanel == 'stabilize',
                onTap: () => _toggleColorPanel('stabilize'),
              ),
          ] else if (tool.name == 'Smart Continuity') ...<Widget>[
            if (!widget.project.isPhoto)
              _DockTile(
                icon: tool.icon,
                label: tool.name,
                selected: _colorPanel == 'continuity',
                onTap: () => _toggleColorPanel('continuity'),
              ),
          ] else
            _toolTile(tool),
      ];
    }
    if (_tab == 2) {
      // The Effects & Tracking tab: every tile is real (Phase
      // C). Each opens its panel above the strip; Auto Follow
      // and Cutout are pre-render panels for the target clip,
      // the rest edit project-level FX model.
      return <Widget>[
        for (final EditorTool tool in kEditorTabs[2].tools)
          if (tool.name == 'Auto Follow') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'follow',
              onTap: () => _toggleFxPanel('follow'),
            ),
          ] else if (tool.name == '3D Track') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'track',
              onTap: () => _toggleFxPanel('track'),
            ),
          ] else if (tool.name == 'Overlays') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'overlays',
              onTap: () => _toggleFxPanel('overlays'),
            ),
          ] else if (tool.name == 'Animation') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'animation',
              onTap: () => _toggleFxPanel('animation'),
            ),
          ] else if (tool.name == 'Cutout') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'cutout',
              onTap: () => _toggleFxPanel('cutout'),
            ),
          ] else if (tool.name == 'Particles') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'particles',
              onTap: () => _toggleFxPanel('particles'),
            ),
          ] else if (tool.name == 'Chroma Key') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'chroma',
              onTap: () => _toggleFxPanel('chroma'),
            ),
          ] else if (tool.name == 'Split Screen') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _fxPanel == 'split',
              onTap: () => _toggleFxPanel('split'),
            ),
          ] else
            _toolTile(tool),
      ];
    }
    if (_tab == 3) {
      // The Audio tab: every tile is real (DJ engine round).
      return <Widget>[
        for (final EditorTool tool in kEditorTabs[3].tools)
          if (tool.name == 'Audio Tools') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _audioPanel == 'tools',
              onTap: () => _toggleAudioPanel('tools'),
            ),
          ] else if (tool.name == 'Volume Envelope') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              premium: true,
              selected: _audioPanel == 'envelope',
              onTap: () => _toggleAudioPanel('envelope'),
            ),
          ] else if (tool.name == 'Beat Grid') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _audioPanel == 'grid',
              onTap: () => _toggleAudioPanel('grid'),
            ),
          ] else if (tool.name == 'Beat Pump') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              premium: true,
              selected: _audioPanel == 'pump',
              onTap: () => _toggleAudioPanel('pump'),
            ),
          ] else if (tool.name == 'DJ Blend') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              premium: true,
              selected: _audioPanel == 'blend',
              onTap: () => _toggleAudioPanel('blend'),
            ),
          ] else if (tool.name == 'Audio Split') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              onTap: _audioSplit,
            ),
          ] else if (tool.name == 'Voice Enhance') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _audioPanel == 'voice',
              onTap: () => _toggleAudioPanel('voice'),
            ),
          ] else if (tool.name == 'Noise Reduce') ...<Widget>[
            _DockTile(
              icon: tool.icon,
              label: tool.name,
              selected: _audioPanel == 'noise',
              onTap: () => _toggleAudioPanel('noise'),
            ),
          ] else
            _toolTile(tool),
      ];
    }
    if (_tab == 4) {
      // AI Studio (M4): the door, Match This Edit, Best
      // Thumbnail and Background Jobs are real; Brush Tracker
      // and Object Remover stay placeholder tiles until the
      // Round 4 brains verify.
      final List<EditorTool> tools = kEditorTabs[_tab].tools;
      return <Widget>[
        _DockTile(
          icon: Icons.key_outlined,
          label: 'Connect AI',
          selected: _aiPanel == 'connect',
          onTap: () => _toggleAiPanel('connect'),
        ),
        const SizedBox(width: 6),
        _DockTile(
          icon: Icons.movie_filter_outlined,
          label: 'Match This Edit',
          premium: true,
          selected: _aiPanel == 'match',
          onTap: () => _toggleAiPanel('match'),
        ),
        const SizedBox(width: 6),
        _DockTile(
          icon: Icons.psychology_outlined,
          label: 'AI Edit Session',
          premium: true,
          selected: _aiPanel == 'session',
          onTap: () => _toggleAiPanel('session'),
        ),
        const SizedBox(width: 6),
        _toolTile(tools[2]),
        const SizedBox(width: 6),
        _toolTile(tools[3]),
        const SizedBox(width: 6),
        _DockTile(
          icon: tools[4].icon,
          label: tools[4].name,
          // Best Thumbnail is Free — it wore a Pass badge it
          // should not have (audit F3); it is not one of the
          // five gated features.
          selected: _aiPanel == 'thumb',
          onTap: () => _toggleAiPanel('thumb'),
        ),
        const SizedBox(width: 6),
        _DockTile(
          icon: Icons.work_outline,
          label: 'Background Jobs',
          selected: _aiPanel == 'jobs',
          onTap: () => _toggleAiPanel('jobs'),
        ),
      ];
    }
    return <Widget>[
      for (final EditorTool tool in kEditorTabs[_tab].tools)
        _toolTile(tool),
    ];
  }

  /// One not-yet-runnable tool as a strip tile. Since the
  /// strip honesty sweep (2026-12-05) the only tiles that
  /// reach here are the two AI Studio brains still in
  /// training, and each carries its own plain-words reason
  /// (EditorTool.note) — the tap explains what the feature is
  /// waiting for instead of promising a milestone.
  Widget _toolTile(EditorTool tool) {
    return _DockTile(
      icon: tool.icon,
      label: tool.name,
      premium: tool.premium,
      onTap: () => _showSnack(
        context,
        tool.note ?? '${tool.name} is not available in this build',
      ),
    );
  }

  // ------------------------------------------------------------------
  // Photo Editor (Phase 6): the layer workspace. The document
  // lives in _photoDoc (mirrored to widget.project.photoDoc on
  // every commit); the stage preview and the export are the
  // SAME native composite at different canvas sizes.
  // ------------------------------------------------------------------

  String _newPhotoLayerId() =>
      'pl${DateTime.now().microsecondsSinceEpoch}';

  /// The pixel size of an image file, decoded through the
  /// Flutter image codec (no native probe needed for stills).
  Future<Size?> _probeImageSize(String path) async {
    try {
      final Uint8List bytes = await File(path).readAsBytes();
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      final ui.FrameInfo frame = await codec.getNextFrame();
      final Size size = Size(
        frame.image.width.toDouble(),
        frame.image.height.toDouble(),
      );
      frame.image.dispose();
      codec.dispose();
      return size;
    } catch (_) {
      return null;
    }
  }

  /// Builds the one-layer document for a photo project saved
  /// before the layer editor (see _prepareAndLoad).
  Future<void> _migratePhotoDoc() async {
    final String? path = widget.project.sourceVideoPath;
    if (path == null) return;
    final Size? size = await _probeImageSize(path);
    if (!mounted) return;
    final List<PhotoLayer> layers = <PhotoLayer>[
      PhotoLayer(
        id: _newPhotoLayerId(),
        name: 'Photo',
        type: 'image',
        sourcePath: path,
        sizeA: 1.0,
      ),
    ];
    if (!_grade.isNeutral) {
      layers.add(PhotoLayer(
        id: _newPhotoLayerId(),
        name: 'Adjustment',
        type: 'adjustment',
        grade: _grade,
      ));
    }
    setState(() {
      _photoDoc = PhotoDoc(
        canvasWidth: (size?.width ?? 1024).round(),
        canvasHeight: (size?.height ?? 1024).round(),
        layers: layers,
      );
    });
  }

  PhotoLayer? get _selectedPhotoLayer {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return null;
    for (final PhotoLayer layer in doc.layers) {
      if (layer.id == _selectedLayerId) return layer;
    }
    return null;
  }

  int _photoLayerIndex(String id) {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return -1;
    for (int i = 0; i < doc.layers.length; i++) {
      if (doc.layers[i].id == id) return i;
    }
    return -1;
  }

  /// Commits the live document: the CURRENT project state is
  /// pushed as the undo point first (the project still holds
  /// the pre-edit document at that moment), then the new
  /// document is mirrored, persisted and re-rendered. Every
  /// discrete photo edit funnels through here, so one Undo
  /// reverses one photo edit.
  void _commitPhotoDoc() {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return;
    _pushHistory();
    widget.project.photoDoc = doc;
    widget.store.update(widget.project);
    _schedulePhotoPreview();
    if (mounted) setState(() {});
  }

  /// Replaces one layer (by id) with [next] in the live
  /// document WITHOUT committing — callers commit (discrete
  /// edits) or keep mutating (drags, which commit on release).
  void _setPhotoLayer(PhotoLayer next) {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return;
    final int index = _photoLayerIndex(next.id);
    if (index < 0) return;
    final List<PhotoLayer> layers = List<PhotoLayer>.of(doc.layers);
    layers[index] = next;
    _photoDoc = doc.copyWith(layers: layers);
  }

  void _schedulePhotoPreview() {
    _photoPreviewTimer?.cancel();
    _photoPreviewTimer = Timer(const Duration(milliseconds: 120), () {
      _photoPreviewTimer = null;
      _renderPhotoPreview();
    });
  }

  /// Renders the composite preview at <=1024 px on the long
  /// edge. A signature of the document gates re-renders, and a
  /// sequence number drops stale results.
  Future<void> _renderPhotoPreview() async {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null || !mounted) return;
    final String key = jsonEncode(doc.toJson());
    if (key == _photoPreviewKey && _photoPreviewPath != null) return;
    final int seq = ++_photoRenderSeq;
    final double scale = math.min(
      1.0,
      1024.0 / math.max(doc.canvasWidth, doc.canvasHeight),
    );
    final int w = math.max(2, (doc.canvasWidth * scale).round());
    final int h = math.max(2, (doc.canvasHeight * scale).round());
    setState(() {
      _photoPreviewBusy = true;
    });
    try {
      final List<PhotoCompositeLayer> spec =
          await _photoSpecLayers(doc, w, h);
      final Directory tmp = await getTemporaryDirectory();
      // A UNIQUE path per render is load-bearing: the stage's
      // Image.file is served by Flutter's path-keyed image
      // cache, so overwriting one fixed preview file forever
      // (the old behaviour) left the FIRST composite on screen
      // no matter how the document changed — sliders moved and
      // "nothing happened". The render sequence in the name
      // makes every composite a new image; the superseded file
      // is evicted and deleted below.
      final String out = '${tmp.path}/vydra_photo_preview_'
          '${widget.project.id}_$seq.png';
      await compositePhotoNative(
        canvasWidth: w,
        canvasHeight: h,
        backgroundArgb: doc.backgroundArgb,
        layers: spec,
        outputPath: out,
        format: 'png',
      );
      if (!mounted || seq != _photoRenderSeq) {
        // A newer render superseded this one while it worked;
        // its file is already orphaned — remove it.
        try {
          await File(out).delete();
        } catch (_) {}
        return;
      }
      final String? previous = _photoPreviewPath;
      setState(() {
        _photoPreviewPath = out;
        _photoPreviewKey = key;
        _photoPreviewBusy = false;
      });
      if (previous != null && previous != out) {
        await FileImage(File(previous)).evict();
        try {
          await File(previous).delete();
        } catch (_) {}
      }
      if (_showMask) _refreshMaskOverlay();
    } catch (_) {
      if (!mounted || seq != _photoRenderSeq) return;
      setState(() {
        _photoPreviewBusy = false;
      });
    }
  }

  /// The compositor spec for [doc] at a [w] x [h] render:
  /// visible layers bottom-to-top; text and shape layers are
  /// rasterized to full-canvas PNGs by Dart (fonts live in
  /// Flutter) with their transform baked in; adjustment layers
  /// carry their grade LUT; masks ride as rasterized PNGs.
  Future<List<PhotoCompositeLayer>> _photoSpecLayers(
    PhotoDoc doc,
    int w,
    int h,
  ) async {
    final List<PhotoCompositeLayer> spec = <PhotoCompositeLayer>[];
    for (final PhotoLayer layer in doc.layers) {
      if (!layer.visible) continue;
      String? maskPath;
      if (layer.hasMask) {
        maskPath = await _rasterizeMaskPng(layer, w, h);
      }
      switch (layer.type) {
        case 'image':
          if (layer.sourcePath == null) continue;
          spec.add(PhotoCompositeLayer(
            kind: 'image',
            path: layer.sourcePath,
            opacity: layer.opacity,
            blendMode: layer.blendMode,
            maskPath: maskPath,
            maskInverted: layer.maskInverted,
            cx: layer.cx,
            cy: layer.cy,
            widthFrac: layer.sizeA,
            rotationDeg: layer.rotationDeg,
            flipH: layer.flipH,
            flipV: layer.flipV,
          ));
        case 'solid':
          spec.add(PhotoCompositeLayer(
            kind: 'solid',
            colorArgb: layer.colorArgb ?? 0xFF000000,
            opacity: layer.opacity,
            blendMode: layer.blendMode,
            maskPath: maskPath,
            maskInverted: layer.maskInverted,
          ));
        case 'adjustment':
          final GradeSettings grade = layer.grade ?? const GradeSettings();
          if (grade.isNeutral) continue;
          spec.add(PhotoCompositeLayer(
            kind: 'adjustment',
            lutCube: buildGradeLut(grade),
            lutSize: kGradeLutSize,
          ));
        case 'text':
        case 'shape':
          final String? png = await _rasterizeLayerPng(layer, w, h);
          if (png == null) continue;
          spec.add(PhotoCompositeLayer(
            kind: 'image',
            path: png,
            opacity: layer.opacity,
            blendMode: layer.blendMode,
            maskPath: maskPath,
            maskInverted: layer.maskInverted,
          ));
      }
    }
    return spec;
  }

  /// Rasterizes a text or shape layer to a full-canvas
  /// transparent PNG at [w] x [h], transform baked in. Cached
  /// in the temp dir by a signature of the layer + size.
  Future<String?> _rasterizeLayerPng(PhotoLayer layer, int w, int h) async {
    final String sig = '${layer.id}|${layer.type}|${layer.text}|'
        '${layer.colorArgb}|${layer.bold}|${layer.shapeKind}|'
        '${layer.sizeA}|${layer.sizeB}|${layer.cx}|${layer.cy}|'
        '${layer.rotationDeg}|${layer.flipH}|${layer.flipV}|${w}x$h';
    final Directory tmp = await getTemporaryDirectory();
    final String path =
        '${tmp.path}/vydra_layer_${sig.hashCode.abs()}.png';
    if (await File(path).exists()) return path;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    final double cxPx = layer.cx * w;
    final double cyPx = layer.cy * h;
    canvas.translate(cxPx, cyPx);
    canvas.rotate(layer.rotationDeg * math.pi / 180.0);
    canvas.scale(layer.flipH ? -1.0 : 1.0, layer.flipV ? -1.0 : 1.0);
    if (layer.type == 'shape') {
      final Paint paint = Paint()
        ..color = Color(layer.colorArgb ?? 0xFFFFFFFF)
        ..style = PaintingStyle.fill;
      final Rect rect = Rect.fromCenter(
        center: Offset.zero,
        width: layer.sizeA * w,
        height: layer.sizeB * h,
      );
      if (layer.shapeKind == 'ellipse') {
        canvas.drawOval(rect, paint);
      } else {
        canvas.drawRect(rect, paint);
      }
    } else {
      final double fontSize = layer.sizeA * h;
      final TextPainter painter = TextPainter(
        text: TextSpan(
          text: layer.text ?? '',
          style: TextStyle(
            color: Color(layer.colorArgb ?? 0xFFFFFFFF),
            fontSize: fontSize,
            fontWeight: layer.bold ? FontWeight.bold : FontWeight.normal,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: TextAlign.center,
      )..layout();
      painter.paint(
        canvas,
        Offset(-painter.width / 2, -painter.height / 2),
      );
    }
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(w, h);
    final ByteData? data =
        await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    if (data == null) return null;
    await File(path).writeAsBytes(data.buffer.asUint8List(), flush: true);
    return path;
  }

  /// Rasterizes a layer's mask strokes to a canvas-sized PNG
  /// (white paint on transparency; the compositor reads the
  /// ALPHA as the reveal amount). Erase strokes cut back with
  /// BlendMode.clear inside a saveLayer. Cached by signature.
  Future<String?> _rasterizeMaskPng(PhotoLayer layer, int w, int h) async {
    final String sig = '${layer.id}|mask|'
        '${layer.maskStrokes.map((PhotoMaskStroke s) => '${s.erase}:${s.size}:${s.softness}:${s.opacity}:${s.points.length}:${s.points.isEmpty ? 0 : s.points.last}').join(';')}'
        '|${w}x$h';
    final Directory tmp = await getTemporaryDirectory();
    final String path =
        '${tmp.path}/vydra_mask_${sig.hashCode.abs()}.png';
    if (await File(path).exists()) return path;
    final ui.PictureRecorder recorder = ui.PictureRecorder();
    final Canvas canvas = Canvas(recorder);
    canvas.saveLayer(
      Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
      Paint(),
    );
    for (final PhotoMaskStroke stroke in layer.maskStrokes) {
      if (stroke.points.length < 2) continue;
      final Paint paint = Paint()
        ..color = stroke.erase
            ? const Color(0xFF000000)
            : Color.fromRGBO(255, 255, 255, stroke.opacity)
        ..blendMode = stroke.erase ? BlendMode.clear : BlendMode.srcOver
        ..strokeWidth = stroke.size * w
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round
        ..style = PaintingStyle.stroke;
      if (stroke.softness > 0.02) {
        paint.maskFilter = MaskFilter.blur(
          BlurStyle.normal,
          stroke.softness * stroke.size * w * 0.5,
        );
      }
      final Path path2 = Path();
      path2.moveTo(stroke.points[0] * w, stroke.points[1] * h);
      for (int i = 2; i + 1 < stroke.points.length; i += 2) {
        path2.lineTo(stroke.points[i] * w, stroke.points[i + 1] * h);
      }
      canvas.drawPath(path2, paint);
      if (stroke.points.length == 2) {
        // A lone tap paints a dot.
        canvas.drawCircle(
          Offset(stroke.points[0] * w, stroke.points[1] * h),
          stroke.size * w / 2,
          paint..style = PaintingStyle.fill,
        );
      }
    }
    canvas.restore();
    final ui.Picture picture = recorder.endRecording();
    final ui.Image image = await picture.toImage(w, h);
    final ByteData? data =
        await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    picture.dispose();
    if (data == null) return null;
    await File(path).writeAsBytes(data.buffer.asUint8List(), flush: true);
    return path;
  }

  // ---------------------------------------------------------------
  // Photo stage: the composite, the selected layer's frame, and
  // the transform gestures (drag moves, pinch scales + rotates).
  // ---------------------------------------------------------------

  /// The displayed canvas rectangle inside a stage box of
  /// [box] size: the canvas aspect, contain-fitted and centred.
  Rect _photoCanvasRect(Size box) {
    final PhotoDoc doc = _photoDoc!;
    final double aspect = doc.aspect;
    double cw = box.width;
    double ch = cw / aspect;
    if (ch > box.height) {
      ch = box.height;
      cw = ch * aspect;
    }
    return Rect.fromLTWH(
      (box.width - cw) / 2,
      (box.height - ch) / 2,
      cw,
      ch,
    );
  }

  /// The selected layer's on-canvas bounds (canvas fractions):
  /// centre + size per type, as an axis-aligned rect — the
  /// frame the stage draws (rotation shows in the composite).
  Rect _photoLayerBounds(PhotoLayer layer, PhotoDoc doc) {
    double lw;
    double lh;
    switch (layer.type) {
      case 'image':
        lw = layer.sizeA;
        lh = lw;
        final String? src = layer.sourcePath;
        if (src != null) {
          final Size? size = _photoImageSizes[src];
          if (size != null && size.width > 0) {
            lh = lw * (size.height / size.width) / doc.aspect;
          }
        }
      case 'text':
        lw = layer.sizeA * 3.0;
        lh = layer.sizeA;
      case 'shape':
        lw = layer.sizeA;
        lh = layer.sizeB;
      default:
        lw = 1.0;
        lh = 1.0;
    }
    return Rect.fromCenter(
      center: Offset(layer.cx, layer.cy),
      width: lw,
      height: lh,
    );
  }

  /// Decoded sizes of layer images, learned as layers are added
  /// (the stage frame's aspect for image layers).
  final Map<String, Size> _photoImageSizes = <String, Size>{};

  Future<void> _learnPhotoImageSize(String path) async {
    if (_photoImageSizes.containsKey(path)) return;
    final Size? size = await _probeImageSize(path);
    if (size != null && mounted) {
      setState(() {
        _photoImageSizes[path] = size;
      });
    }
  }

  Widget _buildPhotoDocStage() {
    final PhotoDoc doc = _photoDoc!;
    final PhotoLayer? selected = _selectedPhotoLayer;
    // Hold-to-compare shows the bottom photo layer's raw
    // image — the "before" of the whole stack.
    String? bottomImagePath;
    for (final PhotoLayer layer in doc.layers) {
      if (layer.type == 'image' && layer.sourcePath != null) {
        bottomImagePath = layer.sourcePath;
        break;
      }
    }
    final bool comparing = _photoComparing && bottomImagePath != null;
    final bool maskMode = _tab == 2 &&
        _photoPanel == 'mask' &&
        selected != null &&
        selected.type != 'adjustment';
    final bool transformable = selected != null &&
        !selected.locked &&
        selected.visible &&
        (selected.type == 'image' ||
            selected.type == 'text' ||
            selected.type == 'shape');
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size box = Size(constraints.maxWidth, constraints.maxHeight);
        final Rect rect = _photoCanvasRect(box);
        return Stack(
          children: <Widget>[
            Positioned.fromRect(
              rect: rect,
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  // Checkerboard behind transparency.
                  const CustomPaint(painter: _CheckerboardPainter()),
                  if (comparing)
                    Image.file(
                      File(bottomImagePath!),
                      fit: BoxFit.contain,
                      errorBuilder: (BuildContext context, Object error,
                          StackTrace? stackTrace) {
                        return const SizedBox.shrink();
                      },
                    )
                  else if (_photoPreviewPath != null)
                    Image.file(
                      File(_photoPreviewPath!),
                      fit: BoxFit.fill,
                      gaplessPlayback: true,
                      errorBuilder: (BuildContext context, Object error,
                          StackTrace? stackTrace) {
                        return const SizedBox.shrink();
                      },
                    ),
                  if (_photoPreviewBusy && _photoPreviewPath == null)
                    const Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  if (selected != null && selected.visible)
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _LayerFramePainter(
                          bounds: _photoLayerBounds(selected, doc),
                          rotationDeg: selected.rotationDeg,
                        ),
                      ),
                    ),
                  if (_showMask &&
                      selected != null &&
                      selected.hasMask &&
                      _maskOverlayPath != null &&
                      _maskOverlayLayerId == selected.id)
                    Positioned.fill(
                      child: Opacity(
                        opacity: 0.55,
                        child: ColorFiltered(
                          colorFilter: const ColorFilter.mode(
                            Color(0xFFFF3B30),
                            BlendMode.srcIn,
                          ),
                          child: Image.file(
                            File(_maskOverlayPath!),
                            fit: BoxFit.fill,
                            gaplessPlayback: true,
                          ),
                        ),
                      ),
                    ),
                  if (_maskStrokePoints != null)
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _MaskStrokePainter(
                          points: _maskStrokePoints!,
                          sizeFrac: _maskBrushSize,
                          erase: _maskErase,
                        ),
                      ),
                    ),
                  if (maskMode)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (DragStartDetails details) =>
                            _maskPanStart(details, rect.size),
                        onPanUpdate: (DragUpdateDetails details) =>
                            _maskPanUpdate(details, rect.size),
                        onPanEnd: _maskPanEnd,
                      ),
                    )
                  else if (transformable)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onScaleStart: _photoScaleStart,
                        onScaleUpdate: (ScaleUpdateDetails details) =>
                            _photoScaleUpdate(details, rect.size),
                        onScaleEnd: _photoScaleEnd,
                      ),
                    ),
                  if (_photoCropArmed && _cropDraft != null) ...<Widget>[
                    Positioned.fill(
                      child: CustomPaint(
                        painter: _CropOverlayPainter(_cropDraft!),
                      ),
                    ),
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onPanStart: (DragStartDetails details) =>
                            _cropPanStart(details, rect.size),
                        onPanUpdate: (DragUpdateDetails details) =>
                            _cropPanUpdate(details, rect.size),
                        onPanEnd: _cropPanEnd,
                      ),
                    ),
                    Positioned(
                      top: 8,
                      right: 8,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          GestureDetector(
                            onTap: _cancelCrop,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: VydraColors.glassSurface,
                                borderRadius: BorderRadius.circular(16),
                                border:
                                    Border.all(color: VydraColors.border),
                              ),
                              child: const Text(
                                'Cancel',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: VydraColors.textSecondary,
                                ),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          GestureDetector(
                            onTap: _applyCrop,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 7,
                              ),
                              decoration: BoxDecoration(
                                color: VydraColors.glassSelected,
                                borderRadius: BorderRadius.circular(16),
                                border:
                                    Border.all(color: VydraColors.silver),
                              ),
                              child: const Text(
                                'Done',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: VydraColors.silver,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (bottomImagePath != null &&
                      !maskMode &&
                      !_photoCropArmed)
                    Positioned(
                      bottom: 8,
                      right: 8,
                      child: GestureDetector(
                        onTapDown: (_) {
                          setState(() {
                            _photoComparing = true;
                          });
                        },
                        onTapUp: (_) {
                          setState(() {
                            _photoComparing = false;
                          });
                        },
                        onTapCancel: () {
                          setState(() {
                            _photoComparing = false;
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: VydraColors.glassSurface,
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(color: VydraColors.border),
                          ),
                          child: Text(
                            comparing ? 'Original' : 'Hold to compare',
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: VydraColors.textSecondary,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
            if (_photoPreviewBusy && _photoPreviewPath != null)
              const Positioned(
                right: 10,
                top: 10,
                child: SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
          ],
        );
      },
    );
  }

  // The transform gesture session: the layer's transform when
  // the gesture began; updates rewrite the live document (the
  // frame follows at once, the composite re-renders throttled),
  // and the release commits ONE history entry.
  PhotoLayer? _photoDragBase;
  Offset _photoDragStartFocal = Offset.zero;

  void _photoScaleStart(ScaleStartDetails details) {
    _photoDragBase = _selectedPhotoLayer;
    _photoDragStartFocal = details.localFocalPoint;
  }

  void _photoScaleUpdate(ScaleUpdateDetails details, Size canvasPx) {
    final PhotoLayer? base = _photoDragBase;
    if (base == null || canvasPx.width <= 0) return;
    final Offset delta = details.localFocalPoint - _photoDragStartFocal;
    PhotoLayer next = base.copyWith(
      cx: (base.cx + delta.dx / canvasPx.width).clamp(0.0, 1.0).toDouble(),
      cy: (base.cy + delta.dy / canvasPx.height).clamp(0.0, 1.0).toDouble(),
    );
    if (details.scale != 1.0) {
      if (base.type == 'shape') {
        next = next.copyWith(
          sizeA: (base.sizeA * details.scale).clamp(0.02, 2.0).toDouble(),
          sizeB: (base.sizeB * details.scale).clamp(0.02, 2.0).toDouble(),
        );
      } else {
        next = next.copyWith(
          sizeA: (base.sizeA * details.scale).clamp(0.02, 2.0).toDouble(),
        );
      }
    }
    if (details.rotation != 0.0) {
      next = next.copyWith(
        rotationDeg: base.rotationDeg + details.rotation * 180.0 / math.pi,
      );
    }
    setState(() {
      _setPhotoLayer(next);
    });
    _schedulePhotoPreview();
  }

  void _photoScaleEnd(ScaleEndDetails details) {
    if (_photoDragBase == null) return;
    _photoDragBase = null;
    _commitPhotoDoc();
  }

  // ---------------------------------------------------------------
  // Canvas crop (Phase 6d): while armed, the stage is the crop
  // tool — drag inside the rectangle to move it, drag its
  // bottom-right handle to resize, drag outside to draw a new
  // one. Done commits the rectangle to the document; the crop
  // itself is applied at export.
  // ---------------------------------------------------------------

  void _armCrop() {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return;
    setState(() {
      _photoCropArmed = true;
      _cropDraft = doc.cropRect != null
          ? List<double>.of(doc.cropRect!)
          : <double>[0.0, 0.0, 1.0, 1.0];
    });
  }

  void _cancelCrop() {
    setState(() {
      _photoCropArmed = false;
      _cropDraft = null;
      _cropDragMode = null;
    });
  }

  void _applyCrop() {
    final List<double>? draft = _cropDraft;
    if (draft == null) return;
    final bool full = draft[0] <= 0.001 &&
        draft[1] <= 0.001 &&
        draft[2] >= 0.999 &&
        draft[3] >= 0.999;
    setState(() {
      _photoCropArmed = false;
      _cropDraft = null;
      _cropDragMode = null;
      _photoDoc = full
          ? _photoDoc!.copyWith(clearCrop: true)
          : _photoDoc!.copyWith(cropRect: draft);
    });
    _commitPhotoDoc();
  }

  void _cropPanStart(DragStartDetails details, Size canvasPx) {
    final List<double>? draft = _cropDraft;
    if (draft == null || canvasPx.width <= 0) return;
    final double x = details.localPosition.dx / canvasPx.width;
    final double y = details.localPosition.dy / canvasPx.height;
    _cropDragStart = Offset(x, y);
    _cropDragBase = List<double>.of(draft);
    final double handleX = draft[2];
    final double handleY = draft[3];
    final double hx = (x - handleX).abs() * canvasPx.width;
    final double hy = (y - handleY).abs() * canvasPx.height;
    if (hx < 28 && hy < 28) {
      _cropDragMode = 'resize';
    } else if (x >= draft[0] && x <= draft[2] && y >= draft[1] &&
        y <= draft[3]) {
      _cropDragMode = 'move';
    } else {
      _cropDragMode = 'draw';
      setState(() {
        _cropDraft = <double>[x, y, x, y];
      });
    }
  }

  void _cropPanUpdate(DragUpdateDetails details, Size canvasPx) {
    final List<double>? base = _cropDragBase;
    final String? mode = _cropDragMode;
    if (base == null || mode == null || canvasPx.width <= 0) return;
    final double x =
        (details.localPosition.dx / canvasPx.width).clamp(0.0, 1.0);
    final double y =
        (details.localPosition.dy / canvasPx.height).clamp(0.0, 1.0);
    setState(() {
      switch (mode) {
        case 'resize':
          _cropDraft = <double>[
            base[0],
            base[1],
            math.max(base[0] + 0.05, x),
            math.max(base[1] + 0.05, y),
          ];
        case 'move':
          final double w = base[2] - base[0];
          final double h = base[3] - base[1];
          final double nx =
              (base[0] + x - _cropDragStart.dx).clamp(0.0, 1.0 - w);
          final double ny =
              (base[1] + y - _cropDragStart.dy).clamp(0.0, 1.0 - h);
          _cropDraft = <double>[nx, ny, nx + w, ny + h];
        case 'draw':
          _cropDraft = <double>[
            math.min(_cropDragStart.dx, x),
            math.min(_cropDragStart.dy, y),
            math.max(_cropDragStart.dx, x),
            math.max(_cropDragStart.dy, y),
          ];
      }
    });
  }

  void _cropPanEnd(DragEndDetails details) {
    _cropDragMode = null;
    _cropDragBase = null;
  }

  // ---------------------------------------------------------------
  // Layer masks (Phase 6b): brush painting on the stage. A
  // stroke is collected in canvas fractions, thinned, rounded
  // and committed as ONE history entry; the compositor reads
  // the rasterized mask's alpha as the reveal amount.
  // ---------------------------------------------------------------

  double _r4(double v) => (v * 10000).round() / 10000;

  void _maskPanStart(DragStartDetails details, Size canvasPx) {
    if (canvasPx.width <= 0 || canvasPx.height <= 0) return;
    setState(() {
      _maskStrokePoints = <double>[
        _r4((details.localPosition.dx / canvasPx.width).clamp(0.0, 1.0)),
        _r4((details.localPosition.dy / canvasPx.height).clamp(0.0, 1.0)),
      ];
    });
  }

  void _maskPanUpdate(DragUpdateDetails details, Size canvasPx) {
    final List<double>? points = _maskStrokePoints;
    if (points == null || points.length < 2) return;
    final double x =
        (details.localPosition.dx / canvasPx.width).clamp(0.0, 1.0);
    final double y =
        (details.localPosition.dy / canvasPx.height).clamp(0.0, 1.0);
    final double dx = x - points[points.length - 2];
    final double dy = y - points[points.length - 1];
    if (dx * dx + dy * dy < 0.004 * 0.004) return;
    setState(() {
      points.add(_r4(x));
      points.add(_r4(y));
    });
  }

  void _maskPanEnd(DragEndDetails details) {
    final List<double>? points = _maskStrokePoints;
    final PhotoLayer? layer = _selectedPhotoLayer;
    setState(() {
      _maskStrokePoints = null;
    });
    if (points == null || points.length < 2 || layer == null) return;
    final PhotoMaskStroke stroke = PhotoMaskStroke(
      erase: _maskErase,
      size: _maskBrushSize,
      softness: _maskBrushSoftness,
      opacity: _maskBrushOpacity,
      points: points,
    );
    setState(() {
      _setPhotoLayer(layer.copyWith(
        maskStrokes: <PhotoMaskStroke>[...layer.maskStrokes, stroke],
      ));
    });
    _commitPhotoDoc();
    _refreshMaskOverlay();
  }

  /// Re-rasterizes the selected layer's mask for the Show-mask
  /// overlay, at the preview's render size.
  Future<void> _refreshMaskOverlay() async {
    final PhotoDoc? doc = _photoDoc;
    final PhotoLayer? layer = _selectedPhotoLayer;
    if (!_showMask || doc == null || layer == null || !layer.hasMask) {
      if (_maskOverlayPath != null && mounted) {
        setState(() {
          _maskOverlayPath = null;
          _maskOverlayLayerId = null;
        });
      }
      return;
    }
    final double scale = math.min(
      1.0,
      1024.0 / math.max(doc.canvasWidth, doc.canvasHeight),
    );
    final int w = math.max(2, (doc.canvasWidth * scale).round());
    final int h = math.max(2, (doc.canvasHeight * scale).round());
    final String? path = await _rasterizeMaskPng(layer, w, h);
    if (!mounted) return;
    setState(() {
      _maskOverlayPath = path;
      _maskOverlayLayerId = layer.id;
    });
  }

  Widget _buildPhotoMaskPanel() {
    final PhotoLayer? layer = _selectedPhotoLayer;
    if (layer == null || layer.type == 'adjustment') {
      return _aiCardShell(
        title: 'Mask brush',
        icon: Icons.brush,
        children: const <Widget>[
          Text(
            'Select a layer to paint its mask. Adjustment layers '
            'have no mask — they grade what is below them.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ],
      );
    }
    return _aiCardShell(
      title: 'Mask — ${layer.name}',
      icon: Icons.brush,
      children: <Widget>[
        Text(
          layer.hasMask
              ? 'Painted areas are where this layer SHOWS; '
                  'everything else is hidden. Erase cuts back. '
                  'The strokes are saved in the project.'
              : 'This layer has no mask yet — it shows in full. '
                  'Paint on the photo to reveal only the painted '
                  'areas; everything unpainted becomes hidden.',
          style: const TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            for (final ({String label, bool erase}) mode
                in <({String label, bool erase})>[
              (label: 'Paint', erase: false),
              (label: 'Erase', erase: true),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      _maskErase = mode.erase;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: _maskErase == mode.erase
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _maskErase == mode.erase
                            ? VydraColors.silver
                            : VydraColors.border,
                      ),
                    ),
                    child: Text(
                      mode.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _maskErase == mode.erase
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
            const Spacer(),
            const Text(
              'Show mask',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
            Switch(
              value: _showMask,
              onChanged: (bool v) {
                setState(() {
                  _showMask = v;
                });
                _refreshMaskOverlay();
              },
            ),
          ],
        ),
        _photoSliderRow(
          'Brush size',
          _maskBrushSize * 100,
          2,
          60,
          '${(_maskBrushSize * 100).round()}%',
          (double v) {
            setState(() {
              _maskBrushSize = v / 100;
            });
          },
        ),
        _photoSliderRow(
          'Softness',
          _maskBrushSoftness * 100,
          0,
          100,
          '${(_maskBrushSoftness * 100).round()}%',
          (double v) {
            setState(() {
              _maskBrushSoftness = v / 100;
            });
          },
        ),
        _photoSliderRow(
          'Strength',
          _maskBrushOpacity * 100,
          10,
          100,
          '${(_maskBrushOpacity * 100).round()}%',
          (double v) {
            setState(() {
              _maskBrushOpacity = v / 100;
            });
          },
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: GlassButton.icon(
                onPressed: layer.hasMask
                    ? () {
                        setState(() {
                          _setPhotoLayer(layer.copyWith(
                            maskInverted: !layer.maskInverted,
                          ));
                        });
                        _commitPhotoDoc();
                      }
                    : null,
                icon: const Icon(Icons.flip, size: 16),
                label: Text(
                  layer.maskInverted ? 'Un-invert mask' : 'Invert mask',
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GlassButton.icon(
                onPressed: layer.hasMask
                    ? () {
                        setState(() {
                          _setPhotoLayer(layer.copyWith(
                            maskStrokes: const <PhotoMaskStroke>[],
                            maskInverted: false,
                          ));
                        });
                        _commitPhotoDoc();
                        _refreshMaskOverlay();
                      }
                    : null,
                icon: const Icon(Icons.clear, size: 16),
                label: const Text('Clear mask'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------
  // Photo strip + panels.
  // ---------------------------------------------------------------

  void _togglePhotoPanel(String panel) {
    HapticFeedback.selectionClick();
    setState(() {
      _photoPanel = _photoPanel == panel ? null : panel;
    });
  }

  List<Widget> _photoStripTiles() {
    final PhotoLayer? selected = _selectedPhotoLayer;
    switch (_tab) {
      case 0:
        return <Widget>[
          _DockTile(
            icon: Icons.layers,
            label: 'Layers',
            selected: _photoPanel == 'layers',
            onTap: () => _togglePhotoPanel('layers'),
          ),
          _DockTile(
            icon: Icons.add_photo_alternate_outlined,
            label: 'Add Photo',
            onTap: _photoAddPhotoLayer,
          ),
          _DockTile(
            icon: Icons.text_fields,
            label: 'Add Text',
            onTap: _photoAddTextLayer,
          ),
          _DockTile(
            icon: Icons.shape_line_outlined,
            label: 'Add Shape',
            onTap: _photoAddShapeLayer,
          ),
          _DockTile(
            icon: Icons.format_color_fill,
            label: 'Add Solid',
            onTap: _photoAddSolidLayer,
          ),
          _DockTile(
            icon: Icons.exposure_outlined,
            label: 'Double Exposure',
            selected: _photoPanel == 'double',
            onTap: () => _togglePhotoPanel('double'),
          ),
        ];
      case 1:
        return <Widget>[
          _DockTile(
            icon: Icons.tune,
            label: 'Add Adjustment',
            onTap: _photoAddAdjustmentLayer,
          ),
          _DockTile(
            icon: Icons.opacity,
            label: 'Layer Blend',
            selected: _photoPanel == 'adjust',
            onTap: selected == null
                ? null
                : () => _togglePhotoPanel('adjust'),
          ),
        ];
      case 2:
        return <Widget>[
          _DockTile(
            icon: Icons.brush,
            label: 'Mask Brush',
            selected: _photoPanel == 'mask',
            onTap: selected == null || selected.type == 'adjustment'
                ? null
                : () => _togglePhotoPanel('mask'),
          ),
        ];
      case 3:
        return <Widget>[
          _DockTile(
            icon: Icons.text_fields,
            label: 'Add Text',
            onTap: _photoAddTextLayer,
          ),
          _DockTile(
            icon: Icons.edit,
            label: 'Edit Text',
            selected: _photoPanel == 'text',
            onTap: selected?.type == 'text'
                ? () => _togglePhotoPanel('text')
                : null,
          ),
        ];
      case 4:
        return <Widget>[
          _DockTile(
            icon: Icons.aspect_ratio,
            label: 'Canvas',
            selected: _photoPanel == 'canvas',
            onTap: () => _togglePhotoPanel('canvas'),
          ),
        ];
      default:
        return const <Widget>[];
    }
  }

  Widget _buildPhotoPanel() {
    switch (_photoPanel) {
      case 'layers':
        return _buildLayersPanel();
      case 'adjust':
        return _buildPhotoAdjustPanel();
      case 'mask':
        return _buildPhotoMaskPanel();
      case 'text':
        return _buildPhotoTextPanel();
      case 'canvas':
        return _buildPhotoCanvasPanel();
      case 'double':
        return _buildDoubleExposurePanel();
      default:
        return const SizedBox.shrink();
    }
  }

  // ---------------------------------------------------------------
  // Layer creation.
  // ---------------------------------------------------------------

  void _insertPhotoLayer(PhotoLayer layer, {bool select = true}) {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return;
    setState(() {
      _photoDoc = doc.copyWith(
        layers: <PhotoLayer>[...doc.layers, layer],
      );
      if (select) _selectedLayerId = layer.id;
    });
    _commitPhotoDoc();
  }

  Future<void> _photoAddPhotoLayer() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      final String path = await _copyIntoMediaDir(picked.path);
      final Size? size = await _probeImageSize(path);
      if (size != null) _photoImageSizes[path] = size;
      final PhotoDoc? doc = _photoDoc;
      if (doc == null) return;
      // Fit inside the canvas: the width that makes the photo
      // cover the smaller dimension, capped at full width.
      double widthFrac = 1.0;
      if (size != null && size.width > 0) {
        final double imgAspect = size.width / size.height;
        if (imgAspect < doc.aspect) {
          widthFrac = (doc.aspect / imgAspect).clamp(0.1, 1.0).toDouble();
        }
      }
      _insertPhotoLayer(PhotoLayer(
        id: _newPhotoLayerId(),
        name: 'Photo ${doc.layers.where((PhotoLayer l) => l.type == 'image').length + 1}',
        type: 'image',
        sourcePath: path,
        sizeA: widthFrac,
      ));
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  Future<void> _photoAddTextLayer() async {
    final String? content = await _photoTextDialog(
      title: 'Add text layer',
      initial: '',
    );
    if (content == null || content.trim().isEmpty) return;
    _insertPhotoLayer(PhotoLayer(
      id: _newPhotoLayerId(),
      name: content.trim().length > 14
          ? '${content.trim().substring(0, 14)}…'
          : content.trim(),
      type: 'text',
      text: content.trim(),
      colorArgb: 0xFFFFFFFF,
      sizeA: 0.09,
    ));
    setState(() {
      _tab = 3;
      _photoPanel = 'text';
    });
  }

  Future<void> _photoAddShapeLayer() async {
    final String? kind = await showDialog<String>(
      context: context,
      builder: (BuildContext context) {
        return SimpleDialog(
          title: const Text('Add shape'),
          children: <Widget>[
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop('rect'),
              child: const Row(
                children: <Widget>[
                  Icon(Icons.rectangle_outlined, size: 20),
                  SizedBox(width: 10),
                  Text('Rectangle'),
                ],
              ),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop('ellipse'),
              child: const Row(
                children: <Widget>[
                  Icon(Icons.circle_outlined, size: 20),
                  SizedBox(width: 10),
                  Text('Ellipse'),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (kind == null) return;
    _insertPhotoLayer(PhotoLayer(
      id: _newPhotoLayerId(),
      name: kind == 'ellipse' ? 'Ellipse' : 'Rectangle',
      type: 'shape',
      shapeKind: kind,
      colorArgb: 0xFFFFFFFF,
      sizeA: 0.4,
      sizeB: 0.3,
    ));
  }

  Future<void> _photoAddSolidLayer() async {
    final int? color = await _photoColorDialog(
      title: 'Solid colour',
      initial: 0xFF3366CC,
    );
    if (color == null) return;
    _insertPhotoLayer(PhotoLayer(
      id: _newPhotoLayerId(),
      name: 'Solid',
      type: 'solid',
      colorArgb: color,
    ));
  }

  void _photoAddAdjustmentLayer() {
    _insertPhotoLayer(PhotoLayer(
      id: _newPhotoLayerId(),
      name: 'Adjustment',
      type: 'adjustment',
      grade: const GradeSettings(),
    ));
    setState(() {
      _tab = 1;
      _photoPanel = 'adjust';
    });
  }

  /// A text prompt dialog in the app's dialog style.
  Future<String?> _photoTextDialog({
    required String title,
    required String initial,
  }) {
    final TextEditingController controller =
        TextEditingController(text: initial);
    return showDialog<String>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: controller,
            autofocus: true,
            maxLines: 2,
            decoration: const InputDecoration(
              hintText: 'Type the text',
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () =>
                  Navigator.of(context).pop(controller.text),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }

  /// A small colour picker: a swatch grid plus the layer's
  /// current colour. Returns the ARGB int or null.
  Future<int?> _photoColorDialog({
    required String title,
    required int initial,
  }) {
    const List<int> palette = <int>[
      0xFFFFFFFF, 0xFF000000, 0xFFF44336, 0xFFFF9800, 0xFFFFEB3B,
      0xFF4CAF50, 0xFF2196F3, 0xFF9C27B0, 0xFFFF4081, 0xFF795548,
      0xFF607D8B, 0xFF3366CC, 0xFF00BCD4, 0xFF8BC34A, 0xFFFFC107,
      0xFF9E9E9E,
    ];
    return showDialog<int>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text(title),
          content: Wrap(
            spacing: 10,
            runSpacing: 10,
            children: <Widget>[
              for (final int color in palette)
                GestureDetector(
                  onTap: () => Navigator.of(context).pop(color),
                  child: Container(
                    width: 36,
                    height: 36,
                    decoration: BoxDecoration(
                      color: Color(color),
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: color == initial
                            ? VydraColors.silver
                            : VydraColors.border,
                        width: color == initial ? 2 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
          ],
        );
      },
    );
  }

  // ---------------------------------------------------------------
  // Layers panel.
  // ---------------------------------------------------------------

  Widget _buildLayersPanel() {
    final PhotoDoc doc = _photoDoc!;
    final List<PhotoLayer> topFirst =
        doc.layers.reversed.toList();
    return _aiCardShell(
      title: 'Layers',
      icon: Icons.layers,
      children: <Widget>[
        const Text(
          'Top of the list paints in front. Drag to reorder; '
          'tap a layer to select it, then drag it on the canvas '
          'or pinch to size it.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        if (topFirst.isEmpty)
          const Text(
            'No layers yet — add a photo to start.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          )
        else
          ReorderableListView(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            onReorder: (int oldIndex, int newIndex) {
              // Indices are in top-first space; convert to the
              // stored bottom-first order.
              final List<PhotoLayer> list =
                  List<PhotoLayer>.of(topFirst);
              final PhotoLayer moved = list.removeAt(oldIndex);
              if (newIndex > oldIndex) newIndex -= 1;
              list.insert(newIndex, moved);
              setState(() {
                _photoDoc = doc.copyWith(layers: list.reversed.toList());
              });
              _commitPhotoDoc();
            },
            children: <Widget>[
              for (int i = 0; i < topFirst.length; i++)
                _buildLayerRow(topFirst[i], i),
            ],
          ),
      ],
    );
  }

  Widget _buildLayerRow(PhotoLayer layer, int topIndex) {
    final bool selected = layer.id == _selectedLayerId;
    return Container(
      key: ValueKey<String>(layer.id),
      margin: const EdgeInsets.only(bottom: 6),
      decoration: BoxDecoration(
        color: selected
            ? VydraColors.glassSelected
            : VydraColors.surfaceFrosted,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: selected ? VydraColors.silver : VydraColors.border,
        ),
      ),
      child: Row(
        children: <Widget>[
          ReorderableDragStartListener(
            index: topIndex,
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 10),
              child: Icon(
                Icons.drag_handle,
                size: 18,
                color: VydraColors.textTertiary,
              ),
            ),
          ),
          _layerThumb(layer),
          const SizedBox(width: 8),
          Expanded(
            child: GestureDetector(
              onTap: () {
                setState(() {
                  _selectedLayerId = layer.id;
                });
                if (layer.type == 'image' && layer.sourcePath != null) {
                  _learnPhotoImageSize(layer.sourcePath!);
                }
              },
              onDoubleTap: () => _renamePhotoLayer(layer),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    layer.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight:
                          selected ? FontWeight.w600 : FontWeight.w500,
                      color: VydraColors.textPrimary,
                    ),
                  ),
                  Text(
                    '${_photoLayerTypeLabel(layer)} · '
                    '${(layer.opacity * 100).round()}%'
                    '${layer.blendMode != 'normal' ? ' · ${photoBlendLabel(layer.blendMode)}' : ''}'
                    '${layer.hasMask ? ' · mask' : ''}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: VydraColors.textTertiary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: Icon(
              layer.visible
                  ? Icons.visibility_outlined
                  : Icons.visibility_off_outlined,
              size: 19,
            ),
            color: VydraColors.textSecondary,
            tooltip: layer.visible ? 'Hide layer' : 'Show layer',
            onPressed: () {
              setState(() {
                _setPhotoLayer(layer.copyWith(visible: !layer.visible));
              });
              _commitPhotoDoc();
            },
          ),
          IconButton(
            icon: Icon(
              layer.locked ? Icons.lock_outline : Icons.lock_open_outlined,
              size: 18,
            ),
            color: layer.locked
                ? VydraColors.silver
                : VydraColors.textSecondary,
            tooltip: layer.locked ? 'Unlock layer' : 'Lock layer',
            onPressed: () {
              setState(() {
                _setPhotoLayer(layer.copyWith(locked: !layer.locked));
              });
              _commitPhotoDoc();
            },
          ),
          PopupMenuButton<String>(
            icon: const Icon(
              Icons.more_vert,
              size: 19,
              color: VydraColors.textSecondary,
            ),
            onSelected: (String action) =>
                _photoLayerAction(layer, action),
            itemBuilder: (BuildContext context) =>
                <PopupMenuEntry<String>>[
              const PopupMenuItem<String>(
                value: 'rename',
                child: Text('Rename'),
              ),
              if (layer.type == 'image')
                const PopupMenuItem<String>(
                  value: 'replace',
                  child: Text('Replace image…'),
                ),
              const PopupMenuItem<String>(
                value: 'duplicate',
                child: Text('Duplicate'),
              ),
              const PopupMenuItem<String>(
                value: 'flipH',
                child: Text('Flip horizontal'),
              ),
              const PopupMenuItem<String>(
                value: 'flipV',
                child: Text('Flip vertical'),
              ),
              const PopupMenuItem<String>(
                value: 'delete',
                child: Text('Delete layer'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _photoLayerTypeLabel(PhotoLayer layer) {
    switch (layer.type) {
      case 'image':
        return 'Photo';
      case 'text':
        return 'Text';
      case 'shape':
        return layer.shapeKind == 'ellipse' ? 'Ellipse' : 'Rectangle';
      case 'solid':
        return 'Solid';
      case 'adjustment':
        return 'Adjustment';
      default:
        return layer.type;
    }
  }

  Widget _layerThumb(PhotoLayer layer) {
    const double size = 40;
    Widget inner;
    switch (layer.type) {
      case 'image':
        inner = layer.sourcePath == null
            ? const Icon(Icons.image_outlined, size: 20)
            : Image.file(
                File(layer.sourcePath!),
                fit: BoxFit.cover,
                errorBuilder: (BuildContext context, Object error,
                    StackTrace? stackTrace) {
                  return const Icon(Icons.broken_image_outlined, size: 20);
                },
              );
      case 'text':
        inner = Center(
          child: Text(
            'T',
            style: TextStyle(
              fontSize: 20,
              fontWeight:
                  layer.bold ? FontWeight.bold : FontWeight.normal,
              color: Color(layer.colorArgb ?? 0xFFFFFFFF),
            ),
          ),
        );
      case 'shape':
        inner = Center(
          child: Container(
            width: 22,
            height: 16,
            decoration: BoxDecoration(
              color: Color(layer.colorArgb ?? 0xFFFFFFFF),
              borderRadius: layer.shapeKind == 'ellipse'
                  ? BorderRadius.circular(10)
                  : BorderRadius.circular(2),
            ),
          ),
        );
      case 'solid':
        inner = Container(color: Color(layer.colorArgb ?? 0xFF000000));
      case 'adjustment':
        inner = const Center(
          child: Icon(Icons.tune, size: 20, color: VydraColors.silver),
        );
      default:
        inner = const Icon(Icons.layers, size: 20);
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: SizedBox(width: size, height: size, child: inner),
    );
  }

  Future<void> _renamePhotoLayer(PhotoLayer layer) async {
    final String? name = await _photoTextDialog(
      title: 'Rename layer',
      initial: layer.name,
    );
    if (name == null || name.trim().isEmpty) return;
    setState(() {
      _setPhotoLayer(layer.copyWith(name: name.trim()));
    });
    _commitPhotoDoc();
  }

  Future<void> _photoLayerAction(PhotoLayer layer, String action) async {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return;
    switch (action) {
      case 'rename':
        await _renamePhotoLayer(layer);
      case 'replace':
        await _replacePhotoLayerImage(layer);
      case 'duplicate':
        final PhotoLayer copy = PhotoLayer(
          id: _newPhotoLayerId(),
          name: '${layer.name} copy',
          type: layer.type,
          visible: layer.visible,
          locked: false,
          opacity: layer.opacity,
          blendMode: layer.blendMode,
          cx: (layer.cx + 0.03).clamp(0.0, 1.0).toDouble(),
          cy: (layer.cy + 0.03).clamp(0.0, 1.0).toDouble(),
          rotationDeg: layer.rotationDeg,
          flipH: layer.flipH,
          flipV: layer.flipV,
          sizeA: layer.sizeA,
          sizeB: layer.sizeB,
          sourcePath: layer.sourcePath,
          text: layer.text,
          colorArgb: layer.colorArgb,
          bold: layer.bold,
          shapeKind: layer.shapeKind,
          grade: layer.grade,
          maskStrokes: layer.maskStrokes,
          maskInverted: layer.maskInverted,
        );
        final int index = _photoLayerIndex(layer.id);
        setState(() {
          final List<PhotoLayer> layers = List<PhotoLayer>.of(doc.layers);
          layers.insert(index + 1, copy);
          _photoDoc = doc.copyWith(layers: layers);
          _selectedLayerId = copy.id;
        });
        _commitPhotoDoc();
      case 'flipH':
        setState(() {
          _setPhotoLayer(layer.copyWith(flipH: !layer.flipH));
        });
        _commitPhotoDoc();
      case 'flipV':
        setState(() {
          _setPhotoLayer(layer.copyWith(flipV: !layer.flipV));
        });
        _commitPhotoDoc();
      case 'delete':
        setState(() {
          final List<PhotoLayer> layers = List<PhotoLayer>.of(doc.layers)
            ..removeWhere((PhotoLayer l) => l.id == layer.id);
          _photoDoc = doc.copyWith(layers: layers);
          if (_selectedLayerId == layer.id) {
            _selectedLayerId =
                layers.isEmpty ? null : layers.last.id;
          }
        });
        _commitPhotoDoc();
    }
  }

  /// Replace-image (Phase 6f extra, shipped with the layer
  /// system): swap an image layer's photo, keeping its
  /// transform, blend and mask.
  Future<void> _replacePhotoLayerImage(PhotoLayer layer) async {
    final XFile? picked = await _picker.pickImage(
      source: ImageSource.gallery,
    );
    if (picked == null) return;
    final String path = await _copyIntoMediaDir(picked.path);
    final Size? size = await _probeImageSize(path);
    if (size != null) _photoImageSizes[path] = size;
    setState(() {
      _setPhotoLayer(layer.copyWith(sourcePath: path));
    });
    _commitPhotoDoc();
  }

  // ---------------------------------------------------------------
  // Adjust panel: per-layer opacity + blend, and the selected
  // adjustment layer's grade sliders.
  // ---------------------------------------------------------------

  Widget _photoSliderRow(
    String label,
    double value,
    double min,
    double max,
    String valueText,
    ValueChanged<double> onChanged, {
    ValueChanged<double>? onChangeEnd,
  }) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 92,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.clamp(min, max).toDouble(),
            min: min,
            max: max,
            onChanged: onChanged,
            onChangeEnd: onChangeEnd,
          ),
        ),
        SizedBox(
          width: 52,
          child: Text(
            valueText,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textPrimary,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPhotoAdjustPanel() {
    final PhotoLayer? layer = _selectedPhotoLayer;
    if (layer == null) {
      return _aiCardShell(
        title: 'Adjust',
        icon: Icons.tune,
        children: const <Widget>[
          Text(
            'Select a layer first (Layers tab).',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ],
      );
    }
    return _aiCardShell(
      title: 'Adjust — ${layer.name}',
      icon: Icons.tune,
      children: <Widget>[
        if (layer.type == 'adjustment') ...<Widget>[
          const Text(
            'An adjustment layer grades everything BELOW it in '
            'the stack, at its position — layers above it are '
            'not affected.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          ..._adjustmentSliders(layer),
        ] else ...<Widget>[
          _photoSliderRow(
            'Opacity',
            layer.opacity * 100,
            0,
            100,
            '${(layer.opacity * 100).round()}%',
            (double v) {
              setState(() {
                _setPhotoLayer(layer.copyWith(opacity: v / 100));
              });
              _schedulePhotoPreview();
            },
            onChangeEnd: (_) => _commitPhotoDoc(),
          ),
          const SizedBox(height: 4),
          const Text(
            'Blend mode',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final String mode in kPhotoBlendModes)
                GestureDetector(
                  onTap: () {
                    setState(() {
                      _setPhotoLayer(layer.copyWith(blendMode: mode));
                    });
                    _commitPhotoDoc();
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: layer.blendMode == mode
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: layer.blendMode == mode
                            ? VydraColors.silver
                            : VydraColors.border,
                      ),
                    ),
                    child: Text(
                      photoBlendLabel(mode),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: layer.blendMode == mode
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Blend modes mix this layer with everything below '
            'it. Add an adjustment layer to grade the stack.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
      ],
    );
  }

  /// The 12 LUT-backed grade sliders of an adjustment layer —
  /// the same controls the video Color Studio exposes, scoped
  /// to the layer's stack position.
  List<Widget> _adjustmentSliders(PhotoLayer layer) {
    final GradeSettings grade = layer.grade ?? const GradeSettings();
    Widget slider(
      String label,
      int value,
      GradeSettings Function(GradeSettings g, int v) apply,
    ) {
      return _photoSliderRow(
        label,
        value.toDouble(),
        -100,
        100,
        '$value',
        (double v) {
          setState(() {
            _setPhotoLayer(
              layer.copyWith(grade: apply(grade, v.round())),
            );
          });
          _schedulePhotoPreview();
        },
        onChangeEnd: (_) => _commitPhotoDoc(),
      );
    }

    return <Widget>[
      slider('Exposure', grade.exposure,
          (GradeSettings g, int v) => g.copyWith(exposure: v)),
      slider('Contrast', grade.contrast,
          (GradeSettings g, int v) => g.copyWith(contrast: v)),
      slider('Saturation', grade.saturation,
          (GradeSettings g, int v) => g.copyWith(saturation: v)),
      slider('Temperature', grade.temperature,
          (GradeSettings g, int v) => g.copyWith(temperature: v)),
      slider('Tint', grade.tint,
          (GradeSettings g, int v) => g.copyWith(tint: v)),
      slider('Highlights', grade.highlights,
          (GradeSettings g, int v) => g.copyWith(highlights: v)),
      slider('Shadows', grade.shadows,
          (GradeSettings g, int v) => g.copyWith(shadows: v)),
      slider('Whites', grade.whites,
          (GradeSettings g, int v) => g.copyWith(whites: v)),
      slider('Blacks', grade.blacks,
          (GradeSettings g, int v) => g.copyWith(blacks: v)),
      slider('Vibrance', grade.vibrance,
          (GradeSettings g, int v) => g.copyWith(vibrance: v)),
      slider('Brilliance', grade.brilliance,
          (GradeSettings g, int v) => g.copyWith(brilliance: v)),
      slider('Fade', grade.fade,
          (GradeSettings g, int v) => g.copyWith(fade: v)),
    ];
  }

  // ---------------------------------------------------------------
  // Text panel: edit the selected text layer.
  // ---------------------------------------------------------------

  Widget _buildPhotoTextPanel() {
    final PhotoLayer? layer = _selectedPhotoLayer;
    if (layer == null || layer.type != 'text') {
      return _aiCardShell(
        title: 'Text',
        icon: Icons.text_fields,
        children: const <Widget>[
          Text(
            'Select a text layer to edit it, or use Add Text.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ],
      );
    }
    return _aiCardShell(
      title: 'Text — ${layer.name}',
      icon: Icons.text_fields,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                layer.text ?? '',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 14,
                  color: VydraColors.textPrimary,
                ),
              ),
            ),
            TextButton(
              onPressed: () async {
                final String? content = await _photoTextDialog(
                  title: 'Edit text',
                  initial: layer.text ?? '',
                );
                if (content == null || content.trim().isEmpty) return;
                setState(() {
                  _setPhotoLayer(layer.copyWith(text: content.trim()));
                });
                _commitPhotoDoc();
              },
              child: const Text('Edit'),
            ),
          ],
        ),
        _photoSliderRow(
          'Size',
          layer.sizeA * 100,
          3,
          40,
          '${(layer.sizeA * 100).round()}%',
          (double v) {
            setState(() {
              _setPhotoLayer(layer.copyWith(sizeA: v / 100));
            });
            _schedulePhotoPreview();
          },
          onChangeEnd: (_) => _commitPhotoDoc(),
        ),
        Row(
          children: <Widget>[
            const Text(
              'Colour',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(width: 12),
            GestureDetector(
              onTap: () async {
                final int? color = await _photoColorDialog(
                  title: 'Text colour',
                  initial: layer.colorArgb ?? 0xFFFFFFFF,
                );
                if (color == null) return;
                setState(() {
                  _setPhotoLayer(layer.copyWith(colorArgb: color));
                });
                _commitPhotoDoc();
              },
              child: Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: Color(layer.colorArgb ?? 0xFFFFFFFF),
                  shape: BoxShape.circle,
                  border: Border.all(color: VydraColors.border),
                ),
              ),
            ),
            const Spacer(),
            const Text(
              'Bold',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
            Switch(
              value: layer.bold,
              onChanged: (bool v) {
                setState(() {
                  _setPhotoLayer(layer.copyWith(bold: v));
                });
                _commitPhotoDoc();
              },
            ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------
  // Photo export (the composite at full canvas resolution).
  // ---------------------------------------------------------------

  Widget _buildPhotoExportCard() {
    final PhotoDoc doc = _photoDoc!;
    return _aiCardShell(
      title: 'Export photo',
      icon: Icons.ios_share,
      children: <Widget>[
        Text(
          'Renders the layer stack at the canvas size '
          '(${doc.canvasWidth} × ${doc.canvasHeight})'
          '${doc.rotateDeg != 0 ? ', rotated ${doc.rotateDeg}°' : ''}'
          '${doc.straightenDeg != 0 ? ', straightened ${doc.straightenDeg.toStringAsFixed(1)}°' : ''}'
          '${doc.cropRect != null ? ', cropped to the canvas crop' : ''}'
          '. The stack renders exactly as the preview shows '
          'it; rotation, straighten and crop are applied to '
          'the exported file.',
          style: const TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            const Text(
              'Size',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(width: 12),
            for (final ({String id, String label}) sizeChoice
                in <({String id, String label})>[
              (id: 'full', label: 'Full'),
              (id: '2048', label: '2048 px'),
              (id: '1024', label: '1024 px'),
            ])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      _photoExportSize = sizeChoice.id;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: _photoExportSize == sizeChoice.id
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _photoExportSize == sizeChoice.id
                            ? VydraColors.silver
                            : VydraColors.border,
                      ),
                    ),
                    child: Text(
                      sizeChoice.label,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _photoExportSize == sizeChoice.id
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            const Text(
              'Format',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(width: 12),
            for (final String format in <String>['jpg', 'png'])
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: GestureDetector(
                  onTap: () {
                    setState(() {
                      _photoExportFormat = format;
                    });
                  },
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: _photoExportFormat == format
                          ? VydraColors.glassSelected
                          : VydraColors.surfaceFrosted,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: _photoExportFormat == format
                            ? VydraColors.silver
                            : VydraColors.border,
                      ),
                    ),
                    child: Text(
                      format.toUpperCase(),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _photoExportFormat == format
                            ? VydraColors.silver
                            : VydraColors.textSecondary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        if (_photoExportFormat == 'png')
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              'PNG keeps a transparent canvas where no layer '
              'covers it. JPG flattens transparency onto white.',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          ),
        if (_photoExportFormat == 'jpg')
          _photoSliderRow(
            'Quality',
            _photoExportQuality.toDouble(),
            50,
            100,
            '$_photoExportQuality',
            (double v) {
              setState(() {
                _photoExportQuality = v.round();
              });
            },
          ),
        const SizedBox(height: 10),
        SizedBox(
          width: double.infinity,
          child: SilverFilledButton.icon(
            onPressed: _photoExporting ? null : _exportPhotoComposite,
            icon: _photoExporting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.ios_share, size: 18),
            label: Text(_photoExporting ? 'Rendering…' : 'Export photo'),
          ),
        ),
        if (_photoExportError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _photoExportError!,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.error,
            ),
          ),
        ],
        if (_photoExportedPath != null) ...<Widget>[
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: Image.file(
              File(_photoExportedPath!),
              height: 140,
              fit: BoxFit.contain,
              errorBuilder: (BuildContext context, Object error,
                  StackTrace? stackTrace) {
                return const SizedBox.shrink();
              },
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Saved to ${_photoExportedPath!}',
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: GlassButton.icon(
                  onPressed: () async {
                    try {
                      await MobileVideoPublisher()
                          .publishToGallery(_photoExportedPath!);
                      if (mounted) {
                        _showSnack(context, 'Saved to your gallery');
                      }
                    } catch (e) {
                      if (mounted) {
                        _showSnack(context, 'Gallery save failed: $e');
                      }
                    }
                  },
                  icon: const Icon(Icons.photo_library_outlined, size: 16),
                  label: const Text('Save to gallery'),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: GlassButton.icon(
                  onPressed: () async {
                    try {
                      await MobileVideoPublisher()
                          .shareFile(_photoExportedPath!);
                    } catch (e) {
                      if (mounted) {
                        _showSnack(context, 'Share failed: $e');
                      }
                    }
                  },
                  icon: const Icon(Icons.share_outlined, size: 16),
                  label: const Text('Share'),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _exportPhotoComposite() async {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null || _photoExporting) return;
    setState(() {
      _photoExporting = true;
      _photoExportError = null;
    });
    try {
      // The size choice caps the long edge; the stack itself
      // is fraction-based, so a smaller render is the same
      // picture, lighter.
      final int cap = switch (_photoExportSize) {
        '2048' => 2048,
        '1024' => 1024,
        _ => 0,
      };
      double scale = 1.0;
      final int longEdge = math.max(doc.canvasWidth, doc.canvasHeight);
      if (cap > 0 && longEdge > cap) scale = cap / longEdge;
      final int outW = math.max(2, (doc.canvasWidth * scale).round());
      final int outH = math.max(2, (doc.canvasHeight * scale).round());
      final List<PhotoCompositeLayer> spec =
          await _photoSpecLayers(doc, outW, outH);
      final Directory docs = await getApplicationDocumentsDirectory();
      final Directory exportsDir = Directory('${docs.path}/exports');
      await exportsDir.create(recursive: true);
      final String out = '${exportsDir.path}/${widget.project.id}_'
          '${DateTime.now().millisecondsSinceEpoch}.${_photoExportFormat}';
      await compositePhotoNative(
        canvasWidth: outW,
        canvasHeight: outH,
        backgroundArgb: doc.backgroundArgb,
        layers: spec,
        outputPath: out,
        format: _photoExportFormat,
        quality: _photoExportQuality,
        crop: doc.cropRect,
        straightenDeg: doc.straightenDeg,
        rotateDeg: doc.rotateDeg,
      );
      if (!mounted) return;
      setState(() {
        _photoExportedPath = out;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _photoExportError = 'Export failed: $e';
      });
    } finally {
      if (mounted) {
        setState(() {
          _photoExporting = false;
        });
      }
    }
  }

  // ---------------------------------------------------------------
  // Canvas panel (Phase 6a scope: size + background; crop,
  // rotate and straighten join in 6d). Layer transforms are
  // canvas fractions, so resizing keeps every layer's relative
  // position and size.
  // ---------------------------------------------------------------

  Widget _buildPhotoCanvasPanel() {
    final PhotoDoc doc = _photoDoc!;
    const List<({String label, double ratio})> presets =
        <({String label, double ratio})>[
      (label: '1:1', ratio: 1.0),
      (label: '4:5', ratio: 4 / 5),
      (label: '3:2', ratio: 3 / 2),
      (label: '16:9', ratio: 16 / 9),
      (label: '9:16', ratio: 9 / 16),
    ];
    const List<({String label, int? argb})> backgrounds =
        <({String label, int? argb})>[
      (label: 'Transparent', argb: null),
      (label: 'White', argb: 0xFFFFFFFF),
      (label: 'Black', argb: 0xFF000000),
    ];
    return _aiCardShell(
      title: 'Canvas',
      icon: Icons.aspect_ratio,
      children: <Widget>[
        Text(
          'Canvas ${doc.canvasWidth} × ${doc.canvasHeight}. '
          'Layers keep their relative positions when the canvas '
          'changes — every position is a fraction of the canvas.',
          style: const TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 8),
        const Text(
          'Size',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final preset in presets)
              GestureDetector(
                onTap: () => _setPhotoCanvasRatio(preset.ratio),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: VydraColors.surfaceFrosted,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: VydraColors.border),
                  ),
                  child: Text(
                    preset.label,
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          'Background',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final bg in backgrounds)
              GestureDetector(
                onTap: () {
                  setState(() {
                    _photoDoc = bg.argb == null
                        ? doc.copyWith(clearBackground: true)
                        : doc.copyWith(backgroundArgb: bg.argb);
                  });
                  _commitPhotoDoc();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: doc.backgroundArgb == bg.argb
                        ? VydraColors.glassSelected
                        : VydraColors.surfaceFrosted,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: doc.backgroundArgb == bg.argb
                          ? VydraColors.silver
                          : VydraColors.border,
                    ),
                  ),
                  child: Text(
                    bg.label,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: doc.backgroundArgb == bg.argb
                          ? VydraColors.silver
                          : VydraColors.textSecondary,
                    ),
                  ),
                ),
              ),
            GestureDetector(
              onTap: () async {
                final int? color = await _photoColorDialog(
                  title: 'Background colour',
                  initial: doc.backgroundArgb ?? 0xFFFFFFFF,
                );
                if (color == null) return;
                setState(() {
                  _photoDoc = doc.copyWith(backgroundArgb: color);
                });
                _commitPhotoDoc();
              },
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 7,
                ),
                decoration: BoxDecoration(
                  color: VydraColors.surfaceFrosted,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Text(
                  'Custom…',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textSecondary,
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 10),
        const Text(
          'Rotate & straighten',
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: GlassButton.icon(
                onPressed: () {
                  setState(() {
                    _photoDoc = doc.copyWith(
                      rotateDeg: (doc.rotateDeg + 270) % 360,
                    );
                  });
                  _commitPhotoDoc();
                },
                icon: const Icon(Icons.rotate_left, size: 16),
                label: const Text('Left 90°'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: GlassButton.icon(
                onPressed: () {
                  setState(() {
                    _photoDoc = doc.copyWith(
                      rotateDeg: (doc.rotateDeg + 90) % 360,
                    );
                  });
                  _commitPhotoDoc();
                },
                icon: const Icon(Icons.rotate_right, size: 16),
                label: const Text('Right 90°'),
              ),
            ),
          ],
        ),
        _photoSliderRow(
          'Straighten',
          doc.straightenDeg,
          -15,
          15,
          '${doc.straightenDeg.toStringAsFixed(1)}°',
          (double v) {
            setState(() {
              _photoDoc = doc.copyWith(straightenDeg: v);
            });
          },
          onChangeEnd: (_) => _commitPhotoDoc(),
        ),
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            Expanded(
              child: GlassButton.icon(
                onPressed: _photoCropArmed ? null : _armCrop,
                icon: const Icon(Icons.crop, size: 16),
                label: Text(
                  doc.cropRect != null ? 'Adjust crop' : 'Set crop',
                ),
              ),
            ),
            if (doc.cropRect != null) ...<Widget>[
              const SizedBox(width: 8),
              Expanded(
                child: GlassButton.icon(
                  onPressed: () {
                    setState(() {
                      _photoDoc = doc.copyWith(clearCrop: true);
                    });
                    _commitPhotoDoc();
                  },
                  icon: const Icon(Icons.clear, size: 16),
                  label: const Text('Clear crop'),
                ),
              ),
            ],
          ],
        ),
        const SizedBox(height: 6),
        const Text(
          'Rotation, straighten and crop are applied when you '
          'export — the canvas you edit stays whole, so nothing '
          'is ever cut away for good. While cropping, drag the '
          'rectangle on the photo; drag its bottom-right corner '
          'to resize it.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textTertiary,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'A transparent background stays transparent in PNG '
          'exports; JPG flattens it onto white.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textTertiary,
          ),
        ),
      ],
    );
  }

  /// Resizes the canvas to [ratio] (width/height), keeping the
  /// current long edge as the new long edge.
  void _setPhotoCanvasRatio(double ratio) {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return;
    final int longEdge = math.max(doc.canvasWidth, doc.canvasHeight);
    final int w;
    final int h;
    if (ratio >= 1) {
      w = longEdge;
      h = (longEdge / ratio).round();
    } else {
      h = longEdge;
      w = (longEdge * ratio).round();
    }
    if (w == doc.canvasWidth && h == doc.canvasHeight) return;
    setState(() {
      _photoDoc = doc.copyWith(canvasWidth: w, canvasHeight: h);
    });
    _commitPhotoDoc();
  }

  // ---------------------------------------------------------------
  // Double Exposure (Phase 6c): a guided walk over the layer
  // machinery — no separate engine. Step 1 adds the second
  // photo as a layer (blend: screen), step 2 cover-fits it,
  // step 3 hands over to the mask brush to blend the edges,
  // step 4 rides the layer's own opacity.
  // ---------------------------------------------------------------

  /// The layer the Double Exposure flow works on: the one it
  /// added, else the selected image layer.
  PhotoLayer? get _doubleExposureLayer {
    final PhotoDoc? doc = _photoDoc;
    if (doc == null) return null;
    if (_doubleExposureLayerId != null) {
      for (final PhotoLayer layer in doc.layers) {
        if (layer.id == _doubleExposureLayerId) return layer;
      }
    }
    final PhotoLayer? selected = _selectedPhotoLayer;
    if (selected != null && selected.type == 'image') return selected;
    return null;
  }

  Future<void> _doubleExposureAddPhoto() async {
    if (_importing) return;
    setState(() {
      _importing = true;
    });
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
      );
      if (picked == null) return;
      final String path = await _copyIntoMediaDir(picked.path);
      final Size? size = await _probeImageSize(path);
      if (size != null) _photoImageSizes[path] = size;
      final PhotoDoc? doc = _photoDoc;
      if (doc == null) return;
      // Cover-fitted on arrival (the panel's step 2 re-applies
      // the fit after any manual move).
      double widthFrac = 1.0;
      if (size != null && size.height > 0) {
        widthFrac = math.max(1.0, (size.width / size.height) / doc.aspect);
      }
      final PhotoLayer layer = PhotoLayer(
        id: _newPhotoLayerId(),
        name: 'Exposure',
        type: 'image',
        sourcePath: path,
        blendMode: 'screen',
        opacity: 0.85,
        sizeA: widthFrac,
      );
      _doubleExposureLayerId = layer.id;
      _insertPhotoLayer(layer);
    } finally {
      if (mounted) {
        setState(() {
          _importing = false;
        });
      }
    }
  }

  /// Cover-fit: scale the layer so it covers the whole canvas
  /// (edges cropped by the canvas, never letterboxed), centred.
  void _doubleExposureFit() {
    final PhotoDoc? doc = _photoDoc;
    final PhotoLayer? layer = _doubleExposureLayer;
    if (doc == null || layer == null || layer.sourcePath == null) {
      return;
    }
    final Size? size = _photoImageSizes[layer.sourcePath!];
    double widthFrac = 1.0;
    if (size != null && size.height > 0) {
      final double imgAspect = size.width / size.height;
      widthFrac = math.max(1.0, imgAspect / doc.aspect);
    }
    setState(() {
      _setPhotoLayer(layer.copyWith(
        cx: 0.5,
        cy: 0.5,
        rotationDeg: 0,
        sizeA: widthFrac,
      ));
    });
    _commitPhotoDoc();
  }

  Widget _buildDoubleExposurePanel() {
    final PhotoLayer? layer = _doubleExposureLayer;
    Widget stepRow(int n, String text, Widget? action) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Container(
              width: 22,
              height: 22,
              decoration: const BoxDecoration(
                color: VydraColors.surfaceFrosted,
                shape: BoxShape.circle,
              ),
              child: Center(
                child: Text(
                  '$n',
                  style: const TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    color: VydraColors.silver,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    text,
                    style: const TextStyle(
                      fontSize: 12,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                  if (action != null) ...<Widget>[
                    const SizedBox(height: 6),
                    action,
                  ],
                ],
              ),
            ),
          ],
        ),
      );
    }

    return _aiCardShell(
      title: 'Double Exposure',
      icon: Icons.exposure_outlined,
      children: <Widget>[
        const Text(
          'A double exposure is just the layer stack, guided: '
          'a second photo over the first, blended, with its '
          'edges painted away by a mask. Every step below is a '
          'real layer edit you can undo or keep adjusting in '
          'the Layers panel.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 10),
        stepRow(
          1,
          layer == null
              ? 'Add the second photo — it lands on top, '
                  'blended with Screen.'
              : 'Second photo added as the “${layer.name}” '
                  'layer. Add another to stack a third.',
          GlassButton.icon(
            onPressed: _importing ? null : _doubleExposureAddPhoto,
            icon: const Icon(Icons.add_photo_alternate_outlined, size: 16),
            label: Text(layer == null ? 'Add photo' : 'Add another'),
          ),
        ),
        stepRow(
          2,
          'Fit it to the canvas — cover the whole frame, '
          'centred, no letterbox.',
          GlassButton.icon(
            onPressed: layer == null ? null : _doubleExposureFit,
            icon: const Icon(Icons.fit_screen_outlined, size: 16),
            label: const Text('Fit to canvas'),
          ),
        ),
        stepRow(
          3,
          'Blend the edges — paint the mask so the second '
          'photo melts into the first.',
          GlassButton.icon(
            onPressed: layer == null
                ? null
                : () {
                    setState(() {
                      _selectedLayerId = layer.id;
                      _tab = 2;
                      _photoPanel = 'mask';
                    });
                  },
            icon: const Icon(Icons.brush, size: 16),
            label: const Text('Open the mask brush'),
          ),
        ),
        if (layer != null) ...<Widget>[
          const SizedBox(height: 2),
          _photoSliderRow(
            'Strength',
            layer.opacity * 100,
            0,
            100,
            '${(layer.opacity * 100).round()}%',
            (double v) {
              setState(() {
                _setPhotoLayer(layer.copyWith(opacity: v / 100));
              });
              _schedulePhotoPreview();
            },
            onChangeEnd: (_) => _commitPhotoDoc(),
          ),
          const Text(
            'Tip: try Multiply or Overlay in the Adjust tab '
            'for a moodier blend than Screen.',
            style: TextStyle(
              fontSize: 12,
              color: VydraColors.textTertiary,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildExportCard() {
    final String rangeLabel;
    if (_clips.length > 1) {
      rangeLabel = '${_clips.length} clips · '
          '${_formatDuration(Duration(milliseconds: _editDurationMs))} '
          'total — joined back to back';
    } else if (_hasCuts && _clips.length == 1) {
      final EditClip only = _clips.first;
      rangeLabel = 'Trimmed range '
          '${_formatDuration(Duration(milliseconds: only.startMs))}'
          ' – '
          '${_formatDuration(Duration(milliseconds: only.endMs))}'
          ' · '
          '${_formatDuration(Duration(milliseconds: only.editDurationMs))}'
          ' long';
    } else {
      rangeLabel = 'Full clip · no cuts';
    }
    // Honesty about the extra tracks: extra AUDIO tracks are
    // mixed into the export (one gap-led sequence per track in
    // the Composition), and overlay VIDEO tracks are composited
    // into the export by the native pass (Android) — its one
    // honest cost is that the composite renders in SDR, which
    // the note states. On iOS the pass does not exist, so
    // overlays stay preview-only there and the note says so.
    final bool hasVideoOverlayClips =
        _vTracks.any((List<OverlayClip> track) => track.isNotEmpty);
    final bool hasAudioTrackClips =
        _aTracks.any((List<OverlayClip> track) => track.isNotEmpty);
    // Phase C: image overlays, particles and split screen ride
    // the same composite pass, so they share its note (and its
    // SDR cost).
    final bool hasFxComposite = _imageOverlays.isNotEmpty ||
        _particles.isNotEmpty ||
        _splitScreen != null;
    final String? extraNote = !(hasVideoOverlayClips || hasFxComposite)
        ? null
        : !Platform.isAndroid
            ? 'Overlay video tracks and Effects & Tracking '
                'overlays are preview-only in the iOS build — '
                'not included in export yet'
            : hasAudioTrackClips
                ? 'Extra audio tracks and overlay videos are '
                    'included in the export (overlays composited '
                    'in SDR)'
                : 'Overlay videos and Effects & Tracking overlays '
                    'are included in the export (composited in SDR)';
    return _ExportCard(
      photoProject: widget.project.isPhoto,
      hasVideo: widget.project.sourceVideoPath != null && !_videoMissing,
      rangeLabel: rangeLabel,
      gradeNote: (_grade.isNeutral &&
              _maskBlur == null &&
              !_clips.any(
                (EditClip c) => c.grade != null && !c.grade!.isNeutral,
              ))
          ? null
          : <String>[
              if (!_grade.isNeutral) 'Color grade applied',
              if (_clips.any(
                (EditClip c) => c.grade != null && !c.grade!.isNeutral,
              ))
                'Smart Continuity corrections applied',
              if (_maskBlur != null) 'Mask blur applied',
              if (Platform.isAndroid && _previewSpatial != null)
                'Effects pass renders SDR',
              if (!Platform.isAndroid && _previewSpatial != null)
                'Effects (spatial grade) are not rendered in the '
                    'iOS build yet',
            ].join(' · '),
      audioNote: (_clips.any(
                (EditClip c) => !c.audio.isDefault || c.hasAudioRender,
              ) ||
              _aTracks.any(
                (List<OverlayClip> track) => track.any(
                  (OverlayClip e) => !e.audio.isDefault || e.hasAudioRender,
                ),
              ) ||
              widget.project.normalizeAudio)
          ? 'Audio settings render natively before export '
              '(volume, fades, envelope, beat pump, normalize) — '
              'an unrendered clip is rendered first, never '
              'approximated'
          : null,
      presetId: _presetFrames.containsKey(widget.project.exportPreset)
          ? widget.project.exportPreset
          : 'source',
      onPresetChanged: (String id) {
        setState(() {
          widget.project.exportPreset = id;
        });
        widget.store.update(widget.project);
      },
      extraNote: extraNote,
      exporting: _exporting,
      progress: _exportProgress,
      exportedPath: _exportedPath,
      exportedSizeBytes: _exportedSizeBytes,
      errorMessage: _exportError,
      previewingExport: _previewingExport,
      onExport: _exportTrimmed,
      onTogglePreview: _toggleExportPreview,
      onSaveToGallery: _saveExportToGallery,
      onShare: _shareExport,
    );
  }

  /// Settings sheet behind the header gear. Every row does
  /// something real (strip honesty sweep, 2026-12-05): Rename
  /// renames the open project through the store, About shows
  /// this project's actual facts. The old "Help & feedback"
  /// row was removed — there is no help destination in the
  /// app yet, so the row could only ever have been a stub.
  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: VydraColors.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(VydraRadii.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    decoration: BoxDecoration(
                      color: VydraColors.border,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                const Text(
                  'Settings',
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 8),
                _SettingsRow(
                  icon: Icons.drive_file_rename_outline,
                  label: 'Rename project',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _renameProject();
                  },
                ),
                _SettingsRow(
                  icon: Icons.info_outline,
                  label: 'About this project',
                  onTap: () {
                    Navigator.of(sheetContext).pop();
                    _showProjectDetails();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Rename the open project (Settings sheet): the name
  /// dialog prefilled with the current name. A cancelled,
  /// blank or unchanged name keeps the old one; a real change
  /// persists through the store like every other project edit
  /// and refreshes the header.
  Future<void> _renameProject() async {
    final String? text = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => _TextContentDialog(
        title: 'Rename project',
        initial: widget.project.name,
        label: 'Project name',
        hint: null,
      ),
    );
    if (text == null || !mounted) return;
    final String name = text.trim();
    if (name.isEmpty || name == widget.project.name) return;
    setState(() {
      widget.project.name = name;
    });
    await widget.store.update(widget.project);
  }

  /// The open project's actual facts (Settings sheet): name,
  /// kind, creation date and the current edit's shape, all
  /// read from the live project and editor state — nothing
  /// canned.
  void _showProjectDetails() {
    final Project p = widget.project;
    final PhotoDoc? doc = _photoDoc;
    final List<String> lines = <String>[
      'Name: ${p.name}',
      'Type: ${p.isPhoto ? 'Photo project' : 'Video project'}',
      'Created: ${_formatDate(p.createdAt)}',
      if (!p.isPhoto)
        'Edit: ${_clips.length} '
            'clip${_clips.length == 1 ? '' : 's'} · '
            '${_formatDuration(Duration(milliseconds: _editDurationMs))}',
      if (p.isPhoto && doc != null)
        'Layers: ${doc.layers.length}',
    ];
    showDialog<void>(
      context: context,
      builder: (BuildContext dialogContext) {
        return AlertDialog(
          title: const Text('About this project'),
          content: Text(lines.join('\n')),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Done'),
            ),
          ],
        );
      },
    );
  }

  /// The editor header: large project name with the import status
  /// line under it, and the settings gear at the top-right.
  /// The editor header (VYDRA STUDIO round, from Sheroz's
  /// mockup): back chevron + the open studio's name in small
  /// caps at the left; the serif VYDRA STUDIO wordmark
  /// centred, with the REAL AI connection status under it —
  /// the live provider's name when one is connected, "Not
  /// connected" otherwise, never a faked status; at the
  /// right, the gold-filled Export & License / VYDRA Pass
  /// pill (it selects the Export tab, exactly as the old
  /// Export pill did) and the settings gear. The project
  /// name moved down to the stage (see _buildStageNameRow),
  /// and the import state rides the stage meta row.
  Widget _buildEditorHeader() {
    final AiProvider? provider = _aiProvider;
    final bool connected = provider != null;
    // Layout rescue: on short screens the header gives back a
    // few pixels (tighter padding, smaller wordmark) — the
    // stage, not the chrome, owns the height.
    final bool mini = MediaQuery.sizeOf(context).height < 690;
    return Padding(
      padding: EdgeInsets.fromLTRB(2, mini ? 5 : 8, 6, mini ? 0 : 2),
      child: Row(
        children: <Widget>[
          IconButton(
            icon: const Icon(
              Icons.arrow_back_ios_new,
              size: 17,
              color: VydraColors.textPrimary,
            ),
            tooltip: 'Back',
            onPressed: () => Navigator.of(context).pop(),
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
          ),
          SizedBox(
            width: 56,
            child: Text(
              widget.project.isPhoto ? 'PHOTO\nEDITOR' : 'VIDEO\nEDITOR',
              style: const TextStyle(
                fontSize: 8.5,
                height: 1.3,
                letterSpacing: 1.5,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  'VYDRA STUDIO',
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: 'Playfair Display',
                    fontSize: mini ? 16 : 18,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 2.2,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: connected
                            ? const Color(0xFF58D68A)
                            : VydraColors.textTertiary,
                      ),
                    ),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        connected
                            ? 'Connected · ${provider.displayName}'
                            : 'Not connected',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w500,
                          color: connected
                              ? const Color(0xFF58D68A)
                              : VydraColors.textTertiary,
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          GestureDetector(
            onTap: () => _onTabSelected(5),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: 11,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                gradient: VydraColors.silverGradient,
                borderRadius: BorderRadius.circular(10),
              ),
              child: const Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    'Export & License',
                    style: TextStyle(
                      fontSize: 10.5,
                      height: 1.15,
                      fontWeight: FontWeight.w700,
                      color: Color(0xFF09090B),
                    ),
                  ),
                  Text(
                    'VYDRA Pass 💎',
                    style: TextStyle(
                      fontSize: 9,
                      height: 1.15,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF09090B),
                    ),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            icon: const Icon(
              Icons.settings_outlined,
              size: 21,
              color: VydraColors.textSecondary,
            ),
            tooltip: 'Settings',
            onPressed: _openSettings,
            visualDensity: VisualDensity.compact,
          ),
        ],
      ),
    );
  }

  /// The stage's name row (VYDRA STUDIO round): the project
  /// name centred above the preview, in the mockup's small
  /// letter-spaced caps.
  Widget _buildStageNameRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
      child: Text(
        widget.project.name.toUpperCase(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 1.8,
          color: VydraColors.textSecondary,
        ),
      ),
    );
  }

  /// The stage's meta row (VYDRA STUDIO round): directly
  /// under the preview — the full timecode pair centred (the
  /// mockup's "00:09 / 00:14"), and at the right the current
  /// source's file name with the export frame's aspect icon.
  /// Without a live controller (empty project, photo mode)
  /// it carries the import state instead — real information
  /// either way, nothing decorative.
  Widget _buildStageMetaRow() {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !_videoReady || _photoMode) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 5, 16, 0),
        child: Row(
          children: <Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: _importStateColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _importStateLabel,
              style: const TextStyle(
                fontSize: 11,
                color: VydraColors.textSecondary,
              ),
            ),
          ],
        ),
      );
    }
    final String fileName = _clips.isEmpty
        ? ''
        : _clips[_currentClipIndex]
            .sourcePath
            .split('/')
            .last;
    final String preset = widget.project.exportPreset;
    final ({int width, int height})? frame = _presetFrames[preset];
    final IconData aspectIcon = frame == null
        ? Icons.crop_free
        : (frame.width > frame.height
            ? Icons.crop_landscape
            : frame.width < frame.height
                ? Icons.crop_portrait
                : Icons.crop_square);
    final String aspectLabel = switch (preset) {
      'reels' => '9:16',
      'youtube' => '16:9',
      'square' => '1:1',
      _ => 'Source',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 0),
      child: Stack(
        alignment: Alignment.center,
        children: <Widget>[
          ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: controller,
            builder: (
              BuildContext context,
              VideoPlayerValue value,
              Widget? child,
            ) {
              final bool editClock =
                  !_previewingExport && _clips.isNotEmpty;
              final int positionMs = editClock
                  ? _editPositionMs(value.position.inMilliseconds)
                  : value.position.inMilliseconds;
              final int totalMs = editClock
                  ? _editDurationMs
                  : value.duration.inMilliseconds;
              return Text(
                '${_formatDuration(Duration(milliseconds: positionMs))}'
                ' / '
                '${_formatDuration(Duration(milliseconds: totalMs))}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.silver,
                  fontFeatures: <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              );
            },
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 90),
                  child: Text(
                    fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      color: VydraColors.textTertiary,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(aspectIcon, size: 13, color: VydraColors.silver),
                const SizedBox(width: 2),
                Text(
                  aspectLabel,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The stage's ONE info row (layout rescue): project name,
  /// timecode and source file share a single row directly
  /// under the preview. The Phase 1 design stacked a name row
  /// above the preview over the meta row, and the meta row's
  /// centred timecode collided with the right-aligned file
  /// name on narrow screens. A plain Row cannot collide: the
  /// name flexes and ellipsizes at left, the timecode keeps
  /// its intrinsic width in the middle, and the file cluster
  /// is width-capped with its own ellipsis at right. Portrait
  /// uses this row; landscape keeps the stacked name + meta
  /// rows (its stage column has the height for both).
  Widget _buildStageInfoRow() {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !_videoReady || _photoMode) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 5, 16, 0),
        child: Row(
          children: <Widget>[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: _importStateColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 6),
            Text(
              _importStateLabel,
              style: const TextStyle(
                fontSize: 11,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.project.name.toUpperCase(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.right,
                style: const TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 1.6,
                  color: VydraColors.textTertiary,
                ),
              ),
            ),
          ],
        ),
      );
    }
    final String fileName = _clips.isEmpty
        ? ''
        : _clips[_currentClipIndex].sourcePath.split('/').last;
    final String preset = widget.project.exportPreset;
    final ({int width, int height})? frame = _presetFrames[preset];
    final IconData aspectIcon = frame == null
        ? Icons.crop_free
        : (frame.width > frame.height
            ? Icons.crop_landscape
            : frame.width < frame.height
                ? Icons.crop_portrait
                : Icons.crop_square);
    final String aspectLabel = switch (preset) {
      'reels' => '9:16',
      'youtube' => '16:9',
      'square' => '1:1',
      _ => 'Source',
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 0),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              widget.project.name.toUpperCase(),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.6,
                color: VydraColors.textSecondary,
              ),
            ),
          ),
          const SizedBox(width: 8),
          ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: controller,
            builder: (
              BuildContext context,
              VideoPlayerValue value,
              Widget? child,
            ) {
              final bool editClock =
                  !_previewingExport && _clips.isNotEmpty;
              final int positionMs = editClock
                  ? _editPositionMs(value.position.inMilliseconds)
                  : value.position.inMilliseconds;
              final int totalMs = editClock
                  ? _editDurationMs
                  : value.duration.inMilliseconds;
              return Text(
                '${_formatDuration(Duration(milliseconds: positionMs))}'
                ' / '
                '${_formatDuration(Duration(milliseconds: totalMs))}',
                style: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.silver,
                  fontFeatures: <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              );
            },
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 108),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Flexible(
                  child: Text(
                    fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 10,
                      color: VydraColors.textTertiary,
                    ),
                  ),
                ),
                const SizedBox(width: 3),
                Icon(aspectIcon, size: 12, color: VydraColors.silver),
                const SizedBox(width: 2),
                Text(
                  aspectLabel,
                  style: const TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// The studio switcher (VYDRA STUDIO round): the mockup's
  /// segmented VIDEO / PHOTO / AUDIO / AI STUDIO row. Real
  /// navigation only: VIDEO / PHOTO / AUDIO leave this
  /// editor for that studio's project list (the shell lands
  /// on the Projects view filtered to the kind); AI STUDIO
  /// jumps to this editor's AI Studio tab. Leaving loses
  /// nothing — every edit in this app persists as it is
  /// made, the app's existing leave behaviour (the back
  /// chevron pops the same way). In a photo project the AI
  /// segment explains itself instead of jumping: the AI
  /// Studio lives in the video editor.
  Widget _buildStudioSwitcher() {
    final String current = _photoMode ? 'photo' : 'video';
    // Layout rescue: the segments slim down on short screens
    // (same height tiers the center section budgets with).
    final double screenH = MediaQuery.sizeOf(context).height;
    final double segPad = screenH < 690 ? 4 : (screenH < 790 ? 5 : 7);
    Widget segment(String id, IconData icon, String label) {
      final bool active =
          id == current || (id == 'ai' && !_photoMode && _tab == 4);
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => _switchStudio(id),
          child: Container(
            padding: EdgeInsets.symmetric(vertical: segPad),
            decoration: BoxDecoration(
              color:
                  active ? VydraColors.glassSelected : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: <Widget>[
                Icon(
                  icon,
                  size: 15,
                  color: active
                      ? VydraColors.accent
                      : VydraColors.textSecondary,
                ),
                const SizedBox(width: 5),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10.5,
                    letterSpacing: 1.1,
                    fontWeight:
                        active ? FontWeight.w700 : FontWeight.w500,
                    color: active
                        ? VydraColors.textPrimary
                        : VydraColors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(16, screenH < 690 ? 4 : 6, 16, 0),
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          gradient: VydraColors.glassSheen,
          color: VydraColors.glassSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: VydraColors.border),
        ),
        child: Row(
          children: <Widget>[
            segment('video', Icons.movie_outlined, 'VIDEO'),
            segment('photo', Icons.image_outlined, 'PHOTO'),
            segment('audio', Icons.audiotrack, 'AUDIO'),
            segment('ai', Icons.smart_toy_outlined, 'AI STUDIO'),
          ],
        ),
      ),
    );
  }

  void _switchStudio(String id) {
    if (id == 'ai') {
      if (_photoMode) {
        _showSnack(
          context,
          'AI Studio is part of the Video Editor — it lives on '
          'video projects',
        );
        return;
      }
      _onTabSelected(4);
      return;
    }
    final String current = _photoMode ? 'photo' : 'video';
    if (id == current) return;
    HapticFeedback.selectionClick();
    _controller?.pause();
    Navigator.of(context).pop('studio:$id');
  }

  /// The preview frame dressing (Premium Feel round, from the
  /// luxury reference): thin gold corner brackets on the stage
  /// and a small timecode chip at the bottom centre. DISPLAY
  /// ONLY — the transport stays in the timeline block, and
  /// tapping the picture still toggles play/pause.
  Widget _stageFrameOverlay() {
    Widget corner(bool top, bool left) {
      const BorderSide gold = BorderSide(
        color: VydraColors.silver,
        width: 2,
      );
      return Positioned(
        top: top ? 6 : null,
        bottom: top ? null : 6,
        left: left ? 6 : null,
        right: left ? null : 6,
        child: Container(
          width: 18,
          height: 18,
          decoration: BoxDecoration(
            border: Border(
              top: top ? gold : BorderSide.none,
              bottom: top ? BorderSide.none : gold,
              left: left ? gold : BorderSide.none,
              right: left ? BorderSide.none : gold,
            ),
          ),
        ),
      );
    }

    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          children: <Widget>[
            corner(true, true),
            corner(true, false),
            corner(false, true),
            corner(false, false),
            if (!_photoMode && _controller != null && _videoReady)
              Positioned(
                left: 0,
                right: 0,
                bottom: 8,
                child: Center(
                  child: ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: _controller!,
                    builder: (
                      BuildContext context,
                      VideoPlayerValue value,
                      Widget? child,
                    ) {
                      final int ms = _previewingExport
                          ? value.position.inMilliseconds
                          : _editPositionMs(value.position.inMilliseconds);
                      return Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xA809090B),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: VydraColors.border),
                        ),
                        child: Text(
                          _formatDuration(Duration(milliseconds: ms)),
                          style: const TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                            color: VydraColors.silver,
                            fontFeatures: <FontFeature>[
                              FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The preview stage: a rounded frame (radius 20) with a thin
  /// border and the diagonal-gloss surface (reference look).
  ///
  /// With [fill] (the editing tabs) the framed stage expands to
  /// every bit of height its parent offers, down to just above the
  /// tools strip — no dead black slab under the content. The
  /// content centers inside it: the import empty state sits in the
  /// middle of the tall stage, and a loaded video keeps its own
  /// aspect ratio, aspect-fit and centered (the frame grows, never
  /// the picture).
  ///
  /// Without [fill] (Export & License) the frame follows the loaded
  /// video's real shape (a vertical 9:16 clip gets a tall frame,
  /// not a letterboxed 16:9 one), capped at ~55% of the screen
  /// height and centered; before load — and for photo projects,
  /// which have no controller — the 16:9 placeholder frame stays.
  Widget _buildPreview({bool fill = false}) {
    const BoxDecoration stageDecoration = BoxDecoration(
      gradient: VydraColors.stageGloss,
      borderRadius: VydraRadii.sheetRadius,
      border: Border.fromBorderSide(
        BorderSide(color: VydraColors.border),
      ),
    );
    if (fill) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Container(
              width: double.infinity,
              decoration: stageDecoration,
              child: ClipRRect(
                borderRadius: VydraRadii.sheetRadius,
                child: _withStageZoom(_buildPreviewContent()),
              ),
            ),
            _stageFrameOverlay(),
          ],
        ),
      );
    }
    final VideoPlayerController? controller = _controller;
    double aspectRatio = 16 / 9;
    if (_photoMode) {
      // The stage takes the canvas's own shape.
      aspectRatio = _photoDoc!.aspect;
    } else if (controller != null &&
        controller.value.isInitialized &&
        controller.value.aspectRatio > 0) {
      aspectRatio = controller.value.aspectRatio;
    }
    final double maxStageHeight = MediaQuery.sizeOf(context).height * 0.55;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxStageHeight),
          child: AspectRatio(
            aspectRatio: aspectRatio,
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                Container(
                  decoration: stageDecoration,
                  child: ClipRRect(
                    borderRadius: VydraRadii.sheetRadius,
                    child: _withStageZoom(_buildPreviewContent()),
                  ),
                ),
                _stageFrameOverlay(),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The mask-blur stage layers (Color tab): the region
  /// outline over the picture, plus — in draw mode — the drag
  /// surface that sets the region. [constraints] are the stage
  /// content's own box, so drag positions map straight to frame
  /// fractions.
  List<Widget> _maskStageLayers(BoxConstraints constraints) {
    if (_tab != 1 || _previewingExport) return const <Widget>[];
    Offset frac(Offset local) {
      return Offset(
        (local.dx / constraints.maxWidth).clamp(0.0, 1.0).toDouble(),
        (local.dy / constraints.maxHeight).clamp(0.0, 1.0).toDouble(),
      );
    }

    return <Widget>[
      if (_maskBlur != null)
        Positioned.fill(
          child: CustomPaint(
            painter: _MaskRegionPainter(_maskBlur!),
          ),
        ),
      if (_maskDrawMode)
        Positioned.fill(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onPanStart: (DragStartDetails details) {
              final Offset f = frac(details.localPosition);
              _maskDragStart = f;
              setState(() {
                _maskBlur = MaskBlurRegion(
                  shape: _maskBlur?.shape ?? 'rect',
                  x: f.dx,
                  y: f.dy,
                  w: 0,
                  h: 0,
                  feather: _maskBlur?.feather ?? 30,
                  strength: _maskBlur?.strength ?? 60,
                );
              });
            },
            onPanUpdate: (DragUpdateDetails details) {
              final Offset? start = _maskDragStart;
              final MaskBlurRegion? region = _maskBlur;
              if (start == null || region == null) return;
              final Offset f = frac(details.localPosition);
              setState(() {
                _maskBlur = region.copyWith(
                  x: f.dx < start.dx ? f.dx : start.dx,
                  y: f.dy < start.dy ? f.dy : start.dy,
                  w: (f.dx - start.dx).abs(),
                  h: (f.dy - start.dy).abs(),
                );
              });
            },
            onPanEnd: (_) {
              _maskDragStart = null;
              final MaskBlurRegion? region = _maskBlur;
              if (region != null && (region.w < 0.03 || region.h < 0.03)) {
                // A tap, not a drag: drop a default region
                // centred on the point.
                setState(() {
                  _maskBlur = region.copyWith(
                    x: (region.x - 0.2).clamp(0.0, 0.6).toDouble(),
                    y: (region.y - 0.2).clamp(0.0, 0.6).toDouble(),
                    w: 0.4,
                    h: 0.4,
                  );
                });
              }
              _persistMaskBlur();
              _scheduleGradedStill();
            },
          ),
        ),
    ];
  }

  /// Wraps a stage picture with the mask layers (photo stage).
  Widget _withMaskLayers(Widget child) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        return Stack(
          children: <Widget>[
            Positioned.fill(child: child),
            ..._maskStageLayers(constraints),
          ],
        );
      },
    );
  }

  /// The photo project's preview: the imported still in the same
  /// framed stage — no transport bar, no player. The import and
  /// missing states mirror the video ones.
  Widget _buildPhotoPreviewContent() {
    // The layer workspace (Phase 6): the stage is the canvas —
    // the native composite of the stack, with the selected
    // layer's frame and transform gestures over it.
    if (_photoMode) return _buildPhotoDocStage();
    final String? path = widget.project.sourceVideoPath;
    // On the Color tab with a grade set, the photo itself is
    // the graded still: show its natively graded copy (the same
    // LUT route as the video preview).
    final String? displayPath = (_tab == 1 && _stillNeeded)
        ? (_gradedStillPath ?? path)
        : path;
    if (displayPath != null && !_videoMissing) {
      return _withMaskLayers(
        Image.file(
          File(displayPath),
        fit: BoxFit.contain,
        width: double.infinity,
        height: double.infinity,
        errorBuilder:
            (BuildContext context, Object error, StackTrace? stackTrace) {
          return const Center(
            child: Text(
              'This photo could not be loaded.',
              style: TextStyle(
                fontSize: 13,
                color: VydraColors.textSecondary,
              ),
            ),
          );
        },
        ),
      );
    }
    if (_videoMissing) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.broken_image_outlined,
              size: 40,
              color: VydraColors.textTertiary,
            ),
            const SizedBox(height: 8),
            const Text(
              'Photo file not found',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: VydraColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'The photo moved or was deleted from this device.',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            GlassButton.icon(
              onPressed: _importing ? null : _importPhoto,
              icon: const Icon(Icons.file_upload_outlined, size: 18),
              label: const Text('Re-import photo'),
            ),
          ],
        ),
      );
    }
    return GestureDetector(
      onTap: _importPhoto,
      child: Container(
        color: Colors.transparent,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: VydraColors.surfaceFrosted,
                  shape: BoxShape.circle,
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Icon(
                  Icons.image_outlined,
                  size: 26,
                  color: VydraColors.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              GlassButton.icon(
                onPressed: _importing ? null : _importPhoto,
                icon: _importing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.image_outlined, size: 18),
                label: Text(_importing ? 'Importing…' : 'Import photo'),
              ),
              const SizedBox(height: 8),
              const Text(
                'Tap to pick a photo from your gallery',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewContent() {
    if (widget.project.isPhoto) return _buildPhotoPreviewContent();
    final VideoPlayerController? controller = _controller;
    if (_videoReady && controller != null) {
      // The video keeps its own shape: an aspect-fit box centered
      // in the stage. The picture itself stays CLEAN — no transport
      // pill, no centre play badge: this is an editor, not a
      // player, so the transport lives in the timeline block's
      // header row. A tap on the picture toggles play/pause. The
      // one thing allowed over the picture is the extra video
      // tracks' overlays themselves: while the playhead is inside
      // an overlay clip's window, that clip plays as a
      // picture-in-picture inset at the bottom-right of the frame
      // (editors show the overlay where it will sit; its exact
      // size/position controls come later). Several tracks can be
      // live at once: their insets stack with a small offset per
      // track, the highest track painting on top.
      return Center(
        child: AspectRatio(
          aspectRatio: _safeAspectRatio(controller),
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              return Stack(
                children: <Widget>[
                  // The base picture — or, while the playhead is
                  // inside the split-screen partner's window, the
                  // split layout itself: base and partner each
                  // centre-cropped (BoxFit.cover) into their
                  // half, matching the composite pass. The base
                  // player appears exactly once in either shape.
                  ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: controller,
                    builder: (
                      BuildContext context,
                      VideoPlayerValue value,
                      Widget? child,
                    ) {
                      final int editMs = _editPositionMs(
                        value.position.inMilliseconds,
                      );
                      final ({int track, OverlayClip entry})? split =
                          _previewingExport
                              ? null
                              : _splitPartnerAt(editMs);
                      if (split == null) {
                        return Positioned.fill(
                          child: GestureDetector(
                            onTap: _togglePlay,
                            child: VideoPlayer(controller),
                          ),
                        );
                      }
                      final VideoPlayerController? partner =
                          (split.track < _vPlayers.length)
                              ? _vPlayers[split.track].controller
                              : null;
                      Widget half(VideoPlayerController? c) {
                        return Expanded(
                          child: Container(
                            color: Colors.black,
                            child: (c == null || !c.value.isInitialized)
                                ? const SizedBox.shrink()
                                : FittedBox(
                                    fit: BoxFit.cover,
                                    child: SizedBox(
                                      width: c.value.size.width,
                                      height: c.value.size.height,
                                      child: VideoPlayer(c),
                                    ),
                                  ),
                          ),
                        );
                      }

                      final List<Widget> halves = <Widget>[
                        half(controller),
                        half(partner),
                      ];
                      return Positioned.fill(
                        child: GestureDetector(
                          onTap: _togglePlay,
                          child: _splitScreen!.layout == 'side'
                              ? Row(children: halves)
                              : Column(children: halves),
                        ),
                      );
                    },
                  ),
                  // The colour grade's preview (M3): while the
                  // Color tab is active with a non-neutral grade,
                  // the stage shows the graded STILL at the
                  // playhead over the live video — the playhead
                  // frame run through the same LUT the export
                  // uses, produced natively. It is a still, not
                  // a filter over the texture, so what it shows
                  // is exactly what the render will produce;
                  // scrubbing and slider moves refresh it
                  // (throttled). The PiP insets and text layer
                  // stay above it, ungraded, as they are separate
                  // elements composited over the graded picture.
                  if (_tab == 1 &&
                      _stillNeeded &&
                      !_previewingExport &&
                      _gradedStillPath != null)
                    Positioned.fill(
                      child: Image.file(
                        File(_gradedStillPath!),
                        fit: BoxFit.fill,
                        gaplessPlayback: true,
                        errorBuilder: (
                          BuildContext context,
                          Object error,
                          StackTrace? stackTrace,
                        ) {
                          return const SizedBox.shrink();
                        },
                      ),
                    ),
                  ..._maskStageLayers(constraints),
                  ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: controller,
                    builder: (
                      BuildContext context,
                      VideoPlayerValue value,
                      Widget? child,
                    ) {
                      if (_previewingExport) {
                        return const SizedBox.shrink();
                      }
                      // One inset per live extra video track,
                      // painted lowest track first so the highest
                      // track ends up on top; each higher track
                      // steps 12px further from the corner, so
                      // simultaneous insets never perfectly
                      // overlap. While split screen is active the
                      // partner track's inset hides — the partner
                      // is in the split layout instead.
                      final int editMsInsets = _editPositionMs(
                        value.position.inMilliseconds,
                      );
                      final ({int track, OverlayClip entry})? splitInsets =
                          _splitPartnerAt(editMsInsets);
                      final List<Widget> insets = <Widget>[];
                      for (int t = 0; t < _vPlayers.length; t++) {
                        if (splitInsets != null && splitInsets.track == t) {
                          continue;
                        }
                        final VideoPlayerController? overlay =
                            _vPlayers[t].controller;
                        if (overlay == null ||
                            !overlay.value.isInitialized ||
                            _vPlayers[t].activeIndex < 0) {
                          continue;
                        }
                        insets.add(
                          Positioned(
                            right: 10.0 + t * 12,
                            bottom: 10.0 + t * 12,
                            width: constraints.maxWidth * 0.35,
                            child: Container(
                              decoration: BoxDecoration(
                                border:
                                    Border.all(color: VydraColors.border),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(9),
                                child: AspectRatio(
                                  aspectRatio: _safeAspectRatio(overlay),
                                  child: VideoPlayer(overlay),
                                ),
                              ),
                            ),
                          ),
                        );
                      }
                      if (insets.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: Stack(children: insets),
                      );
                    },
                  ),
                  // The image overlays (Phase C): over the PiP
                  // insets, under the texts — the stacking the
                  // export's composite pass uses (video overlays
                  // first, then images in list order; texts are
                  // burned in by the earlier Media3 pass). Each
                  // evaluates its animation and its tracked-point
                  // attachment at the playhead, exactly as the
                  // GL pass evaluates them per frame. Dragging
                  // moves the centre; a tap selects it for the
                  // Overlays panel.
                  ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: controller,
                    builder: (
                      BuildContext context,
                      VideoPlayerValue value,
                      Widget? child,
                    ) {
                      if (_previewingExport || _imageOverlays.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      final int editMs = _editPositionMs(
                        value.position.inMilliseconds,
                      );
                      final List<ImageOverlay> visible = _imageOverlays
                          .where(
                            (ImageOverlay o) =>
                                editMs >= o.startMs && editMs < o.endMs,
                          )
                          .toList();
                      if (visible.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: Stack(
                          children: <Widget>[
                            for (final ImageOverlay item in visible)
                              Positioned.fill(
                                child: LayoutBuilder(
                                  builder: (
                                    BuildContext context,
                                    BoxConstraints box,
                                  ) {
                                    final AnimFrame af = evaluateAnim(
                                      item.anim,
                                      editMs,
                                      item.startMs,
                                      item.endMs,
                                    );
                                    final ({double x, double y}) centre =
                                        _trackedCentre(
                                      item.trackId,
                                      item.x,
                                      item.y,
                                      editMs,
                                    );
                                    final double cx = centre.x + af.dx;
                                    final double cy = centre.y + af.dy;
                                    final double w = item.scale *
                                        af.scaleMul *
                                        box.maxWidth;
                                    return Align(
                                      alignment: Alignment(
                                        cx * 2 - 1,
                                        cy * 2 - 1,
                                      ),
                                      child: GestureDetector(
                                        onTap: () {
                                          setState(() {
                                            _selectedImageOverlayId =
                                                item.id;
                                            _fxPanel = 'overlays';
                                          });
                                        },
                                        onPanStart: (_) {
                                          _overlayDragActive = true;
                                        },
                                        onPanCancel: () {
                                          _overlayDragActive = false;
                                        },
                                        onPanUpdate: (
                                          DragUpdateDetails details,
                                        ) {
                                          _updateImageOverlay(
                                            item.id,
                                            (ImageOverlay o) =>
                                                o.copyWith(
                                              x: (o.x +
                                                      details.delta.dx /
                                                          box.maxWidth)
                                                  .clamp(0.0, 1.0)
                                                  .toDouble(),
                                              y: (o.y +
                                                      details.delta.dy /
                                                          box.maxHeight)
                                                  .clamp(0.0, 1.0)
                                                  .toDouble(),
                                            ),
                                            persist: false,
                                          );
                                        },
                                        onPanEnd: (_) {
                                          _overlayDragActive = false;
                                          _persistImageOverlays();
                                        },
                                        child: Opacity(
                                          opacity: (item.opacity *
                                                  af.opacityMul)
                                              .clamp(0.0, 1.0)
                                              .toDouble(),
                                          child: Transform.rotate(
                                            angle: (item.rotationDeg +
                                                    af.rotationDegAdd) *
                                                0.017453292519943295,
                                            child: Container(
                                              decoration: BoxDecoration(
                                                border: Border.all(
                                                  color:
                                                      _selectedImageOverlayId ==
                                                              item.id
                                                          ? VydraColors
                                                              .silver
                                                          : Colors
                                                              .transparent,
                                                  width: 1,
                                                ),
                                              ),
                                              child: Image.file(
                                                File(item.sourcePath),
                                                width: w,
                                                fit: BoxFit.contain,
                                                errorBuilder: (
                                                  BuildContext context,
                                                  Object error,
                                                  StackTrace? stackTrace,
                                                ) {
                                                  return SizedBox(
                                                    width: w,
                                                    height: w * 0.6,
                                                    child: const Icon(
                                                      Icons
                                                          .broken_image_outlined,
                                                      color: VydraColors
                                                          .textTertiary,
                                                    ),
                                                  );
                                                },
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  },
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                  // The particle layers (Phase C): an APPROXIMATE
                  // preview of the export's procedural particles
                  // — a few dozen points in the same family
                  // (drift / twinkle / fall), drawn over
                  // everything. The export's GL render is the
                  // real effect.
                  ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: controller,
                    builder: (
                      BuildContext context,
                      VideoPlayerValue value,
                      Widget? child,
                    ) {
                      if (_previewingExport || _particles.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      final int editMs = _editPositionMs(
                        value.position.inMilliseconds,
                      );
                      final List<ParticleLayer> active = _particles
                          .where(
                            (ParticleLayer p) =>
                                editMs >= p.startMs && editMs < p.endMs,
                          )
                          .toList();
                      if (active.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: IgnorePointer(
                          child: CustomPaint(
                            painter: _ParticlesPainter(
                              layers: active,
                              editMs: editMs,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  // The text overlays, over the picture (and over
                  // the PiP insets): the ones whose window holds
                  // the playhead, centred at their (x, y) frame
                  // fractions — the same centre anchor the export
                  // uses. Tapping one selects it and opens its
                  // panel; dragging moves it. While an export is
                  // previewed the texts are IN the file already,
                  // so the layer hides rather than doubling them.
                  ValueListenableBuilder<VideoPlayerValue>(
                    valueListenable: controller,
                    builder: (
                      BuildContext context,
                      VideoPlayerValue value,
                      Widget? child,
                    ) {
                      if (_previewingExport || _texts.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      final int editMs = _editPositionMs(
                        value.position.inMilliseconds,
                      );
                      final List<TextItem> visible = _texts
                          .where(
                            (TextItem t) =>
                                editMs >= t.startMs && editMs < t.endMs,
                          )
                          .toList();
                      if (visible.isEmpty) {
                        return const SizedBox.shrink();
                      }
                      return Positioned.fill(
                        child: Stack(
                          children: <Widget>[
                            for (final TextItem item in visible)
                              Positioned.fill(
                                child: Align(
                                  // The evaluated centre: the
                                  // authored centre plus the
                                  // tracked-point offset and the
                                  // animation's slide offset at
                                  // the playhead (the preview
                                  // evaluates smoothly; the
                                  // export's text render is
                                  // stepped — see project.dart).
                                  alignment: Alignment(
                                    ((_trackedCentre(
                                              item.trackId,
                                              item.x,
                                              item.y,
                                              editMs,
                                            ).x +
                                            evaluateAnim(
                                              item.anim,
                                              editMs,
                                              item.startMs,
                                              item.endMs,
                                            ).dx) *
                                            2 -
                                        1),
                                    ((_trackedCentre(
                                              item.trackId,
                                              item.x,
                                              item.y,
                                              editMs,
                                            ).y +
                                            evaluateAnim(
                                              item.anim,
                                              editMs,
                                              item.startMs,
                                              item.endMs,
                                            ).dy) *
                                            2 -
                                        1),
                                  ),
                                  child: Opacity(
                                    opacity: evaluateAnim(
                                      item.anim,
                                      editMs,
                                      item.startMs,
                                      item.endMs,
                                    ).opacityMul.clamp(0.0, 1.0).toDouble(),
                                    child: Transform.rotate(
                                      angle: evaluateAnim(
                                            item.anim,
                                            editMs,
                                            item.startMs,
                                            item.endMs,
                                          ).rotationDegAdd *
                                          0.017453292519943295,
                                      child: Transform.scale(
                                        scale: evaluateAnim(
                                          item.anim,
                                          editMs,
                                          item.startMs,
                                          item.endMs,
                                        ).scaleMul,
                                        child: GestureDetector(
                                    onTap: () {
                                      setState(() {
                                        _selectedTextId = item.id;
                                        _textOpen = true;
                                        _trimOpen = false;
                                        _speedOpen = false;
                                      });
                                    },
                                    onPanStart: (_) {
                                      _overlayDragActive = true;
                                    },
                                    onPanCancel: () {
                                      _overlayDragActive = false;
                                    },
                                    onPanUpdate: (
                                      DragUpdateDetails details,
                                    ) {
                                      _updateText(
                                        item.id,
                                        (TextItem t) => t.copyWith(
                                          x: (t.x +
                                                  details.delta.dx /
                                                      constraints.maxWidth)
                                              .clamp(0.0, 1.0)
                                              .toDouble(),
                                          y: (t.y +
                                                  details.delta.dy /
                                                      constraints.maxHeight)
                                              .clamp(0.0, 1.0)
                                              .toDouble(),
                                        ),
                                        persist: false,
                                      );
                                    },
                                    onPanEnd: (_) {
                                      _overlayDragActive = false;
                                      _persistTexts();
                                    },
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        border: Border.all(
                                          color:
                                              _selectedTextId == item.id
                                                  ? VydraColors.silver
                                                  : Colors.transparent,
                                          width: 1,
                                        ),
                                        borderRadius:
                                            BorderRadius.circular(4),
                                      ),
                                      child: Text(
                                        item.text,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontSize: item.size *
                                              constraints.maxHeight *
                                              0.07,
                                          color: Color(item.colorArgb),
                                          fontWeight: item.bold
                                              ? FontWeight.bold
                                              : FontWeight.normal,
                                          shadows: const <Shadow>[
                                            Shadow(
                                              color: Color(0x8A000000),
                                              blurRadius: 4,
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      );
                    },
                  ),
                  // The point-track tap layer (Phase C): while
                  // the 3D Track panel's tap mode is on, a tap
                  // anywhere on the stage is the point to track
                  // on the target clip — the tap's position in
                  // frame fractions starts the native pass.
                  if (_trackTapMode)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapDown: (TapDownDetails details) {
                          final RenderBox? box =
                              context.findRenderObject() as RenderBox?;
                          if (box == null) return;
                          final Offset local =
                              box.globalToLocal(details.globalPosition);
                          final double fx =
                              (local.dx / box.size.width).clamp(0.0, 1.0);
                          final double fy =
                              (local.dy / box.size.height).clamp(0.0, 1.0);
                          _runPointTrack(fx, fy);
                        },
                        child: Container(
                          decoration: BoxDecoration(
                            border: Border.all(
                              color: VydraColors.silver,
                              width: 1.5,
                            ),
                          ),
                          child: const Center(
                            child: Text(
                              'Tap the point to track',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: VydraColors.silver,
                                shadows: <Shadow>[
                                  Shadow(
                                    color: Color(0xAA000000),
                                    blurRadius: 6,
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
    }
    if (_videoMissing) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(
              Icons.videocam_off_outlined,
              size: 40,
              color: VydraColors.textTertiary,
            ),
            const SizedBox(height: 8),
            const Text(
              'Video file not found',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: VydraColors.textPrimary,
              ),
            ),
            const SizedBox(height: 4),
            const Text(
              'The clip moved or was deleted from this device.',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(height: 14),
            GlassButton.icon(
              onPressed: _importing ? null : _importVideo,
              icon: const Icon(Icons.file_upload_outlined, size: 18),
              label: const Text('Re-import video'),
            ),
          ],
        ),
      );
    }
    return GestureDetector(
      onTap: _importVideo,
      child: Container(
        color: Colors.transparent,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: VydraColors.surfaceFrosted,
                  shape: BoxShape.circle,
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Icon(
                  Icons.file_upload_outlined,
                  size: 26,
                  color: VydraColors.textSecondary,
                ),
              ),
              const SizedBox(height: 12),
              GlassButton.icon(
                onPressed: _importing ? null : _importVideo,
                icon: _importing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.video_library_outlined, size: 18),
                label: Text(_importing ? 'Importing…' : 'Import video'),
              ),
              const SizedBox(height: 8),
              const Text(
                'Tap to pick a clip from your gallery',
                style: TextStyle(
                  fontSize: 12,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  double _safeAspectRatio(VideoPlayerController controller) {
    final double ratio = controller.value.aspectRatio;
    if (ratio.isFinite && ratio > 0) return ratio;
    return 16 / 9;
  }
}

/// The Edit tab's trim card (M2 slice 2): start/end sliders bound to
/// the source duration, with time labels and a reset. Dragging the
/// start handle seeks the preview to the cut point; the range persists
/// on the project when a drag ends.
class _TrimCard extends StatelessWidget {
  const _TrimCard({
    required this.durationMs,
    required this.startMs,
    required this.endMs,
    required this.enabled,
    required this.onStartChanged,
    required this.onEndChanged,
    required this.onChangeEnd,
    required this.onReset,
    this.note,
    this.exportedDuration,
    this.endMaxMs,
  });

  /// The start slider's maximum: the full duration of the source
  /// the start handle edits.
  final int durationMs;

  /// The end slider's maximum, when it differs from [durationMs]:
  /// with the sliders bound to the whole edit's outer edges, the
  /// start handle edits the FIRST clip's source and the end
  /// handle the LAST clip's — different files, different lengths.
  /// Null means "same as [durationMs]" (the selected-clip and
  /// single-clip cases).
  final int? endMaxMs;

  final double startMs;
  final double endMs;

  /// Optional slim hint line under the summary (parts mode uses it
  /// to say the sliders trim the whole edit's outer edges).
  final String? note;

  /// Optional true exported length for the summary line — in parts
  /// mode end−start would include the deleted gaps, so the caller
  /// passes the kept-parts total instead.
  final Duration? exportedDuration;

  /// False while the preview shows the exported file — the sliders
  /// describe the source, so they lock until the user switches back.
  final bool enabled;
  final ValueChanged<double> onStartChanged;
  final ValueChanged<double> onEndChanged;
  final VoidCallback onChangeEnd;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    final Duration start = Duration(milliseconds: startMs.round());
    final Duration end = Duration(milliseconds: endMs.round());
    final bool isTrimmed =
        startMs > 0 || endMs < (endMaxMs ?? durationMs);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[VydraColors.surface, VydraColors.surfaceRaised],
        ),
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: VydraColors.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Icon(
                  Icons.content_cut,
                  size: 19,
                  color: VydraColors.accent,
                ),
              ),
              const SizedBox(width: 12),
              const Text(
                'Trim',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textPrimary,
                ),
              ),
              const Spacer(),
              if (isTrimmed)
                TextButton(
                  onPressed: enabled ? onReset : null,
                  child: const Text('Reset'),
                ),
            ],
          ),
          const SizedBox(height: 4),
          _TrimSliderRow(
            label: 'Start',
            time: _formatDuration(start),
            value: startMs,
            max: durationMs.toDouble(),
            enabled: enabled,
            onChanged: onStartChanged,
            onChangeEnd: onChangeEnd,
          ),
          _TrimSliderRow(
            label: 'End',
            time: _formatDuration(end),
            value: endMs,
            max: (endMaxMs ?? durationMs).toDouble(),
            enabled: enabled,
            onChanged: onEndChanged,
            onChangeEnd: onChangeEnd,
          ),
          const SizedBox(height: 2),
          Text(
            exportedDuration != null
                ? '${_formatDuration(exportedDuration!)} will be exported'
                : isTrimmed
                    ? '${_formatDuration(end - start)} will be exported'
                    : 'Full clip — drag the handles to trim',
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
          if (note != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              note!,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          ],
          if (!enabled) ...<Widget>[
            const SizedBox(height: 4),
            const Text(
              'You are previewing the export — switch back to the '
              'source to adjust the trim.',
              style: TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// The small dustbin button in the timeline's action row: a
/// 32px rounded square with a subtle red tint, so the
/// destructive meaning stays clear without a word of chrome.
/// The words live in the tooltip ('Delete clip') — and in the
/// tap handler, which is exactly the one the old text button
/// called.
class _DeleteIconButton extends StatelessWidget {
  const _DeleteIconButton({required this.onPressed});

  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: 'Delete clip',
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: const Color(0x29FF6B6B),
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: const Color(0x4DFF6B6B)),
          ),
          child: const Icon(
            Icons.delete_outline,
            size: 17,
            color: VydraColors.error,
          ),
        ),
      ),
    );
  }
}

/// A small square icon button in the dustbin button's style,
/// for undo/redo: neutral chrome, and dimmed right down while
/// its history stack is empty (the tap is disabled then too).
/// Lives in the timeline's action row and in the transport
/// header, both reading the same history state.
class _HistoryButton extends StatelessWidget {
  const _HistoryButton({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final bool enabled = onPressed != null;
    return Tooltip(
      message: tooltip,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            gradient: VydraColors.glassSheen,
            color: VydraColors.glassSurface,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: VydraColors.border),
          ),
          child: Icon(
            icon,
            size: 19,
            color: enabled
                ? VydraColors.silver
                : VydraColors.textTertiary,
          ),
        ),
      ),
    );
  }
}


/// Paints the Color Scopes payload: the luma waveform (one
/// column per payload column, brightness = density) or the RGB
/// parade (the three channels side by side, each in its own
/// colour). Graticule lines at 25/50/75% like the toolbox's
/// scope renders.
class _ScopesPainter extends CustomPainter {
  const _ScopesPainter(this.data, {required this.parade});

  final ScopesData data;
  final bool parade;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint bg = Paint()..color = const Color(0xFF0A0C0E);
    canvas.drawRect(Offset.zero & size, bg);
    final Paint graticule = Paint()
      ..color = const Color(0x2EFFFFFF)
      ..strokeWidth = 1;
    for (final double f in <double>[0.25, 0.5, 0.75]) {
      final double y = size.height * f;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), graticule);
    }
    final Paint paint = Paint();
    if (!parade) {
      final double colW = size.width / data.columns;
      final double binH = size.height / data.lumaBins;
      for (int c = 0; c < data.columns; c++) {
        for (int b = 0; b < data.lumaBins; b++) {
          final int v = data.lumaHist[c * data.lumaBins + b];
          if (v <= 0) continue;
          paint.color = Color.fromARGB(
            v,
            140,
            255,
            170,
          );
          canvas.drawRect(
            Rect.fromLTWH(
              c * colW,
              size.height - (b + 1) * binH,
              colW + 0.5,
              binH + 0.5,
            ),
            paint,
          );
        }
      }
      return;
    }
    final List<(List<int>, Color)> channels = <(List<int>, Color)>[
      (data.rHist, const Color(0xFFFF5252)),
      (data.gHist, const Color(0xFF69F0AE)),
      (data.bHist, const Color(0xFF448AFF)),
    ];
    final double sectionW = size.width / 3;
    final double colW = sectionW / data.columns;
    final double binH = size.height / data.channelBins;
    for (int ch = 0; ch < 3; ch++) {
      final (List<int>, Color) entry = channels[ch];
      for (int c = 0; c < data.columns; c++) {
        for (int b = 0; b < data.channelBins; b++) {
          final int v = entry.$1[c * data.channelBins + b];
          if (v <= 0) continue;
          paint.color = entry.$2.withAlpha(v);
          canvas.drawRect(
            Rect.fromLTWH(
              ch * sectionW + c * colW,
              size.height - (b + 1) * binH,
              colW + 0.5,
              binH + 0.5,
            ),
            paint,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_ScopesPainter oldDelegate) =>
      oldDelegate.data != data || oldDelegate.parade != parade;
}

/// The classic 1-D histogram for the Color Scopes panel
/// (audit F9: the native payload's per-column histograms were
/// computed but only ever painted as waveform/parade). The
/// per-column grids are summed across columns into one
/// distribution per channel: luma as a silver area, then R, G
/// and B as translucent areas in their own colours, each
/// series normalised to its own peak.
class _HistogramPainter extends CustomPainter {
  const _HistogramPainter(this.data);

  final ScopesData data;

  List<double> _summed(List<int> grid, int bins) {
    final List<double> out = List<double>.filled(bins, 0);
    if (bins <= 0 || data.columns <= 0) return out;
    for (int c = 0; c < data.columns; c++) {
      for (int b = 0; b < bins; b++) {
        final int i = c * bins + b;
        if (i < grid.length) out[b] += grid[i];
      }
    }
    double peak = 0;
    for (final double v in out) {
      if (v > peak) peak = v;
    }
    if (peak > 0) {
      for (int b = 0; b < bins; b++) {
        out[b] /= peak;
      }
    }
    return out;
  }

  void _area(Canvas canvas, Size size, List<double> series, Color color) {
    if (series.isEmpty) return;
    final Path path = Path()
      ..moveTo(0, size.height);
    for (int b = 0; b < series.length; b++) {
      final double x = (b + 0.5) / series.length * size.width;
      final double y = size.height * (1 - series[b]);
      path.lineTo(x, y);
    }
    path
      ..lineTo(size.width, size.height)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final Paint bg = Paint()..color = const Color(0xFF0A0C0E);
    canvas.drawRect(Offset.zero & size, bg);
    final Paint graticule = Paint()
      ..color = const Color(0x2EFFFFFF)
      ..strokeWidth = 1;
    for (final double f in <double>[0.25, 0.5, 0.75]) {
      final double y = size.height * f;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), graticule);
    }
    _area(
      canvas,
      size,
      _summed(data.lumaHist, data.lumaBins),
      const Color(0x59E8E8E8),
    );
    _area(
      canvas,
      size,
      _summed(data.rHist, data.channelBins),
      const Color(0x66FF5252),
    );
    _area(
      canvas,
      size,
      _summed(data.gHist, data.channelBins),
      const Color(0x6669F0AE),
    );
    _area(
      canvas,
      size,
      _summed(data.bHist, data.channelBins),
      const Color(0x66448AFF),
    );
  }

  @override
  bool shouldRepaint(_HistogramPainter oldDelegate) =>
      oldDelegate.data != data;
}

/// Draws the mask-blur region over the stage: the area outside
/// the region dimmed, the region outlined in silver — an oval
/// or a rectangle, matching the region's shape.
class _MaskRegionPainter extends CustomPainter {
  const _MaskRegionPainter(this.region);

  final MaskBlurRegion region;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Rect.fromLTWH(
      region.x * size.width,
      region.y * size.height,
      region.w * size.width,
      region.h * size.height,
    );
    final Path regionPath = Path();
    if (region.shape == 'oval') {
      regionPath.addOval(rect);
    } else {
      regionPath.addRect(rect);
    }
    final Path dim = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addPath(regionPath, Offset.zero);
    canvas.drawPath(dim, Paint()..color = const Color(0x59000000));
    canvas.drawPath(
      regionPath,
      Paint()
        ..color = VydraColors.silver
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(_MaskRegionPainter oldDelegate) =>
      oldDelegate.region.signature != region.signature;
}

/// One labelled grade slider row (M3 Adjust panel): the
/// parameter name, a −100..+100 slider in the trim rows'
/// chrome styling, and the signed value. Long-pressing the
/// label resets just this parameter to neutral.
/// The internally scrolling shell every open tool panel
/// sits in (panel layout round, 2026-12-05, from Sheroz's
/// device test: the Color Tools panel used to take nearly
/// the whole screen and crush the stage to a sliver). The
/// shell's HEIGHT comes from the flex split in the center
/// section (see _panelSlot): the panel takes its share of
/// the space it shares with the stage — ~45% collapsed,
/// ~75% expanded via the chevron at the shell's top-right —
/// and any content past that share scrolls INSIDE the
/// panel. Because the split is a flex ratio, the stage
/// always keeps its own share and the column can never
/// overflow, on any screen, in any state. Each panel
/// identity gets its own shell state (keyed by the caller),
/// so a panel always opens scrolled to the top.
class _PanelShell extends StatefulWidget {
  const _PanelShell({
    super.key,
    required this.expanded,
    required this.onToggleExpand,
    required this.child,
  });

  final bool expanded;
  final VoidCallback onToggleExpand;
  final Widget child;

  @override
  State<_PanelShell> createState() => _PanelShellState();
}

class _PanelShellState extends State<_PanelShell> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Align(
          alignment: Alignment.centerRight,
          child: IconButton(
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(
              minWidth: 32,
              minHeight: 24,
            ),
            iconSize: 20,
            tooltip: widget.expanded ? 'Collapse panel' : 'Expand panel',
            icon: Icon(
              widget.expanded ? Icons.expand_more : Icons.expand_less,
              color: VydraColors.textSecondary,
            ),
            onPressed: widget.onToggleExpand,
          ),
        ),
        Flexible(
          child: SingleChildScrollView(
            controller: _scroll,
            child: widget.child,
          ),
        ),
      ],
    );
  }
}

/// Track gradients for the grade sliders, by meaning (the
/// Lightroom cue): light values run black to white, temperature
/// blue to orange, tint green to magenta, saturation grey to the
/// full spectrum, hue the full rainbow.
const List<Color> kGradLight = <Color>[Color(0xFF000000), Color(0xFFFFFFFF)];
const List<Color> kGradContrast = <Color>[
  Color(0xFFD6D6D6),
  Color(0xFF8A8A8A),
  Color(0xFF2E2E2E),
];
const List<Color> kGradFade = <Color>[Color(0xFF3A3A3A), Color(0xFFC9C9C9)];
const List<Color> kGradSaturation = <Color>[
  Color(0xFF8E8E93),
  Color(0xFFE74C3C),
  Color(0xFFF39C12),
  Color(0xFFF1C40F),
  Color(0xFF2ECC71),
  Color(0xFF3498DB),
  Color(0xFF9B59B6),
];
const List<Color> kGradVibrance = <Color>[
  Color(0xFF8E8E93),
  Color(0xFFB06A5F),
  Color(0xFFC0A062),
  Color(0xFFBDBB7A),
  Color(0xFF7FA98C),
  Color(0xFF7A9BB5),
  Color(0xFF9A86AD),
];
const List<Color> kGradTemperature = <Color>[
  Color(0xFF2D7DD2),
  Color(0xFFB8C4CE),
  Color(0xFFFF9E45),
];
const List<Color> kGradTint = <Color>[
  Color(0xFF37D67A),
  Color(0xFFB9B9B9),
  Color(0xFFFF4FD8),
];
const List<Color> kGradHue = <Color>[
  Color(0xFFE53935),
  Color(0xFFFB8C00),
  Color(0xFFFDD835),
  Color(0xFF43A047),
  Color(0xFF26C6DA),
  Color(0xFF1E88E5),
  Color(0xFF8E24AA),
  Color(0xFFE53935),
];
const List<Color> kGradVignette = <Color>[
  Color(0xFFEDEDED),
  Color(0xFF000000),
];

class _GradeSliderRow extends StatelessWidget {
  const _GradeSliderRow({
    required this.label,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
    required this.onReset,
    this.min = -100,
    this.gradient,
  });

  final String label;
  final int value;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;
  final VoidCallback onReset;

  /// The slider's lower bound: −100 for the signed grade
  /// parameters, 0 for the Effects amounts.
  final int min;

  /// The Lightroom treatment (glow-up round): when set, the
  /// track paints THIS gradient — a gradient that MEANS the
  /// parameter (blue→orange for Temperature, grey→rainbow
  /// for Saturation, black→white for the Light family…) —
  /// under a chrome thumb, instead of the flat accent track.
  /// The gradient bar sits behind a transparent-tracked
  /// slider, so the drag behaviour is the platform's own.
  final List<Color>? gradient;

  @override
  Widget build(BuildContext context) {
    final SliderThemeData theme = gradient == null
        ? SliderTheme.of(context).copyWith(
            activeTrackColor: VydraColors.accent,
            inactiveTrackColor: const Color(0x3DFFFFFF),
            thumbColor: VydraColors.accent,
            trackHeight: 3,
            thumbShape: const RoundSliderThumbShape(
              enabledThumbRadius: 7,
            ),
            overlayShape: const RoundSliderOverlayShape(
              overlayRadius: 14,
            ),
          )
        : SliderTheme.of(context).copyWith(
            activeTrackColor: Colors.transparent,
            inactiveTrackColor: Colors.transparent,
            thumbColor: VydraColors.silver,
            trackHeight: 4,
            thumbShape: const RoundSliderThumbShape(
              enabledThumbRadius: 8,
            ),
            overlayShape: const RoundSliderOverlayShape(
              overlayRadius: 14,
            ),
          );
    final Widget slider = SliderTheme(
      data: theme,
      child: Slider(
        value: value.toDouble(),
        min: min.toDouble(),
        max: 100,
        onChanged: onChanged,
        onChangeEnd: (_) => onChangeEnd(),
      ),
    );
    return Row(
      children: <Widget>[
        SizedBox(
          width: 84,
          child: GestureDetector(
            onLongPress: onReset,
            behavior: HitTestBehavior.opaque,
            child: Text(
              label,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
          ),
        ),
        Expanded(
          child: gradient == null
              ? slider
              : Stack(
                  alignment: Alignment.center,
                  children: <Widget>[
                    Positioned(
                      left: 12,
                      right: 12,
                      child: Container(
                        height: 4,
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: gradient!),
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    slider,
                  ],
                ),
        ),
        SizedBox(
          width: 36,
          child: Text(
            (value > 0 && min < 0) ? '+$value' : '$value',
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

/// A pure hue colour (HSV saturation/value 1) at [deg] degrees,
/// as (r, g, b) in 0..1 — the wheel's puck math. A unit hue
/// colour always has one component at 1.0, so a stored tint's
/// strength is its largest component and its hue round-trips.
(double, double, double) _wheelHueColour(double deg) {
  final double h = deg % 360.0;
  final double x = 1.0 - ((h / 60.0) % 2.0 - 1.0).abs();
  if (h < 60) return (1.0, x, 0.0);
  if (h < 120) return (x, 1.0, 0.0);
  if (h < 180) return (0.0, 1.0, x);
  if (h < 240) return (0.0, x, 1.0);
  if (h < 300) return (x, 0.0, 1.0);
  return (1.0, 0.0, x);
}

/// The hue (degrees) of an (r, g, b) colour, 0 when grey.
double _wheelHueOf(double r, double g, double b) {
  final double mx = math.max(r, math.max(g, b));
  final double mn = math.min(r, math.min(g, b));
  final double d = mx - mn;
  if (d < 1e-9) return 0;
  double h;
  if (mx == r) {
    h = 60.0 * (((g - b) / d) % 6.0);
  } else if (mx == g) {
    h = 60.0 * ((b - r) / d + 2.0);
  } else {
    h = 60.0 * ((r - g) / d + 4.0);
  }
  if (h < 0) h += 360.0;
  return h;
}

/// One colour wheel (Shadows / Midtones / Highlights): a hue
/// disc, desaturated toward the centre, with a draggable puck —
/// direction is hue, distance is strength. Double-tap resets.
/// The tint itself lives in the project's GradeSettings; this
/// widget only renders and reports it.
class _ColorWheel extends StatelessWidget {
  const _ColorWheel({
    required this.label,
    required this.tintR,
    required this.tintG,
    required this.tintB,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String label;
  final double tintR;
  final double tintG;
  final double tintB;
  final void Function(double r, double g, double b) onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) {
    final double strength = math.max(
      tintR.abs(),
      math.max(tintG.abs(), tintB.abs()),
    );
    final double hueDeg = strength > 1e-4
        ? _wheelHueOf(
            tintR / strength,
            tintG / strength,
            tintB / strength,
          )
        : 0.0;
    final (double hr, double hg, double hb) = _wheelHueColour(hueDeg);
    final Color puckColor = strength > 1e-4
        ? Color.fromARGB(
            255,
            (hr * 255).round(),
            (hg * 255).round(),
            (hb * 255).round(),
          )
        : const Color(0xFF8E8E93);
    return Column(
      children: <Widget>[
        AspectRatio(
          aspectRatio: 1,
          child: LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double size = constraints.maxWidth;
              final Offset centre = Offset(size / 2, size / 2);
              final double radius = size / 2 - 4;
              final double ang = (hueDeg - 90.0) * math.pi / 180.0;
              final Offset puck = strength > 1e-4
                  ? centre +
                        Offset(math.cos(ang), math.sin(ang)) *
                            (strength * radius)
                  : centre;
              void handle(Offset local) {
                final Offset v = local - centre;
                final double len = v.distance;
                if (len < 1e-3) {
                  onChanged(0, 0, 0);
                  return;
                }
                final double s = math.min(len / radius, 1.0);
                double deg =
                    math.atan2(v.dy, v.dx) * 180.0 / math.pi + 90.0;
                if (deg < 0) deg += 360.0;
                final (double cr, double cg, double cb) =
                    _wheelHueColour(deg);
                onChanged(cr * s, cg * s, cb * s);
              }

              return GestureDetector(
                onPanStart: (DragStartDetails d) =>
                    handle(d.localPosition),
                onPanUpdate: (DragUpdateDetails d) =>
                    handle(d.localPosition),
                onPanEnd: (_) => onChangeEnd(),
                onDoubleTap: () {
                  onChanged(0, 0, 0);
                  onChangeEnd();
                },
                child: CustomPaint(
                  painter: _WheelPainter(puck: puck, puckColor: puckColor),
                  child: const SizedBox.expand(),
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w600,
            color: VydraColors.textSecondary,
          ),
        ),
      ],
    );
  }
}

/// Paints the wheel: a true-hue sweep disc (stops sampled every
/// 30 degrees so the disc matches the puck's HSV math),
/// desaturated toward the centre, with a chrome-ringed puck.
class _WheelPainter extends CustomPainter {
  _WheelPainter({required this.puck, required this.puckColor});

  final Offset puck;
  final Color puckColor;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset centre = Offset(size.width / 2, size.height / 2);
    final double radius = math.min(size.width, size.height) / 2 - 4;
    final Rect rect = Rect.fromCircle(center: centre, radius: radius);
    final Paint huePaint = Paint()
      ..shader = const SweepGradient(
        colors: <Color>[
          Color(0xFFFF0000),
          Color(0xFFFF8000),
          Color(0xFFFFFF00),
          Color(0xFF80FF00),
          Color(0xFF00FF00),
          Color(0xFF00FF80),
          Color(0xFF00FFFF),
          Color(0xFF0080FF),
          Color(0xFF0000FF),
          Color(0xFF8000FF),
          Color(0xFFFF00FF),
          Color(0xFFFF0080),
          Color(0xFFFF0000),
        ],
        transform: GradientRotation(-math.pi / 2),
      ).createShader(rect);
    canvas.drawCircle(centre, radius, huePaint);
    final Paint corePaint = Paint()
      ..shader = RadialGradient(
        colors: <Color>[
          Colors.white.withValues(alpha: 0.92),
          Colors.white.withValues(alpha: 0.0),
        ],
        stops: const <double>[0.0, 0.72],
      ).createShader(rect);
    canvas.drawCircle(centre, radius, corePaint);
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = VydraColors.border,
    );
    canvas.drawCircle(puck, 11, Paint()..color = const Color(0x59000000));
    canvas.drawCircle(
      puck,
      10,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5
        ..color = VydraColors.silver,
    );
    canvas.drawCircle(puck, 8.5, Paint()..color = puckColor);
  }

  @override
  bool shouldRepaint(_WheelPainter oldDelegate) =>
      oldDelegate.puck != puck || oldDelegate.puckColor != puckColor;
}

/// A rotary dial for a hero grade parameter (Premium Feel
/// round, from Sheroz's luxury-editor reference): a gold arc
/// sweeping 270 degrees, the numeric value in the centre.
/// Drag vertically to turn it (up = more), double-tap resets.
/// The value itself lives in GradeSettings; the dial only
/// renders and reports, like the wheels.
/// The transport's rotary SPEED dial (VYDRA STUDIO design):
/// a 44 px gold-ring dial on a log scale from 0.25x to 4x.
/// Drag vertically to sweep (the centre label follows the
/// drag), release to apply through the same speed path the
/// Speed panel uses, double-tap to return to 1x. Beside it,
/// the range caption from the mockup ("0.25x – 4x").
class _SpeedDial extends StatefulWidget {
  const _SpeedDial({
    required this.speed,
    required this.enabled,
    required this.onApply,
  });

  final double speed;
  final bool enabled;
  final ValueChanged<double> onApply;

  @override
  State<_SpeedDial> createState() => _SpeedDialState();
}

class _SpeedDialState extends State<_SpeedDial> {
  double? _dragSpeed;

  static double _tOf(double s) =>
      (math.log(s) - math.log(0.25)) / (math.log(4) - math.log(0.25));

  static double _speedOf(double t) => math.exp(
        math.log(0.25) + t.clamp(0.0, 1.0) * (math.log(4) - math.log(0.25)),
      );

  static String _label(double s) {
    if ((s - s.roundToDouble()).abs() < 0.005) return '${s.round()}×';
    return '${s.toStringAsFixed(2)}×';
  }

  double get _shown => _dragSpeed ?? widget.speed;

  @override
  Widget build(BuildContext context) {
    final Widget dial = GestureDetector(
      onVerticalDragStart: widget.enabled
          ? (_) => setState(() => _dragSpeed = widget.speed)
          : null,
      onVerticalDragUpdate: widget.enabled
          ? (DragUpdateDetails d) {
              final double t = _tOf(_dragSpeed ?? widget.speed) -
                  d.delta.dy * 0.005;
              setState(() => _dragSpeed = _speedOf(t));
            }
          : null,
      onVerticalDragEnd: widget.enabled
          ? (_) {
              final double? s = _dragSpeed;
              setState(() => _dragSpeed = null);
              if (s != null) {
                // Snap home to exactly 1x when close — the
                // neutral rate should be easy to land on.
                widget.onApply((s - 1.0).abs() < 0.04 ? 1.0 : s);
              }
            }
          : null,
      onDoubleTap: widget.enabled ? () => widget.onApply(1.0) : null,
      child: SizedBox(
        width: 44,
        height: 44,
        child: CustomPaint(
          painter: _DialPainter(fraction: _tOf(_shown)),
          child: Center(
            child: Text(
              _label(_shown),
              style: const TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: VydraColors.silver,
              ),
            ),
          ),
        ),
      ),
    );
    return Opacity(
      opacity: widget.enabled ? 1 : 0.35,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          dial,
          const SizedBox(width: 7),
          const Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'SPEED',
                style: TextStyle(
                  fontSize: 8,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.4,
                  color: VydraColors.textTertiary,
                ),
              ),
              SizedBox(height: 1),
              Text(
                '0.25x – 4x',
                style: TextStyle(
                  fontSize: 9.5,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textSecondary,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The Adjust card's Curves mini-glyph: a tiny grid with a
/// gold S-curve — an icon, not data.
class _MiniCurvePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Paint grid = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6
      ..color = VydraColors.border;
    canvas.drawRect(
      Rect.fromLTWH(0.5, 0.5, size.width - 1, size.height - 1),
      grid,
    );
    canvas.drawLine(
      Offset(size.width / 2, 0),
      Offset(size.width / 2, size.height),
      grid,
    );
    canvas.drawLine(
      Offset(0, size.height / 2),
      Offset(size.width, size.height / 2),
      grid,
    );
    final Path curve = Path()
      ..moveTo(1, size.height - 1)
      ..cubicTo(
        size.width * 0.35,
        size.height - 1,
        size.width * 0.4,
        size.height * 0.45,
        size.width / 2,
        size.height / 2,
      )
      ..cubicTo(
        size.width * 0.6,
        size.height * 0.55,
        size.width * 0.65,
        1,
        size.width - 1,
        1,
      );
    canvas.drawPath(
      curve,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..color = VydraColors.accent,
    );
  }

  @override
  bool shouldRepaint(_MiniCurvePainter oldDelegate) => false;
}

class _DialControl extends StatelessWidget {
  const _DialControl({
    required this.label,
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String label;
  final int value;
  final ValueChanged<int> onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        GestureDetector(
          onVerticalDragUpdate: (DragUpdateDetails d) {
            final int next = (value - d.delta.dy * 0.6)
                .round()
                .clamp(-100, 100);
            if (next != value) onChanged(next);
          },
          onVerticalDragEnd: (_) => onChangeEnd(),
          onDoubleTap: () {
            onChanged(0);
            onChangeEnd();
          },
          child: SizedBox(
            width: 58,
            height: 58,
            child: CustomPaint(
              painter: _DialPainter(fraction: (value + 100) / 200),
              child: Center(
                child: Text(
                  value == 0 ? '0' : (value > 0 ? '+$value' : '$value'),
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: VydraColors.silver,
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w600,
            color: VydraColors.textSecondary,
          ),
        ),
      ],
    );
  }
}

/// Paints the dial: a frosted disc, the 270-degree track, and
/// the gold value arc.
class _DialPainter extends CustomPainter {
  _DialPainter({required this.fraction});

  final double fraction;

  @override
  void paint(Canvas canvas, Size size) {
    final Offset centre = Offset(size.width / 2, size.height / 2);
    final double radius = size.width / 2 - 3;
    canvas.drawCircle(
      centre,
      radius,
      Paint()..color = VydraColors.surfaceFrosted,
    );
    canvas.drawCircle(
      centre,
      radius,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = VydraColors.border,
    );
    final Rect arcRect = Rect.fromCircle(center: centre, radius: radius - 2);
    canvas.drawArc(
      arcRect,
      math.pi * 0.75,
      math.pi * 1.5,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = VydraColors.border,
    );
    if (fraction > 0) {
      canvas.drawArc(
        arcRect,
        math.pi * 0.75,
        math.pi * 1.5 * fraction,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..color = VydraColors.silver,
      );
      // The gold thumb dot riding the arc's end (the
      // reference dial's signature detail).
      final double endAngle =
          math.pi * 0.75 + math.pi * 1.5 * fraction;
      final Offset dot = Offset(
        centre.dx + (radius - 2) * math.cos(endAngle),
        centre.dy + (radius - 2) * math.sin(endAngle),
      );
      canvas.drawCircle(dot, 4, Paint()..color = const Color(0xFF8E7553));
      canvas.drawCircle(dot, 3, Paint()..color = const Color(0xFFEACC9C));
    }
  }

  @override
  bool shouldRepaint(_DialPainter oldDelegate) =>
      oldDelegate.fraction != fraction;
}

/// One labelled trim slider row: "Start", the slider, and its time.
class _TrimSliderRow extends StatelessWidget {
  const _TrimSliderRow({
    required this.label,
    required this.time,
    required this.value,
    required this.max,
    required this.enabled,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final String label;
  final String time;
  final double value;
  final double max;
  final bool enabled;
  final ValueChanged<double> onChanged;
  final VoidCallback onChangeEnd;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 38,
          child: Text(
            label,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              activeTrackColor: VydraColors.accent,
              inactiveTrackColor: const Color(0x3DFFFFFF),
              thumbColor: VydraColors.accent,
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 7,
              ),
              overlayShape: const RoundSliderOverlayShape(
                overlayRadius: 14,
              ),
            ),
            child: Slider(
              value: value.clamp(0.0, max).toDouble(),
              max: max > 0 ? max : 1,
              onChanged: enabled ? onChanged : null,
              onChangeEnd: enabled ? (_) => onChangeEnd() : null,
            ),
          ),
        ),
        SizedBox(
          width: 36,
          child: Text(
            time,
            textAlign: TextAlign.right,
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}

/// The stage's particle preview painter (Phase C): an
/// APPROXIMATION of the composite pass's procedural particles —
/// the same preset families and motion model as
/// particle_effects.py (seeded per-particle start, radius,
/// speed scale and sway phase; dust drifts, sparkles twinkle,
/// snow falls), at preview counts. The export's GL render is
/// the real effect; this only has to feel like it.
class _ParticlesPainter extends CustomPainter {
  const _ParticlesPainter({required this.layers, required this.editMs});

  final List<ParticleLayer> layers;
  final int editMs;

  /// A deterministic 0..1 hash (the same spirit as the native
  /// pass's seeded RNG, not the same stream).
  static double _hash(int n) {
    int x = (n * 1103515245 + 12345) & 0x7fffffff;
    x = (x ^ (x >> 13)) & 0x7fffffff;
    x = (x * 1103515245 + 12345) & 0x7fffffff;
    return x / 0x7fffffff;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final Paint paint = Paint();
    for (int li = 0; li < layers.length; li++) {
      final ParticleLayer layer = layers[li];
      final double t = (editMs - layer.startMs) / 1000.0;
      // (max count, speedY px/s, sway px, rMin, rMax, colour,
      // base opacity) — the native preset table at preview scale.
      final (int, double, double, double, double, Color, double) p =
          switch (layer.preset) {
        'snow' => (70, 110.0, 35.0, 1.5, 4.5, const Color(0xFFF5FAFF), 0.8),
        'sparkles' => (
            50,
            -12.0,
            15.0,
            1.5,
            3.5,
            const Color(0xFFFFF2BF),
            0.85,
          ),
        _ => (60, 15.0, 22.0, 1.0, 2.5, const Color(0xFFE6E1D2), 0.45),
      };
      final int count = (p.$1 * layer.intensity / 100).round();
      final double sizeScale = size.height / 720;
      for (int i = 0; i < count; i++) {
        final int seed = (li + 1) * 7919 + i * 6;
        final double x0 = _hash(seed);
        final double y0 = _hash(seed + 1);
        final double radius = p.$4 + _hash(seed + 2) * (p.$5 - p.$4);
        final double speedScale = 0.6 + _hash(seed + 3) * 0.8;
        final double phase = _hash(seed + 4) * 6.2832;
        final double freq = 0.8 + _hash(seed + 5) * 1.4;
        double x = (x0 * size.width + math.sin(t * freq + phase) * p.$3) %
            size.width;
        if (x < 0) x += size.width;
        double y = (y0 * size.height + t * p.$2 * speedScale) % size.height;
        if (y < 0) y += size.height;
        final double twinkle = layer.preset == 'sparkles'
            ? 0.5 + 0.5 * math.sin(t * 3 * freq + phase)
            : 1.0;
        final double alpha =
            (p.$7 * layer.intensity / 100 * twinkle).clamp(0.0, 1.0);
        paint.color = Color(
          (p.$6.value & 0x00FFFFFF) | ((alpha * 255).round() << 24),
        );
        canvas.drawCircle(
          Offset(x, y),
          math.max(0.6, radius * sizeScale),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ParticlesPainter oldDelegate) {
    return oldDelegate.editMs != editMs || oldDelegate.layers != layers;
  }
}

/// The Export tab's export card (M2 slice 2): runs the trim export
/// through the mobile_video_pro engine, shows live progress, then the
/// saved file with a play-export preview toggle. Plugin errors land
/// here as readable text, never a crash. Photo projects get a graceful
/// "comes later" note instead of the video export action.
class _ExportCard extends StatelessWidget {
  const _ExportCard({
    required this.photoProject,
    required this.hasVideo,
    required this.rangeLabel,
    required this.presetId,
    required this.onPresetChanged,
    required this.exporting,
    required this.progress,
    required this.exportedPath,
    required this.exportedSizeBytes,
    required this.errorMessage,
    required this.previewingExport,
    required this.onExport,
    required this.onTogglePreview,
    required this.onSaveToGallery,
    required this.onShare,
    this.extraNote,
    this.gradeNote,
    this.audioNote,
  });

  /// True for photo projects: the card explains that photo export
  /// comes later and hides the video export action.
  final bool photoProject;
  final bool hasVideo;
  final String rangeLabel;

  /// The selected export frame preset id ('source', 'reels',
  /// 'youtube', 'square') and its change handler — the chips
  /// under the range summary.
  final String presetId;
  final ValueChanged<String> onPresetChanged;

  /// Optional honesty line under the range summary — used to say
  /// which extra tracks are NOT rendered into the export yet.
  final String? extraNote;

  /// 'Color grade applied' while the project carries a
  /// non-neutral grade (M3) — the export renders the grade's
  /// LUT into the file; null when there is no grade.
  final String? gradeNote;

  /// Audio pipeline line (DJ round): shown while any clip/entry
  /// carries audio settings or a render, or normalize is on.
  final String? audioNote;
  final bool exporting;
  final double? progress;
  final String? exportedPath;
  final int? exportedSizeBytes;
  final String? errorMessage;
  final bool previewingExport;
  final VoidCallback onExport;
  final VoidCallback onTogglePreview;

  /// The finished export's way out of the app (audit F2):
  /// publish the MP4 into the device Movies library, and open
  /// the platform share sheet for it — the same ending the
  /// photo and audio exports already had.
  final VoidCallback onSaveToGallery;
  final VoidCallback onShare;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[VydraColors.surface, VydraColors.surfaceRaised],
        ),
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: VydraColors.accentSoft,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: VydraColors.border),
                ),
                child: const Icon(
                  Icons.ios_share,
                  size: 19,
                  color: VydraColors.accent,
                ),
              ),
              const SizedBox(width: 12),
              const Text(
                'Export video',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: VydraColors.textPrimary,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            photoProject
                ? 'Photo export comes later — this card exports '
                    'video projects.'
                : hasVideo
                    ? rangeLabel
                    : 'Import a video first (Edit tab).',
            style: const TextStyle(
              fontSize: 12,
              color: VydraColors.textSecondary,
            ),
          ),
          if (extraNote != null && hasVideo && !photoProject) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              extraNote!,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          ],
          if (gradeNote != null && hasVideo && !photoProject) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              gradeNote!,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          ],
          if (audioNote != null && hasVideo && !photoProject) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              audioNote!,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textTertiary,
              ),
            ),
          ],
          if (!photoProject && hasVideo) ...<Widget>[
            const SizedBox(height: 12),
            const Text(
              'Export size',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final ({String id, String label}) chip
                    in const <({String id, String label})>[
                  (id: 'source', label: 'Source'),
                  (id: 'reels', label: '9:16 · Reels / TikTok'),
                  (id: 'youtube', label: '16:9 · YouTube'),
                  (id: 'square', label: '1:1 · Square'),
                ])
                  GestureDetector(
                    onTap: () => onPresetChanged(chip.id),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      decoration: BoxDecoration(
                        color: presetId == chip.id
                            ? VydraColors.glassSelected
                            : VydraColors.surfaceFrosted,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: presetId == chip.id
                              ? VydraColors.silver
                              : VydraColors.border,
                        ),
                      ),
                      child: Text(
                        chip.label,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: presetId == chip.id
                              ? VydraColors.silver
                              : VydraColors.textSecondary,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (presetId != 'source')
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Text(
                  'The picture fills the chosen frame — edges that '
                  'do not fit are cropped, never squeezed or barred.',
                  style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textTertiary,
                  ),
                ),
              ),
          ],
          if (!photoProject) ...<Widget>[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SilverFilledButton.icon(
                onPressed: (hasVideo && !exporting) ? onExport : null,
                icon: exporting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.ios_share, size: 18),
                label: Text(exporting ? 'Exporting…' : 'Export video'),
              ),
            ),
          ],
          if (exporting) ...<Widget>[
            const SizedBox(height: 12),
            LinearProgressIndicator(
              value: progress,
              color: VydraColors.accent,
              backgroundColor: const Color(0x3DFFFFFF),
            ),
            const SizedBox(height: 6),
            Text(
              progress != null
                  ? '${(progress! * 100).round()}%'
                  : 'Rendering on this device…',
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
          ],
          if (errorMessage != null && !exporting) ...<Widget>[
            const SizedBox(height: 12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Icon(
                  Icons.error_outline,
                  size: 16,
                  color: VydraColors.error,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    errorMessage!,
                    style: const TextStyle(
                      fontSize: 12,
                      color: VydraColors.error,
                    ),
                  ),
                ),
              ],
            ),
          ],
          if (exportedPath != null && !exporting) ...<Widget>[
            const SizedBox(height: 14),
            Row(
              children: <Widget>[
                const Icon(
                  Icons.check_circle_outline,
                  size: 16,
                  color: VydraColors.accent,
                ),
                const SizedBox(width: 6),
                Text(
                  exportedSizeBytes != null
                      ? 'Export saved · ${_formatBytes(exportedSizeBytes!)}'
                      : 'Export saved',
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              exportedPath!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 11,
                color: VydraColors.textTertiary,
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              onPressed: onTogglePreview,
              icon: Icon(
                previewingExport ? Icons.undo : Icons.play_circle_outline,
                size: 18,
              ),
              label: Text(
                previewingExport ? 'Back to source' : 'Play export',
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: <Widget>[
                Expanded(
                  child: GlassButton.icon(
                    onPressed: onSaveToGallery,
                    icon: const Icon(Icons.video_library_outlined,
                        size: 16),
                    label: const Text('Save to gallery'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: GlassButton.icon(
                    onPressed: onShare,
                    icon: const Icon(Icons.share_outlined, size: 16),
                    label: const Text('Share'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// One compact tile in the tools strip: icon in a soft square over
/// a small label, ~50px wide, in a horizontally scrolling row. The
/// selected tile (Trim, while its sliders are expanded) takes the
/// accent — the design system's "active tool" moment. Premium tools
/// wear a tiny silver "Pass" tag on the icon square's corner.
class _DockTile extends StatefulWidget {
  const _DockTile({
    required this.icon,
    required this.label,
    this.selected = false,
    this.premium = false,
    this.onTap,
    this.accentColor,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool premium;
  final VoidCallback? onTap;

  /// The tile's signature colour (glow-up addition): taken
  /// from [accentColor] when given, else looked up by label
  /// in kToolAccentColors. Null keeps the chrome treatment.
  final Color? accentColor;

  @override
  State<_DockTile> createState() => _DockTileState();
}

class _DockTileState extends State<_DockTile> {
  bool _pressed = false;

  void _setPressed(bool value) {
    if (_pressed != value && mounted) {
      setState(() => _pressed = value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool selected = widget.selected;
    final bool premium = widget.premium;
    final Color? accent = widget.accentColor ?? kToolAccentColors[widget.label];
    final Widget iconBox = Container(
      width: 28,
      height: 28,
      decoration: BoxDecoration(
        // The signature colour tints the icon box (soft at
        // rest, stronger when selected); without one, the
        // original chrome treatment applies.
        color: accent != null
            ? accent.withValues(alpha: selected ? 0.32 : 0.16)
            : selected || premium
                ? VydraColors.accentSoft
                : VydraColors.surfaceFrosted,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(
          color: accent != null
              ? accent.withValues(alpha: selected ? 0.8 : 0.4)
              : VydraColors.border,
        ),
      ),
      child: Icon(
        widget.icon,
        size: 14,
        color: accent ??
            (selected
                ? VydraColors.accent
                : premium
                    ? VydraColors.silver
                    : VydraColors.textSecondary),
      ),
    );
    return InkWell(
      onTap: widget.onTap == null
          ? null
          : () {
              // Tile taps tick (Premium Feel round) — routed
              // through the settings-gated helper.
              VydraHaptics.tap();
              widget.onTap!();
            },
      onTapDown: (_) => _setPressed(true),
      onTapUp: (_) => _setPressed(false),
      onTapCancel: () => _setPressed(false),
      borderRadius: BorderRadius.circular(10),
      child: AnimatedScale(
        scale: _pressed ? 0.93 : 1.0,
        duration: const Duration(milliseconds: 110),
        curve: Curves.easeOut,
        child: Container(
          width: 50,
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (premium)
                Stack(
                  clipBehavior: Clip.none,
                  children: <Widget>[
                    iconBox,
                    Positioned(
                      top: -5,
                      right: -10,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 4,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: VydraColors.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(color: VydraColors.silver),
                        ),
                        child: const Text(
                          'Pass',
                          style: TextStyle(
                            fontSize: 8,
                            fontWeight: FontWeight.w700,
                            color: VydraColors.silver,
                          ),
                        ),
                      ),
                    ),
                  ],
                )
              else
                iconBox,
              const SizedBox(height: 3),
              Text(
                widget.label,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 9,
                  height: 1.1,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                  color: selected
                      ? VydraColors.textPrimary
                      : VydraColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One row in the editor's settings sheet.
class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, size: 22, color: VydraColors.textSecondary),
      title: Text(
        label,
        style: const TextStyle(
          fontSize: 15,
          color: VydraColors.textPrimary,
        ),
      ),
      trailing: const Icon(
        Icons.chevron_right,
        size: 18,
        color: VydraColors.textTertiary,
      ),
      onTap: onTap,
    );
  }
}

/// The Volume Envelope panel's curve: dB (top +12, bottom -60)
/// against clip-local time, piecewise-linear in dB like the
/// engine's envelope_gain_db, with draggable points.
class _EnvelopePainter extends CustomPainter {
  const _EnvelopePainter({
    required this.points,
    required this.durationMs,
    required this.selected,
  });

  final List<EnvelopePoint> points;
  final int durationMs;
  final int? selected;

  @override
  void paint(Canvas canvas, Size size) {
    final Paint bg = Paint()..color = const Color(0xFF101010);
    canvas.drawRect(Offset.zero & size, bg);
    final double zeroY = (12.0 / 72.0) * size.height;
    final Paint zeroLine = Paint()
      ..color = const Color(0xFF3A3A40)
      ..strokeWidth = 1;
    canvas.drawLine(Offset(0, zeroY), Offset(size.width, zeroY), zeroLine);
    double xFor(int tMs) =>
        durationMs <= 0 ? 0 : tMs / durationMs * size.width;
    double yFor(double db) => (12.0 - db) / 72.0 * size.height;
    final Paint line = Paint()
      ..color = VydraColors.silver
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    final Path path = Path();
    if (points.isEmpty) {
      path.moveTo(0, zeroY);
      path.lineTo(size.width, zeroY);
    } else {
      path.moveTo(0, yFor(points.first.db));
      for (final EnvelopePoint pt in points) {
        path.lineTo(xFor(pt.tMs), yFor(pt.db));
      }
      path.lineTo(size.width, yFor(points.last.db));
    }
    canvas.drawPath(path, line);
    for (int i = 0; i < points.length; i++) {
      final Offset c = Offset(xFor(points[i].tMs), yFor(points[i].db));
      final Paint dot = Paint()
        ..color = i == selected
            ? VydraColors.accent
            : VydraColors.silver;
      canvas.drawCircle(c, i == selected ? 6 : 4.5, dot);
    }
  }

  @override
  bool shouldRepaint(_EnvelopePainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.durationMs != durationMs ||
      oldDelegate.selected != selected;
}

/// The transparency checkerboard behind the photo canvas.
class _CheckerboardPainter extends CustomPainter {
  const _CheckerboardPainter();

  @override
  void paint(Canvas canvas, Size size) {
    const double cell = 14;
    final Paint light = Paint()..color = const Color(0xFF2A2A2E);
    final Paint dark = Paint()..color = const Color(0xFF1C1C1F);
    canvas.drawRect(Offset.zero & size, light);
    for (double y = 0; y < size.height; y += cell) {
      for (double x = 0; x < size.width; x += cell) {
        if (((x / cell).floor() + (y / cell).floor()) % 2 == 0) {
          canvas.drawRect(
            Rect.fromLTWH(
              x,
              y,
              math.min(cell, size.width - x),
              math.min(cell, size.height - y),
            ),
            dark,
          );
        }
      }
    }
  }

  @override
  bool shouldRepaint(_CheckerboardPainter oldDelegate) => false;
}

/// The selected photo layer's frame on the stage: its bounds
/// (canvas fractions) rotated by the layer's rotation, drawn
/// as a silver outline with corner marks. The composite shows
/// the layer itself; this is only the selection affordance.
class _LayerFramePainter extends CustomPainter {
  const _LayerFramePainter({required this.bounds, required this.rotationDeg});

  final Rect bounds;
  final double rotationDeg;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect rect = Rect.fromLTRB(
      bounds.left * size.width,
      bounds.top * size.height,
      bounds.right * size.width,
      bounds.bottom * size.height,
    );
    canvas.save();
    canvas.translate(rect.center.dx, rect.center.dy);
    canvas.rotate(rotationDeg * math.pi / 180.0);
    canvas.translate(-rect.center.dx, -rect.center.dy);
    final Paint border = Paint()
      ..color = VydraColors.silver
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRect(rect, border);
    final Paint corner = Paint()
      ..color = VydraColors.silver
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    const double arm = 10;
    for (final Offset c in <Offset>[
      rect.topLeft,
      rect.topRight,
      rect.bottomLeft,
      rect.bottomRight,
    ]) {
      final double sx = c.dx == rect.left ? 1 : -1;
      final double sy = c.dy == rect.top ? 1 : -1;
      canvas.drawLine(c, c + Offset(arm * sx, 0), corner);
      canvas.drawLine(c, c + Offset(0, arm * sy), corner);
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_LayerFramePainter oldDelegate) =>
      oldDelegate.bounds != bounds ||
      oldDelegate.rotationDeg != rotationDeg;
}

/// The in-progress mask stroke on the photo stage: the
/// polyline being painted, at the brush's size — white for
/// paint, red for erase, both translucent so the photo shows
/// through while drawing.
class _MaskStrokePainter extends CustomPainter {
  const _MaskStrokePainter({
    required this.points,
    required this.sizeFrac,
    required this.erase,
  });

  /// Flat canvas-fraction points [x0, y0, x1, y1, ...].
  final List<double> points;
  final double sizeFrac;
  final bool erase;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.length < 2) return;
    final Paint paint = Paint()
      ..color = erase
          ? const Color(0x99FF3B30)
          : const Color(0x99FFFFFF)
      ..strokeWidth = sizeFrac * size.width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final Path path = Path();
    path.moveTo(points[0] * size.width, points[1] * size.height);
    for (int i = 2; i + 1 < points.length; i += 2) {
      path.lineTo(points[i] * size.width, points[i + 1] * size.height);
    }
    canvas.drawPath(path, paint);
    if (points.length == 2) {
      canvas.drawCircle(
        Offset(points[0] * size.width, points[1] * size.height),
        sizeFrac * size.width / 2,
        paint..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(_MaskStrokePainter oldDelegate) =>
      oldDelegate.points != points ||
      oldDelegate.sizeFrac != sizeFrac ||
      oldDelegate.erase != erase;
}

/// The crop overlay on the photo stage while cropping is
/// armed: the kept rectangle stays clear, everything outside
/// dims, and the bottom-right corner carries the resize
/// handle.
class _CropOverlayPainter extends CustomPainter {
  const _CropOverlayPainter(this.crop);

  /// [left, top, right, bottom] in canvas fractions.
  final List<double> crop;

  @override
  void paint(Canvas canvas, Size size) {
    final Rect keep = Rect.fromLTRB(
      crop[0] * size.width,
      crop[1] * size.height,
      crop[2] * size.width,
      crop[3] * size.height,
    );
    final Paint dim = Paint()..color = const Color(0xA6000000);
    final Rect full = Offset.zero & size;
    canvas.drawRect(
      Rect.fromLTRB(full.left, full.top, full.right, keep.top),
      dim,
    );
    canvas.drawRect(
      Rect.fromLTRB(full.left, keep.bottom, full.right, full.bottom),
      dim,
    );
    canvas.drawRect(
      Rect.fromLTRB(full.left, keep.top, keep.left, keep.bottom),
      dim,
    );
    canvas.drawRect(
      Rect.fromLTRB(keep.right, keep.top, full.right, keep.bottom),
      dim,
    );
    final Paint border = Paint()
      ..color = VydraColors.silver
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5;
    canvas.drawRect(keep, border);
    final Paint handle = Paint()..color = VydraColors.silver;
    canvas.drawRect(
      Rect.fromCenter(center: keep.bottomRight, width: 16, height: 16),
      handle,
    );
  }

  @override
  bool shouldRepaint(_CropOverlayPainter oldDelegate) =>
      oldDelegate.crop != crop;
}
