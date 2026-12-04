import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_video_pro/mobile_video_pro.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import 'project.dart';
import 'theme.dart';

void main() {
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
/// export that joins the kept parts into one file. Projects come in
/// two kinds —
/// video, and photo (a single still: import and framed display for now;
/// photo tools land later). The remaining tools stay placeholders
/// for later M2 slices, M3 and M4.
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

/// One tool inside a tab: user-facing name, its own icon, and whether it
/// belongs to Vydra Pass (premium items carry the accent chip).
class EditorTool {
  const EditorTool(this.name, this.icon, {this.premium = false});

  final String name;
  final IconData icon;
  final bool premium;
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
/// keyframe_codec_tools -> Clean Cut (I-frame),
/// reference_mode -> Match This Edit, editor_session -> AI Edit Session,
/// audio_layers -> Audio Split, premium_tools -> Vydra Pass.
const List<EditorTab> kEditorTabs = <EditorTab>[
  EditorTab(
    label: 'Edit',
    icon: Icons.content_cut,
    tagline: 'The timeline and the everyday cuts.',
    tools: <EditorTool>[
      EditorTool('Video Tools', Icons.movie),
      EditorTool('Editor Core', Icons.tune),
      EditorTool('Speed & Reverse', Icons.speed),
      EditorTool('Keyframes', Icons.timeline),
      EditorTool('Clean Cut (I-frame)', Icons.content_cut),
      EditorTool('Multicam', Icons.switch_video),
      EditorTool('Nested Sequences', Icons.layers),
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
      EditorTool('Audio Split', Icons.graphic_eq),
      EditorTool('Voice Enhance', Icons.record_voice_over),
    ],
  ),
  EditorTab(
    label: 'AI Studio',
    icon: Icons.auto_awesome,
    tagline: 'Your own AI drives the edit — or show it a reference.',
    tools: <EditorTool>[
      EditorTool('Match This Edit', Icons.compare_arrows, premium: true),
      EditorTool('AI Edit Session', Icons.smart_toy, premium: true),
      EditorTool('Brush Tracker', Icons.brush, premium: true),
      EditorTool('Object Remover', Icons.auto_fix_high, premium: true),
      EditorTool('Best Thumbnail', Icons.image_search),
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
/// premium moments like this one.
class VydraPassChip extends StatelessWidget {
  const VydraPassChip({super.key});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 12),
      child: InkWell(
        borderRadius: VydraRadii.cardRadius,
        onTap: () => _showSnack(context, 'Vydra Pass arrives in M5'),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(
            color: VydraColors.accentSoft,
            borderRadius: VydraRadii.cardRadius,
            border: Border.all(color: VydraColors.silver),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.workspace_premium_outlined,
                size: 16,
                color: VydraColors.silver,
              ),
              SizedBox(width: 6),
              Text(
                'Vydra Pass',
                style: TextStyle(
                  color: VydraColors.silver,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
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

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final List<Project> loaded = await _store.load();
    if (!mounted) return;
    setState(() {
      _projects = loaded;
      _loading = false;
    });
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

  /// The two big square creation entries at the top of Home:
  /// "Video Editor" and "Photo Editor". Tapping one goes straight
  /// to the name dialog and creates a project of that kind.
  Widget _buildCreateOptions() {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: _CreateOptionCard(
            icon: Icons.movie_outlined,
            label: 'Video Editor',
            onTap: () => _createProject('video'),
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: _CreateOptionCard(
            icon: Icons.image_outlined,
            label: 'Photo Editor',
            onTap: () => _createProject('photo'),
          ),
        ),
      ],
    );
  }

  Future<void> _openProject(Project project) async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (BuildContext context) =>
            EditorScreen(store: _store, project: project),
      ),
    );
    await _reload();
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
    return Scaffold(
      appBar: AppBar(
        // The brand wordmark wears the chrome-silver gradient, like the
        // metal logo on the install screen. (Project names in the
        // editor header stay plain white — that's user content.)
        title: ShaderMask(
          shaderCallback: (Rect bounds) =>
              VydraColors.silverGradient.createShader(bounds),
          child: const Text(
            'Vydra',
            style: TextStyle(
              fontWeight: FontWeight.w700,
              color: Colors.white,
            ),
          ),
        ),
        actions: const <Widget>[VydraPassChip()],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0A0A), VydraColors.background],
          ),
        ),
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_projects.isEmpty) {
      return _buildEmptyState();
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      children: <Widget>[
        _buildCreateOptions(),
        const SizedBox(height: 20),
        const Text(
          'Your projects',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            color: VydraColors.textPrimary,
          ),
        ),
        const SizedBox(height: 12),
        for (final Project project in _projects)
          _ProjectCard(
            project: project,
            onTap: () => _openProject(project),
            onDelete: () => _confirmDelete(project),
          ),
      ],
    );
  }

  Widget _buildEmptyState() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
      child: Column(
        children: <Widget>[
          _buildCreateOptions(),
          Expanded(
            // The empty-state block is centred when there is room
            // and scrolls when there is not: with the name dialog's
            // keyboard open the body shrinks (resizeToAvoidBottom-
            // Inset) and a fixed centred column overflowed by
            // ~12px. The ConstrainedBox pins the content to at
            // least the available height (so Center still centres
            // it) while letting it grow — and the scroll view take
            // over — when it no longer fits.
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return SingleChildScrollView(
                  child: ConstrainedBox(
                    constraints:
                        BoxConstraints(minHeight: constraints.maxHeight),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                    ClipOval(
                      child: BackdropFilter(
                        filter: ui.ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                        child: Container(
                          width: 96,
                          height: 96,
                          decoration: BoxDecoration(
                            color: VydraColors.surfaceFrosted,
                            shape: BoxShape.circle,
                            border: Border.all(color: VydraColors.border),
                          ),
                          child: const Icon(
                            Icons.video_library_outlined,
                            size: 42,
                            color: VydraColors.textSecondary,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 24),
                    const Text(
                      'No projects yet',
                      style: TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w600,
                        color: VydraColors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Your edits will live here. Start one and cut it '
                      'by hand — or tell your AI what to make.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 14,
                        color: VydraColors.textSecondary,
                      ),
                    ),
                          ],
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
  }
}

/// One of the two big square creation entries on Home: a large icon
/// over a label on a sheened raised surface. Square via [AspectRatio].
class _CreateOptionCard extends StatelessWidget {
  const _CreateOptionCard({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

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

/// One saved project on the home screen: gradient card, name, date, and
/// a delete affordance (the card also long-presses to delete).
class _ProjectCard extends StatelessWidget {
  const _ProjectCard({
    required this.project,
    required this.onTap,
    required this.onDelete,
  });

  final Project project;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final bool hasMedia = project.sourceVideoPath != null;
    final String subtitle = project.isPhoto
        ? '${_formatDate(project.createdAt)} · Photo'
        : hasMedia
            ? '${_formatDate(project.createdAt)} · Video imported'
            : _formatDate(project.createdAt);
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: const BoxDecoration(
        gradient: VydraColors.surfaceSheen,
        borderRadius: VydraRadii.cardRadius,
        border: Border.fromBorderSide(
          BorderSide(color: VydraColors.border),
        ),
      ),
      child: ListTile(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: VydraColors.surfaceFrosted,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: VydraColors.border),
          ),
          child: Icon(
            project.isPhoto ? Icons.image_outlined : Icons.movie_outlined,
            size: 22,
            color: VydraColors.textSecondary,
          ),
        ),
        title: Text(
          project.name,
          style: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: VydraColors.textPrimary,
          ),
        ),
        subtitle: Text(
          subtitle,
          style: const TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        trailing: IconButton(
          icon: const Icon(
            Icons.delete_outline,
            size: 20,
            color: VydraColors.textTertiary,
          ),
          tooltip: 'Delete project',
          onPressed: onDelete,
        ),
        onTap: onTap,
        onLongPress: onDelete,
      ),
    );
  }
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
  final ImagePicker _picker = ImagePicker();
  final MobileVideoExporter _exporter = MobileVideoExporter();
  VideoPlayerController? _controller;
  bool _videoReady = false;
  bool _videoMissing = false;
  bool _importing = false;

  /// Trim slider state (milliseconds into the source). Null until a
  /// source video has loaded; restored from the project when it has a
  /// saved range, otherwise the full duration.
  double? _trimStartMs;
  double? _trimEndMs;

  /// The narrowest trim the sliders allow (Media3 needs end > start).
  static const double _minTrimGapMs = 200;

  /// The kept parts of the source clip, in order — THE cut model.
  /// Empty until a source video has loaded; once loaded it always
  /// holds at least one segment. One segment is the trim case (the
  /// sliders edit it); two or more is "parts mode" (split + delete
  /// on the timeline). Everything between segments is a deleted part.
  List<ClipSegment> _segments = <ClipSegment>[];

  /// Index into [_segments] of the part selected on the timeline, or
  /// null. The timeline's action row (Delete part / Cancel) keys off
  /// this.
  int? _selectedSegment;

  /// The shortest part a split may create, in milliseconds.
  static const int _minSegmentMs = 250;

  /// Export state for the Export tab's card.
  bool _exporting = false;
  double? _exportProgress;
  String? _exportedPath;
  int? _exportedSizeBytes;
  String? _exportError;

  /// True while the preview shows the exported file instead of the
  /// source clip.
  bool _previewingExport = false;

  /// Transport auto-hide state: while the preview is PLAYING the
  /// transport pill fades out after [_controlsHideDelay] without
  /// interaction; a tap on the video, a scrub, or pausing brings it
  /// back. [_controlsWasPlaying] edge-detects play/pause transitions
  /// in the controller listener so the timer is armed exactly once
  /// per transition (position ticks must not keep re-arming it).
  bool _controlsVisible = true;
  bool _controlsWasPlaying = false;
  bool _scrubbing = false;
  Timer? _controlsHideTimer;
  static const Duration _controlsHideDelay =
      Duration(milliseconds: 2500);
  StreamSubscription<Map<Object?, Object?>>? _progressSub;

  @override
  void initState() {
    super.initState();
    final String? path = widget.project.sourceVideoPath;
    if (path == null) return;
    if (widget.project.isPhoto) {
      _checkPhotoExists(path);
    } else {
      _loadVideo(path);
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
    _controlsHideTimer?.cancel();
    _progressSub?.cancel();
    _controller?.dispose();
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
    await old?.dispose();
    if (!mounted) {
      await controller.dispose();
      _controller = null;
      return;
    }
    setState(() {
      _videoReady = true;
      _videoMissing = false;
      _previewingExport = isExport;
      // A fresh player starts with the transport shown and no
      // hide timer running.
      _controlsVisible = true;
      _controlsWasPlaying = false;
      _scrubbing = false;
      _controlsHideTimer?.cancel();
      if (!isExport) {
        _initTrimFromProject(controller.value.duration.inMilliseconds);
      }
    });
  }

  /// Builds the kept-parts list for a clip of [durationMs] from the
  /// project: its persisted segments when they are still valid, else
  /// its persisted trim range as a single segment (the migration for
  /// projects saved before parts existed), else the full clip. The
  /// trim sliders then mirror the single-segment case.
  void _initTrimFromProject(int durationMs) {
    List<ClipSegment> segments = <ClipSegment>[];
    final List<ClipSegment>? saved = widget.project.segments;
    if (saved != null && saved.isNotEmpty) {
      bool valid = true;
      int previousEnd = 0;
      for (final ClipSegment segment in saved) {
        if (segment.startMs < previousEnd ||
            segment.endMs <= segment.startMs ||
            segment.endMs > durationMs) {
          valid = false;
          break;
        }
        previousEnd = segment.endMs;
      }
      if (valid) segments = List<ClipSegment>.of(saved);
    }
    if (segments.isEmpty) {
      final int? savedStart = widget.project.trimStartMs;
      final int? savedEnd = widget.project.trimEndMs;
      if (savedStart != null &&
          savedEnd != null &&
          savedStart >= 0 &&
          savedEnd > savedStart &&
          savedEnd <= durationMs) {
        segments = <ClipSegment>[
          ClipSegment(startMs: savedStart, endMs: savedEnd),
        ];
      } else {
        segments = <ClipSegment>[
          ClipSegment(startMs: 0, endMs: durationMs),
        ];
      }
    }
    _segments = segments;
    _selectedSegment = null;
    _syncTrimFromSegments();
  }

  /// Mirrors the kept parts into the trim slider state. A single
  /// part mirrors itself; in parts mode the sliders bind to the
  /// OUTER edges of the whole edit — the first part's start and
  /// the last part's end — so Trim keeps working after a split.
  void _syncTrimFromSegments() {
    if (_segments.isEmpty) return;
    _trimStartMs = _segments.first.startMs.toDouble();
    _trimEndMs = _segments.last.endMs.toDouble();
  }

  /// Index of the kept segment containing [positionMs], or null when
  /// the position sits in a deleted gap (or outside every part).
  int? _segmentIndexAt(int positionMs) {
    for (int i = 0; i < _segments.length; i++) {
      final ClipSegment segment = _segments[i];
      if (positionMs >= segment.startMs && positionMs < segment.endMs) {
        return i;
      }
    }
    return null;
  }

  /// Where a seek to [targetMs] should actually land so the preview
  /// never parks inside a deleted part: the target itself when it is
  /// inside a kept segment, the next kept start when it is in a gap,
  /// or the previous kept end when no part follows.
  int _snapSeekTarget(int targetMs) {
    if (_segments.isEmpty) return targetMs;
    if (_segmentIndexAt(targetMs) != null) return targetMs;
    for (final ClipSegment segment in _segments) {
      if (segment.startMs > targetMs) return segment.startMs;
    }
    return _segments.last.endMs;
  }

  /// Parts-aware playback: while the SOURCE preview plays, only the
  /// kept segments are shown — crossing into a deleted gap jumps to
  /// the next kept start, and reaching the end of the last kept part
  /// pauses and rewinds to the first kept start, so tapping play
  /// again replays exactly what will be exported. (The single
  /// segment case is the old trim behaviour, generalised.)
  void _onPlaybackTick(VideoPlayerController controller) {
    if (!mounted || _controller != controller) return;
    // Transport auto-hide bookkeeping runs for BOTH previews
    // (source and export): arm the hide timer on the play edge,
    // cancel it and reshow the pill on the pause edge.
    final bool playingNow = controller.value.isPlaying;
    if (playingNow != _controlsWasPlaying) {
      _controlsWasPlaying = playingNow;
      if (playingNow) {
        _scheduleControlsHide();
      } else {
        _controlsHideTimer?.cancel();
        if (!_controlsVisible) {
          setState(() {
            _controlsVisible = true;
          });
        }
      }
    }
    if (_previewingExport) return;
    if (_segments.isEmpty) return;
    final VideoPlayerValue value = controller.value;
    if (!value.isInitialized || !value.isPlaying) return;
    final int positionMs = value.position.inMilliseconds;
    if (_segmentIndexAt(positionMs) != null) return;
    if (positionMs >= _segments.last.endMs) {
      controller.pause();
      controller.seekTo(
        Duration(milliseconds: _segments.first.startMs),
      );
      return;
    }
    controller.seekTo(
      Duration(milliseconds: _snapSeekTarget(positionMs)),
    );
  }

  /// Gallery import: system photo picker on Android, so no media
  /// permission is needed. The picked path is persisted on the project.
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
      // A new source invalidates the old trim range, parts and export.
      widget.project.sourceVideoPath = picked.path;
      widget.project.trimStartMs = null;
      widget.project.trimEndMs = null;
      widget.project.segments = null;
      setState(() {
        _segments = <ClipSegment>[];
        _selectedSegment = null;
        _exportedPath = null;
        _exportedSizeBytes = null;
        _exportError = null;
        _previewingExport = false;
      });
      await widget.store.update(widget.project);
      await _loadVideo(picked.path);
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
      widget.project.sourceVideoPath = picked.path;
      widget.project.trimStartMs = null;
      widget.project.trimEndMs = null;
      widget.project.segments = null;
      setState(() {
        _segments = <ClipSegment>[];
        _selectedSegment = null;
        _videoMissing = false;
        _exportedPath = null;
        _exportedSizeBytes = null;
        _exportError = null;
      });
      await widget.store.update(widget.project);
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
      return;
    }
    // Source preview: play means "play the kept parts" — when parked
    // outside them (before the first part, in a deleted gap, or past
    // the last part's end) jump to the nearest sensible kept start.
    if (!_previewingExport && _segments.isNotEmpty) {
      final int positionMs = controller.value.position.inMilliseconds;
      if (_segmentIndexAt(positionMs) == null) {
        final int targetMs = positionMs >= _segments.last.endMs
            ? _segments.first.startMs
            : _snapSeekTarget(positionMs);
        controller.seekTo(Duration(milliseconds: targetMs));
      }
      controller.play();
      return;
    }
    // Replay from the start when parked on the last frame.
    if (controller.value.position >= controller.value.duration) {
      controller.seekTo(Duration.zero);
    }
    controller.play();
  }

  /// Arms (or re-arms) the transport auto-hide timer. The timer
  /// only lands while the preview is still playing and the user is
  /// not scrubbing — both are re-checked when it fires.
  void _scheduleControlsHide() {
    _controlsHideTimer?.cancel();
    if (_scrubbing) return;
    _controlsHideTimer = Timer(_controlsHideDelay, () {
      if (!mounted) return;
      final VideoPlayerController? controller = _controller;
      if (controller != null &&
          controller.value.isPlaying &&
          !_scrubbing &&
          _controlsVisible) {
        setState(() {
          _controlsVisible = false;
        });
      }
    });
  }

  /// Shows the transport pill and, while playing, restarts the
  /// auto-hide countdown — every interaction with the pill routes
  /// through here.
  void _showControls() {
    if (!_controlsVisible) {
      setState(() {
        _controlsVisible = true;
      });
    }
    if (_controller?.value.isPlaying ?? false) {
      _scheduleControlsHide();
    } else {
      _controlsHideTimer?.cancel();
    }
  }

  /// A tap on the video itself NEVER toggles play/pause (that lives
  /// on the pill's button) — it only shows or hides the transport:
  /// hidden → show (and restart the countdown); visible + playing →
  /// hide now; visible + paused → stays, so the play button is
  /// never stranded.
  void _onVideoTap() {
    if (!_controlsVisible) {
      _showControls();
      return;
    }
    if (_controller?.value.isPlaying ?? false) {
      _controlsHideTimer?.cancel();
      setState(() {
        _controlsVisible = false;
      });
    }
  }

  /// Scrubbing pins the transport visible: the hide timer is
  /// cancelled while the slider is held and re-armed on release.
  void _onScrubStart() {
    _scrubbing = true;
    _controlsHideTimer?.cancel();
    if (!_controlsVisible) {
      setState(() {
        _controlsVisible = true;
      });
    }
  }

  void _onScrubEnd() {
    _scrubbing = false;
    if (_controller?.value.isPlaying ?? false) {
      _scheduleControlsHide();
    }
  }

  /// Mute toggle (transport pill): flips the project's persisted
  /// muted flag, applies it to the live player immediately, and
  /// saves. Exports read the same flag, so a muted project renders
  /// a silent file.
  void _toggleMute() {
    final bool muted = !widget.project.muted;
    setState(() {
      widget.project.muted = muted;
    });
    _controller?.setVolume(muted ? 0.0 : 1.0);
    widget.store.update(widget.project);
    _showControls();
  }

  // ------------------------------------------------------------------
  // Trim (Edit tab).
  // ------------------------------------------------------------------

  int get _durationMs => _controller?.value.duration.inMilliseconds ?? 0;

  /// True when the clip is in parts mode: two or more kept segments,
  /// edited with Split / Delete part on the timeline instead of the
  /// trim sliders.
  bool get _partsMode => _segments.length > 1;

  /// True when anything is cut away: several kept parts, or a single
  /// part narrower than the full clip.
  bool get _hasCuts {
    if (_segments.length > 1) return true;
    if (_segments.length != 1) return false;
    final ClipSegment only = _segments.first;
    return only.startMs > 0 || only.endMs < _durationMs;
  }

  /// Total duration of the kept parts — the exported file's length.
  int get _keptDurationMs {
    int total = 0;
    for (final ClipSegment segment in _segments) {
      total += segment.durationMs;
    }
    return total;
  }

  void _onTrimStartChanged(double value) {
    if (_partsMode) {
      // Outer trim: only the FIRST part's start moves, bounded by
      // that part's own end minus the minimum part length — the
      // part can narrow but never vanish or cross its neighbours.
      final ClipSegment first = _segments.first;
      final double upper = (first.endMs - _minSegmentMs).toDouble();
      final double clamped =
          value.clamp(0.0, upper < 0 ? 0.0 : upper).toDouble();
      setState(() {
        _trimStartMs = clamped;
        _segments = <ClipSegment>[
          ClipSegment(startMs: clamped.round(), endMs: first.endMs),
          ..._segments.sublist(1),
        ];
      });
      final VideoPlayerController? controller = _controller;
      if (controller != null && !_previewingExport) {
        controller.seekTo(Duration(milliseconds: clamped.round()));
      }
      return;
    }
    final double end = _trimEndMs ?? _durationMs.toDouble();
    final double upper = end - _minTrimGapMs;
    final double clamped =
        upper <= 0 ? 0 : value.clamp(0.0, upper).toDouble();
    setState(() {
      _trimStartMs = clamped;
      // The sliders edit the single kept segment directly, so the
      // timeline, playback and export all read the same model.
      if (_segments.length == 1) {
        _segments = <ClipSegment>[
          ClipSegment(startMs: clamped.round(), endMs: end.round()),
        ];
      }
    });
    // The preview follows the start handle so the cut point is visible.
    final VideoPlayerController? controller = _controller;
    if (controller != null && !_previewingExport) {
      controller.seekTo(Duration(milliseconds: clamped.round()));
    }
  }

  void _onTrimEndChanged(double value) {
    if (_partsMode) {
      // Outer trim: only the LAST part's end moves, bounded below
      // by that part's own start plus the minimum part length.
      final ClipSegment last = _segments.last;
      final double lower = (last.startMs + _minSegmentMs).toDouble();
      final double upper = _durationMs.toDouble();
      final double clamped =
          lower >= upper ? upper : value.clamp(lower, upper).toDouble();
      setState(() {
        _trimEndMs = clamped;
        _segments = <ClipSegment>[
          ..._segments.sublist(0, _segments.length - 1),
          ClipSegment(startMs: last.startMs, endMs: clamped.round()),
        ];
      });
      return;
    }
    final double start = _trimStartMs ?? 0;
    final double lower = start + _minTrimGapMs;
    final double upper = _durationMs.toDouble();
    final double clamped =
        lower >= upper ? upper : value.clamp(lower, upper).toDouble();
    setState(() {
      _trimEndMs = clamped;
      if (_segments.length == 1) {
        _segments = <ClipSegment>[
          ClipSegment(startMs: start.round(), endMs: clamped.round()),
        ];
      }
    });
  }

  /// Persists the kept parts on the project. The stored form stays
  /// honest: one full-width part is stored as all nulls ("no cuts"),
  /// one narrower part as the trim range, and only a genuine parts
  /// edit (two or more kept parts) writes the segments list.
  Future<void> _persistSegments() async {
    if (_segments.length == 1) {
      final ClipSegment only = _segments.first;
      widget.project.segments = null;
      if (only.startMs <= 0 && only.endMs >= _durationMs) {
        widget.project.trimStartMs = null;
        widget.project.trimEndMs = null;
      } else {
        widget.project.trimStartMs = only.startMs;
        widget.project.trimEndMs = only.endMs;
      }
    } else {
      widget.project.segments = List<ClipSegment>.of(_segments);
      widget.project.trimStartMs = null;
      widget.project.trimEndMs = null;
    }
    await widget.store.update(widget.project);
  }

  /// The trim sliders' persist hook (drag end).
  Future<void> _persistTrim() => _persistSegments();

  void _resetTrim() {
    if (_partsMode) {
      // Reset in parts mode widens only the OUTER edges back to
      // the full clip — the splits (and any deleted gaps between
      // them) stay exactly as they are.
      setState(() {
        _segments = <ClipSegment>[
          ClipSegment(startMs: 0, endMs: _segments.first.endMs),
          ..._segments.sublist(1, _segments.length - 1),
          ClipSegment(startMs: _segments.last.startMs, endMs: _durationMs),
        ];
        _syncTrimFromSegments();
      });
      _controller?.seekTo(Duration.zero);
      _persistSegments();
      return;
    }
    setState(() {
      _trimStartMs = 0;
      _trimEndMs = _durationMs.toDouble();
      _segments = <ClipSegment>[
        ClipSegment(startMs: 0, endMs: _durationMs),
      ];
      _selectedSegment = null;
    });
    _controller?.seekTo(Duration.zero);
    _persistSegments();
  }

  // ------------------------------------------------------------------
  // Split + delete parts (Edit tab, timeline).
  // ------------------------------------------------------------------

  /// Splits the kept part under the playhead at the playhead
  /// position. Both halves must stay at least [_minSegmentMs] long;
  /// a playhead in a deleted gap, on a boundary, or too close to an
  /// edge gets a gentle explanation instead.
  void _splitAtPlayhead() {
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
    final int positionMs = _controller!.value.position.inMilliseconds;
    for (int i = 0; i < _segments.length; i++) {
      final ClipSegment segment = _segments[i];
      if (positionMs > segment.startMs + _minSegmentMs &&
          positionMs < segment.endMs - _minSegmentMs) {
        setState(() {
          _segments = <ClipSegment>[
            ..._segments.sublist(0, i),
            ClipSegment(startMs: segment.startMs, endMs: positionMs),
            ClipSegment(startMs: positionMs, endMs: segment.endMs),
            ..._segments.sublist(i + 1),
          ];
          _selectedSegment = null;
          _syncTrimFromSegments();
        });
        HapticFeedback.selectionClick();
        _persistSegments();
        return;
      }
    }
    _showSnack(
      context,
      'Playhead must sit inside a part, away from its edges, to split it',
    );
  }

  /// Deletes the timeline-selected part. The last remaining part can
  /// never be deleted — at least one part must stay.
  void _deleteSelectedSegment() {
    final int? index = _selectedSegment;
    if (index == null || index >= _segments.length) return;
    if (_segments.length <= 1) {
      _showSnack(context, 'At least one part must remain');
      return;
    }
    final ClipSegment removed = _segments[index];
    setState(() {
      _segments = <ClipSegment>[
        ..._segments.sublist(0, index),
        ..._segments.sublist(index + 1),
      ];
      _selectedSegment = null;
      _syncTrimFromSegments();
    });
    // If the playhead sat inside the deleted part, move it to the
    // next kept start (or back to the first kept start).
    final VideoPlayerController? controller = _controller;
    if (controller != null && controller.value.isInitialized) {
      final int positionMs = controller.value.position.inMilliseconds;
      if (positionMs >= removed.startMs && positionMs < removed.endMs) {
        controller.seekTo(
          Duration(milliseconds: _snapSeekTarget(positionMs)),
        );
      }
    }
    _persistSegments();
  }

  /// Restores the whole clip as a single kept part.
  void _resetParts() {
    setState(() {
      _segments = <ClipSegment>[
        ClipSegment(startMs: 0, endMs: _durationMs),
      ];
      _selectedSegment = null;
      _syncTrimFromSegments();
    });
    _persistSegments();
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

  /// Exports the kept parts (one part = the trim range, several =
  /// one joined file, no cuts = the full clip) through the
  /// mobile_video_pro engine into documents/exports/<projectId>.mp4.
  Future<void> _exportTrimmed() async {
    final String? sourcePath = widget.project.sourceVideoPath;
    final VideoPlayerController? controller = _controller;
    if (sourcePath == null || controller == null || _exporting) return;
    // Re-exporting overwrites the file the preview may be playing;
    // step back to the source first so nothing holds it open.
    if (_previewingExport) {
      await _loadVideo(sourcePath);
      if (!mounted) return;
    }
    final VideoPlayerController? active = _controller;
    if (active == null) return;
    setState(() {
      _exporting = true;
      _exportProgress = null;
      _exportError = null;
    });
    try {
      final Directory docs = await getApplicationDocumentsDirectory();
      final Directory outDir = Directory('${docs.path}/exports');
      await outDir.create(recursive: true);
      final String outputPath = '${outDir.path}/${widget.project.id}.mp4';
      final int durationMs = active.value.duration.inMilliseconds;
      // The kept parts drive the export: one narrowed part is the
      // classic trim; several parts go out as one segmented export
      // (the engine concatenates them, gaps left out); the whole
      // clip sends neither.
      final List<ClipSegment> kept = _segments
          .where(
            (ClipSegment s) => s.startMs >= 0 && s.endMs <= durationMs,
          )
          .toList();
      final bool useSegments = kept.length > 1;
      final bool useTrim = kept.length == 1 &&
          (kept.first.startMs > 0 || kept.first.endMs < durationMs);
      final ExportConfig config = ExportConfig(
        inputPath: sourcePath,
        outputPath: outputPath,
        profile: _profileForSource(active.value.size),
        trimStart:
            useTrim ? Duration(milliseconds: kept.first.startMs) : null,
        trimEnd: useTrim ? Duration(milliseconds: kept.first.endMs) : null,
        segments: useSegments
            ? kept
                .map(
                  (ClipSegment s) => ExportSegment(
                    start: Duration(milliseconds: s.startMs),
                    end: Duration(milliseconds: s.endMs),
                  ),
                )
                .toList()
            : null,
        // The project's mute reaches the rendered file too: a
        // muted project exports with no audio track.
        muteAudio: widget.project.muted,
      );
      _progressSub = _exporter.progressEvents.listen(
        (Map<Object?, Object?> event) {
          final Object? progress = event['progress'];
          if (progress is num && mounted) {
            setState(() {
              _exportProgress = progress.toDouble();
            });
          }
        },
        onError: (Object _) {},
      );
      final ExportResult result = await _exporter.export(config);
      final File outFile = File(result.outputPath);
      int sizeBytes = 0;
      if (await outFile.exists()) {
        sizeBytes = await outFile.length();
      }
      if (!mounted) return;
      setState(() {
        _exportedPath = result.outputPath;
        _exportedSizeBytes = sizeBytes;
        _exportError = null;
      });
      _showSnack(context, 'Export ready');
    } on ExportValidationException catch (err) {
      if (mounted) {
        setState(() {
          _exportError =
              err.issues.map((ExportIssue i) => i.message).join(' ');
        });
      }
    } on PlatformException catch (err) {
      if (mounted) {
        setState(() {
          _exportError = err.message ?? 'Export failed (${err.code}).';
        });
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _exportError = 'Export failed: $err';
        });
      }
    } finally {
      await _progressSub?.cancel();
      _progressSub = null;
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

  @override
  Widget build(BuildContext context) {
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
              Expanded(
                child: AnimatedSwitcher(
                  duration: VydraMotion.panel,
                  switchInCurve: VydraMotion.spring,
                  switchOutCurve: Curves.easeIn,
                  transitionBuilder: _panelTransition,
                  child: _buildCenterSection(),
                ),
              ),
              _buildToolsStrip(),
            ],
          ),
        ),
      ),
      bottomNavigationBar: _buildNavBar(),
    );
  }

  /// The shared fade/slide transition for tab swaps, used by the
  /// center stage and the tools strip alike.
  Widget _panelTransition(Widget child, Animation<double> animation) {
    final Animation<Offset> slide = Tween<Offset>(
      begin: const Offset(0.04, 0),
      end: Offset.zero,
    ).animate(animation);
    return FadeTransition(
      opacity: animation,
      child: SlideTransition(position: slide, child: child),
    );
  }

  /// The center section, the same on every tab: project header and
  /// the preview stage. No tool lists live here — the tools are in
  /// the strip at the bottom. On the editing tabs the stage FILLS
  /// the space down to the strip (no dead black slab under a short
  /// frame); on Edit the trim sliders pin under the stage when Trim
  /// is open. Export & License keeps its original layout — the
  /// aspect-shaped preview over the scrolling export card.
  Widget _buildCenterSection() {
    if (_tab == 5) {
      return Column(
        key: ValueKey<String>('tab-$_tab'),
        children: <Widget>[
          _buildEditorHeader(),
          _buildPreview(),
          Expanded(child: _buildExportStage()),
        ],
      );
    }
    return Column(
      key: ValueKey<String>('tab-$_tab'),
      children: <Widget>[
        _buildEditorHeader(),
        Expanded(
          child: Column(
            children: <Widget>[
              Expanded(child: _buildPreview(fill: true)),
              if (_tab == 0 && _trimOpen && _canTrim)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: _buildTrimCard(),
                ),
              if (_showTimeline) _buildTimeline(),
            ],
          ),
        ),
      ],
    );
  }

  /// The Export & License tab's scrolling card area under the
  /// preview.
  Widget _buildExportStage() {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
      children: <Widget>[_buildExportCard()],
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
  /// padding + 22px icon + 3px gap + up to two 10.5px label lines
  /// at 1.15 ≈ 24px) ≈ 79px, plus the 10px bottom margin — an
  /// ~89px zone at the screen's bottom edge, which the tools
  /// strip's 96px clearance covers (see _buildToolsStrip).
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
                for (int i = 0; i < kEditorTabs.length; i++) ...<Widget>[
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

  /// One tab in the glass bar: icon over label (always visible,
  /// up to two lines), the selected one on a light pill.
  Widget _buildTabItem(int index) {
    final EditorTab tab = kEditorTabs[index];
    final bool selected = index == _tab;
    final Color foreground =
        selected ? VydraColors.accent : VydraColors.textSecondary;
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
              Icon(tab.icon, size: 22, color: foreground),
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
    });
  }

  bool get _canTrim =>
      !widget.project.isPhoto &&
      _videoReady &&
      !_videoMissing &&
      _segments.isNotEmpty &&
      _durationMs > 0;

  void _toggleTrim() {
    if (!_canTrim) {
      _showSnack(context, 'Import a video first');
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _trimOpen = !_trimOpen;
    });
    if (_trimOpen && !_previewingExport && _segments.isNotEmpty) {
      // Show the first kept start as the card opens.
      _controller?.seekTo(
        Duration(milliseconds: _segments.first.startMs),
      );
    }
  }

  Widget _buildTrimCard() {
    // One trim card for every shape of edit: a single part binds
    // the sliders to that part; parts mode binds them to the outer
    // edges of the whole edit (see _onTrimStartChanged /
    // _onTrimEndChanged) and adds one slim hint line instead of
    // the old dead-end "Parts mode" lecture card.
    return _TrimCard(
      durationMs: _durationMs,
      startMs: _trimStartMs!,
      endMs: _trimEndMs!,
      enabled: !_previewingExport,
      onStartChanged: _onTrimStartChanged,
      onEndChanged: _onTrimEndChanged,
      onChangeEnd: _persistTrim,
      onReset: _resetTrim,
      note: _partsMode
          ? 'Trimming the start and end of your whole edit — '
              'tap a part on the timeline to delete it.'
          : null,
      exportedDuration: _partsMode
          ? Duration(milliseconds: _keptDurationMs)
          : null,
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

  void _seekToFraction(double fraction) {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    final int durationMs = controller.value.duration.inMilliseconds;
    if (durationMs <= 0) return;
    int targetMs = (fraction.clamp(0.0, 1.0) * durationMs).round();
    // On the source preview a seek never parks inside a deleted
    // part; the exported file's preview seeks freely.
    if (!_previewingExport) {
      targetMs = _snapSeekTarget(targetMs);
    }
    controller.seekTo(Duration(milliseconds: targetMs));
  }

  /// Transport-bar seeks on the source preview snap out of deleted
  /// parts, exactly like timeline seeks.
  void _seekWithSnap(Duration position) {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    controller.seekTo(
      Duration(milliseconds: _snapSeekTarget(position.inMilliseconds)),
    );
  }

  /// A tap (or drag start) on the timeline: selects the kept part
  /// under the finger — tapping a deleted gap clears the selection —
  /// then seeks like any other timeline tap.
  void _onTimelineTap(double fraction) {
    if (!_previewingExport && _durationMs > 0) {
      final int targetMs =
          (fraction.clamp(0.0, 1.0) * _durationMs).round();
      final int? index = _segmentIndexAt(targetMs);
      if (index != _selectedSegment) {
        setState(() {
          _selectedSegment = index;
        });
      }
    }
    _seekToFraction(fraction);
  }

  /// The timeline's action row, shown while a part is selected or
  /// the clip is in parts mode: the selected part's range with
  /// Delete part / Cancel, plus Reset parts whenever anything is
  /// cut away.
  Widget _buildSegmentActionRow() {
    final int? selected = _selectedSegment;
    final ClipSegment? segment =
        (selected != null && selected < _segments.length)
            ? _segments[selected]
            : null;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Text(
              segment != null
                  ? 'Part ${selected! + 1} · '
                      '${_formatDuration(Duration(milliseconds: segment.startMs))}'
                      ' – '
                      '${_formatDuration(Duration(milliseconds: segment.endMs))}'
                  : '${_segments.length} parts — tap a part to select it',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontSize: 12,
                color: VydraColors.textSecondary,
              ),
            ),
          ),
          if (segment != null) ...<Widget>[
            TextButton(
              onPressed: _deleteSelectedSegment,
              style: TextButton.styleFrom(
                foregroundColor: VydraColors.error,
              ),
              child: const Text('Delete part'),
            ),
            TextButton(
              onPressed: () {
                setState(() {
                  _selectedSegment = null;
                });
              },
              child: const Text('Cancel'),
            ),
          ],
          if (_hasCuts)
            TextButton(
              onPressed: _resetParts,
              child: const Text('Reset parts'),
            ),
        ],
      ),
    );
  }

  /// The multi-track timeline, pinned under the preview just
  /// above the tools strip: Premiere-style lanes on one shared
  /// time scale, with ONE playhead spanning every lane (knob on
  /// top, line through all lanes):
  ///   V1 — the video lane. The plugin's timeline API is a data
  ///        model (OTIO/EDL export) with no frame extraction, so
  ///        the track is styled rather than a filmstrip: tick
  ///        marks, kept parts bright, deleted parts dimmed with
  ///        an ✕, silver markers on every part boundary, and the
  ///        selected part outlined. Tap selects the part under
  ///        the finger (and seeks); drag seeks.
  ///   A1 — the audio lane for the SAME clip, linked to V1: same
  ///        kept parts, same deleted gaps dimmed the same way,
  ///        drawn as a waveform (see _buildAudioTrack's honesty
  ///        note). Tap/drag seeks; part selection lives on V1
  ///        only.
  /// While an export is being previewed both lanes show the
  /// exported file's full range, undimmed. The live position
  /// readout lives on the transport bar, so the timeline carries
  /// only the static end labels, aligned under the lanes. Lanes
  /// are assembled from a small spec list so future lanes (text,
  /// overlays) slot in as extra rows.
  Widget _buildTimeline() {
    final VideoPlayerController controller = _controller!;
    final int durationMs = _durationMs;
    final bool showParts = !_previewingExport && _hasCuts;
    // Deleted regions across the full source, as [start, end]
    // fraction pairs: the head/tail outside a single trim, and the
    // gaps between kept parts in parts mode.
    final List<List<double>> gaps = <List<double>>[];
    if (showParts && durationMs > 0) {
      double cursor = 0;
      for (final ClipSegment segment in _segments) {
        final double startFraction = segment.startMs / durationMs;
        if (startFraction > cursor) {
          gaps.add(<double>[cursor, startFraction]);
        }
        final double endFraction = segment.endMs / durationMs;
        if (endFraction > cursor) cursor = endFraction;
      }
      if (cursor < 1) gaps.add(<double>[cursor, 1]);
    }
    // Every part boundary strictly inside the track, deduplicated
    // (a split point is one marker, not two).
    final Set<double> boundaries = <double>{};
    if (showParts && durationMs > 0) {
      for (final ClipSegment segment in _segments) {
        for (final int edge in <int>[segment.startMs, segment.endMs]) {
          final double fraction = edge / durationMs;
          if (fraction > 0 && fraction < 1) boundaries.add(fraction);
        }
      }
    }
    final int? selected =
        !_previewingExport ? _selectedSegment : null;
    const double headerWidth = 30;
    const double headerGap = 6;
    const double laneHeight = 34;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (!_previewingExport && (selected != null || _partsMode))
            _buildSegmentActionRow(),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final double laneWidth =
                  constraints.maxWidth - headerWidth - headerGap;
              // The lane specs: label chip, whether taps select
              // parts (V1 only), and the track itself. Future
              // lanes append one entry here.
              final bool audioMuted =
                  !_previewingExport && widget.project.muted;
              final List<
                      ({
                        String label,
                        bool selectsParts,
                        bool muted,
                        Widget track
                      })> lanes =
                  <({String label, bool selectsParts, bool muted, Widget track})>[
                (
                  label: 'V1',
                  selectsParts: true,
                  muted: false,
                  track: _buildVideoTrack(
                    laneWidth,
                    gaps,
                    boundaries,
                    selected,
                  ),
                ),
                (
                  label: 'A1',
                  selectsParts: false,
                  muted: audioMuted,
                  track: _buildAudioTrack(laneWidth, gaps, muted: audioMuted),
                ),
              ];
              return Stack(
                children: <Widget>[
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      for (int i = 0; i < lanes.length; i++) ...<Widget>[
                        if (i > 0) const SizedBox(height: 4),
                        Row(
                          children: <Widget>[
                            _laneHeader(
                              lanes[i].label,
                              laneHeight,
                              muted: lanes[i].muted,
                            ),
                            const SizedBox(width: headerGap),
                            Expanded(
                              child: GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTapUp: (TapUpDetails details) =>
                                    lanes[i].selectsParts
                                        ? _onTimelineTap(
                                            details.localPosition.dx /
                                                laneWidth,
                                          )
                                        : _seekToFraction(
                                            details.localPosition.dx /
                                                laneWidth,
                                          ),
                                onHorizontalDragStart:
                                    (DragStartDetails details) =>
                                        lanes[i].selectsParts
                                            ? _onTimelineTap(
                                                details.localPosition.dx /
                                                    laneWidth,
                                              )
                                            : _seekToFraction(
                                                details.localPosition.dx /
                                                    laneWidth,
                                              ),
                                onHorizontalDragUpdate:
                                    (DragUpdateDetails details) =>
                                        _seekToFraction(
                                          details.localPosition.dx /
                                              laneWidth,
                                        ),
                                child: lanes[i].track,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                  // The single shared playhead over all lanes:
                  // knob on top of the first lane, line through
                  // every lane. IgnorePointer — the lanes below
                  // own the gestures.
                  Positioned(
                    left: headerWidth + headerGap,
                    right: 0,
                    top: 0,
                    bottom: 0,
                    child: IgnorePointer(
                      child: ValueListenableBuilder<VideoPlayerValue>(
                        valueListenable: controller,
                        builder: (
                          BuildContext context,
                          VideoPlayerValue value,
                          Widget? child,
                        ) {
                          final int durMs = value.duration.inMilliseconds;
                          final double playFraction = durMs > 0
                              ? (value.position.inMilliseconds / durMs)
                                  .clamp(0.0, 1.0)
                                  .toDouble()
                              : 0.0;
                          final double headX = (playFraction * laneWidth)
                              .clamp(6.0, laneWidth - 6.0)
                              .toDouble();
                          return Stack(
                            children: <Widget>[
                              Positioned(
                                left: headX - 6,
                                top: 0,
                                bottom: 0,
                                width: 12,
                                child: Column(
                                  children: <Widget>[
                                    Container(
                                      width: 10,
                                      height: 10,
                                      decoration: const BoxDecoration(
                                        color: VydraColors.silver,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    Expanded(
                                      child: Center(
                                        child: Container(
                                          width: 2,
                                          color: VydraColors.silver,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          const SizedBox(height: 4),
          Padding(
            padding:
                const EdgeInsets.only(left: headerWidth + headerGap),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                const Text(
                  '0:00',
                  style: TextStyle(
                    fontSize: 10,
                    color: VydraColors.textTertiary,
                  ),
                ),
                Text(
                  _formatDuration(Duration(milliseconds: durationMs)),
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

  /// A lane's fixed header chip (V1, A1, …) in the timeline's
  /// left column, aligned with its lane. A muted lane (A1, when
  /// the project is muted) carries a tiny speaker-off mark next
  /// to its label and a dimmer label colour.
  Widget _laneHeader(String label, double height, {bool muted = false}) {
    return Container(
      width: 30,
      height: height,
      decoration: BoxDecoration(
        color: VydraColors.surfaceRaised,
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
            if (muted) ...<Widget>[
              const SizedBox(width: 2),
              const Icon(
                Icons.volume_off,
                size: 9,
                color: VydraColors.textTertiary,
              ),
            ],
          ],
        ),
      ),
    );
  }

  /// The V1 video lane's track: tick marks, deleted regions
  /// dimmed with an ✕, the selected part outlined in silver, and
  /// a silver marker on every part boundary. (The shared
  /// playhead is drawn over all lanes by _buildTimeline.)
  Widget _buildVideoTrack(
    double width,
    List<List<double>> gaps,
    Set<double> boundaries,
    int? selected,
  ) {
    double xFor(double fraction) =>
        (fraction * width).clamp(0.0, width).toDouble();
    return Container(
      height: 34,
      decoration: BoxDecoration(
        color: VydraColors.surfaceRaised,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          children: <Widget>[
            // Tick marks every tenth of the clip.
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
            // Deleted regions: dimmed, with an ✕ when the gap is
            // wide enough to carry one.
            for (final List<double> gap in gaps) ...<Widget>[
              Positioned(
                left: xFor(gap[0]),
                top: 0,
                bottom: 0,
                width: xFor(gap[1]) - xFor(gap[0]),
                child: const ColoredBox(
                  color: Color(0x8C000000),
                ),
              ),
              if (xFor(gap[1]) - xFor(gap[0]) > 30)
                Positioned(
                  left: xFor(gap[0]),
                  top: 0,
                  bottom: 0,
                  width: xFor(gap[1]) - xFor(gap[0]),
                  child: const Center(
                    child: Text(
                      '✕',
                      style: TextStyle(
                        fontSize: 10,
                        color: VydraColors.textTertiary,
                      ),
                    ),
                  ),
                ),
            ],
            // The selected part, outlined in silver over its
            // span.
            if (selected != null &&
                selected < _segments.length &&
                _durationMs > 0)
              Positioned(
                left: xFor(_segments[selected].startMs / _durationMs),
                top: 0,
                bottom: 0,
                width: xFor(_segments[selected].endMs / _durationMs) -
                    xFor(_segments[selected].startMs / _durationMs),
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
            // A silver marker on every part boundary.
            for (final double fraction in boundaries)
              Positioned(
                left: (xFor(fraction) - 1).clamp(0.0, width - 2).toDouble(),
                top: 0,
                bottom: 0,
                child: Container(
                  width: 2,
                  color: VydraColors.silver,
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The A1 audio lane's track: the SAME clip's audio, linked to
  /// V1 — same kept parts, same deleted gaps, dimmed identically.
  ///
  /// HONESTY NOTE: the plugin exposes no audio samples, so this
  /// waveform is decorative styling only — bar heights are a
  /// deterministic hash of the bar index (the same shape on every
  /// build), NOT the clip's real audio levels.
  Widget _buildAudioTrack(
    double width,
    List<List<double>> gaps, {
    bool muted = false,
  }) {
    double xFor(double fraction) =>
        (fraction * width).clamp(0.0, width).toDouble();
    final int barCount = (width / 4).floor();
    return Container(
      height: 34,
      decoration: BoxDecoration(
        color: const Color(0xFF101010),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: VydraColors.border),
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(6),
        child: Stack(
          children: <Widget>[
            // The faux waveform (see the honesty note above): a
            // row of bars whose heights are hashed from the bar
            // index.
            Positioned.fill(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  for (int i = 0; i < barCount; i++)
                    Container(
                      width: 2,
                      height: _waveBarHeight(i),
                      // Muted projects draw the waveform dimmed —
                      // the lane is decoration, but its state is
                      // honest.
                      color: muted
                          ? const Color(0xFF45454B)
                          : const Color(0xFF7A7A80),
                    ),
                ],
              ),
            ),
            // Deleted regions dim exactly as on V1.
            for (final List<double> gap in gaps)
              Positioned(
                left: xFor(gap[0]),
                top: 0,
                bottom: 0,
                width: xFor(gap[1]) - xFor(gap[0]),
                child: const ColoredBox(
                  color: Color(0x8C000000),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Deterministic faux-waveform bar height for bar [i], in the
  /// 4–26px range inside the 34px lane (decorative — see
  /// _buildAudioTrack's honesty note).
  double _waveBarHeight(int i) {
    int hash = (i * 1103515245 + 12345) & 0x7fffffff;
    hash = (hash >> 9) % 100;
    return 4 + hash / 100.0 * 22;
  }

  /// The tools strip: ONE horizontally scrollable row of compact
  /// tiles in a floating glass bar at the bottom of the editor
  /// body, just above the floating tab bar, always visible. Its
  /// contents are the tools of the currently selected tab —
  /// switching tabs swaps the strip (with the panel transition)
  /// and the other categories' tools disappear. CapCut-style:
  /// tools live in the bottom line, never in a list in the center.
  Widget _buildToolsStrip() {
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
                // Height fit, worst case tile: 34 icon + 4 gap +
                // two-line label (2 x 9.5 x 1.1 = 20.9) + 6 tile
                // padding = 64.9, inside 84 - 16 ListView padding
                // = 68 — ~3px of slack, so the compact strip keeps
                // the old strip's no-clipped-labels guarantee.
                child: SizedBox(
                  height: 84,
                  child: AnimatedSwitcher(
                    duration: VydraMotion.panel,
                    switchInCurve: VydraMotion.spring,
                    switchOutCurve: Curves.easeIn,
                    transitionBuilder: _panelTransition,
                    child: ListView(
                      key: ValueKey<int>(_tab),
                      scrollDirection: Axis.horizontal,
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 8),
                      children: _stripTiles(),
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 96),
        ],
      ),
    );
  }

  /// The strip's tiles for the selected tab. Edit leads with its
  /// real actions — Trim (video projects only; its sliders expand in
  /// the center stage above the strip), Split (at the playhead, on
  /// the timeline's parts model) and Import/Replace — then the tab's
  /// tools; every other tab is just its tools.
  List<Widget> _stripTiles() {
    if (_tab == 0) {
      final bool hasMedia =
          widget.project.sourceVideoPath != null && !_videoMissing;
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
        _DockTile(
          icon: Icons.file_upload_outlined,
          label: hasMedia ? 'Replace' : 'Import',
          onTap: _importing
              ? null
              : (widget.project.isPhoto ? _importPhoto : _importVideo),
        ),
        for (final EditorTool tool in kEditorTabs[0].tools)
          _toolTile(tool),
      ];
    }
    return <Widget>[
      for (final EditorTool tool in kEditorTabs[_tab].tools)
        _toolTile(tool),
    ];
  }

  /// One placeholder tool as a strip tile: tapping it keeps the
  /// "arrives in a later milestone" snackbar.
  Widget _toolTile(EditorTool tool) {
    return _DockTile(
      icon: tool.icon,
      label: tool.name,
      premium: tool.premium,
      onTap: () => _showSnack(
        context,
        '${tool.name} arrives in a later milestone',
      ),
    );
  }

  Widget _buildExportCard() {
    final String rangeLabel;
    if (!_hasCuts) {
      rangeLabel = 'Full clip · no cuts';
    } else if (_segments.length == 1) {
      final ClipSegment only = _segments.first;
      rangeLabel = 'Trimmed range '
          '${_formatDuration(Duration(milliseconds: only.startMs))}'
          ' – '
          '${_formatDuration(Duration(milliseconds: only.endMs))}'
          ' · '
          '${_formatDuration(Duration(milliseconds: only.durationMs))}'
          ' long';
    } else {
      rangeLabel = '${_segments.length} parts · '
          '${_formatDuration(Duration(milliseconds: _keptDurationMs))} '
          'total — deleted parts are left out';
    }
    return _ExportCard(
      photoProject: widget.project.isPhoto,
      hasVideo: widget.project.sourceVideoPath != null && !_videoMissing,
      rangeLabel: rangeLabel,
      exporting: _exporting,
      progress: _exportProgress,
      exportedPath: _exportedPath,
      exportedSizeBytes: _exportedSizeBytes,
      errorMessage: _exportError,
      previewingExport: _previewingExport,
      onExport: _exportTrimmed,
      onTogglePreview: _toggleExportPreview,
    );
  }

  /// Placeholder settings sheet behind the header gear: a few inert
  /// rows for now (real project settings land in later slices).
  void _openSettings() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: VydraColors.surfaceRaised,
      shape: const RoundedRectangleBorder(
        borderRadius:
            BorderRadius.vertical(top: Radius.circular(VydraRadii.sheet)),
      ),
      builder: (BuildContext sheetContext) {
        void inert(String label) {
          Navigator.of(sheetContext).pop();
          _showSnack(context, '$label arrives in a later milestone');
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
                  onTap: () => inert('Rename project'),
                ),
                _SettingsRow(
                  icon: Icons.info_outline,
                  label: 'About this project',
                  onTap: () => inert('Project details'),
                ),
                _SettingsRow(
                  icon: Icons.help_outline,
                  label: 'Help & feedback',
                  onTap: () => inert('Help & feedback'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// The editor header: large project name with the import status
  /// line under it, and the settings gear at the top-right.
  Widget _buildEditorHeader() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  widget.project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 4),
                Row(
                  children: <Widget>[
                    Container(
                      width: 7,
                      height: 7,
                      decoration: BoxDecoration(
                        color: _importStateColor,
                        shape: BoxShape.circle,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _importStateLabel,
                      style: const TextStyle(
                        fontSize: 12,
                        color: VydraColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(
              Icons.settings_outlined,
              color: VydraColors.textSecondary,
            ),
            tooltip: 'Settings',
            onPressed: _openSettings,
          ),
        ],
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
        child: Container(
          width: double.infinity,
          decoration: stageDecoration,
          child: ClipRRect(
            borderRadius: VydraRadii.sheetRadius,
            child: _buildPreviewContent(),
          ),
        ),
      );
    }
    final VideoPlayerController? controller = _controller;
    double aspectRatio = 16 / 9;
    if (controller != null &&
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
            child: Container(
              decoration: stageDecoration,
              child: ClipRRect(
                borderRadius: VydraRadii.sheetRadius,
                child: _buildPreviewContent(),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The photo project's preview: the imported still in the same
  /// framed stage — no transport bar, no player. The import and
  /// missing states mirror the video ones.
  Widget _buildPhotoPreviewContent() {
    final String? path = widget.project.sourceVideoPath;
    if (path != null && !_videoMissing) {
      return Image.file(
        File(path),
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
      // The video keeps its own shape: an aspect-fit box centered in
      // the stage, with the play overlay and the frosted transport
      // bar riding on the VIDEO box — the bar hugs the picture's
      // bottom edge, not the (possibly taller) stage's.
      return Center(
        child: AspectRatio(
          aspectRatio: _safeAspectRatio(controller),
          child: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              GestureDetector(
                // Tapping the picture only shows/hides the
                // transport — play/pause lives on the pill's
                // button, so a tap can never start or stop the
                // clip by accident.
                onTap: _onVideoTap,
                child: VideoPlayer(controller),
              ),
              IgnorePointer(
                child: ValueListenableBuilder<VideoPlayerValue>(
                  valueListenable: controller,
                  builder: (
                    BuildContext context,
                    VideoPlayerValue value,
                    Widget? child,
                  ) {
                    if (value.isPlaying) {
                      return const SizedBox.shrink();
                    }
                    return Center(
                      child: Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                          color: VydraColors.surfaceFrosted,
                          shape: BoxShape.circle,
                          border: Border.all(color: VydraColors.border),
                        ),
                        child: const Icon(
                          Icons.play_arrow,
                          size: 30,
                          color: VydraColors.textPrimary,
                        ),
                      ),
                    );
                  },
                ),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 10,
                // Auto-hide: the pill fades out while playing
                // (see _scheduleControlsHide) and stops taking
                // touches while hidden, so the video tap beneath
                // it can bring it back.
                child: IgnorePointer(
                  ignoring: !_controlsVisible,
                  child: AnimatedOpacity(
                    opacity: _controlsVisible ? 1 : 0,
                    duration: const Duration(milliseconds: 250),
                    child: _TransportBar(
                      controller: controller,
                      onTogglePlay: _togglePlay,
                      onSeek: _previewingExport ? null : _seekWithSnap,
                      muted: widget.project.muted,
                      onToggleMute: _toggleMute,
                      onInteraction: _showControls,
                      onScrubStart: _onScrubStart,
                      onScrubEnd: _onScrubEnd,
                    ),
                  ),
                ),
              ),
            ],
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

/// Frosted transport bar floating over the preview bottom: play/pause,
/// a seek slider, and current/total time labels.
class _TransportBar extends StatelessWidget {
  const _TransportBar({
    required this.controller,
    required this.onTogglePlay,
    required this.muted,
    required this.onToggleMute,
    this.onSeek,
    this.onInteraction,
    this.onScrubStart,
    this.onScrubEnd,
  });

  final VideoPlayerController controller;
  final VoidCallback onTogglePlay;

  /// Whether the project's audio is muted; the speaker button next
  /// to play/pause reflects it and [onToggleMute] flips it.
  final bool muted;
  final VoidCallback onToggleMute;

  /// Optional seek override (the editor passes a snapping seek for
  /// the source preview so the slider cannot park inside a deleted
  /// part). Null seeks the controller directly.
  final ValueChanged<Duration>? onSeek;

  /// Fired on any interaction with the pill (buttons, slider
  /// movement) so the owner can restart its auto-hide countdown.
  final VoidCallback? onInteraction;

  /// Scrub lifecycle: the owner pins the pill visible between
  /// these two.
  final VoidCallback? onScrubStart;
  final VoidCallback? onScrubEnd;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ui.ImageFilter.blur(sigmaX: 16, sigmaY: 16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: BoxDecoration(
            color: VydraColors.surfaceFrosted,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: VydraColors.border),
          ),
          child: ValueListenableBuilder<VideoPlayerValue>(
            valueListenable: controller,
            builder: (
              BuildContext context,
              VideoPlayerValue value,
              Widget? child,
            ) {
              final int durationMs = value.duration.inMilliseconds;
              final int positionMs = value.position.inMilliseconds
                  .clamp(0, durationMs > 0 ? durationMs : 0)
                  .toInt();
              return Row(
                children: <Widget>[
                  IconButton(
                    icon: Icon(
                      value.isPlaying ? Icons.pause : Icons.play_arrow,
                      color: VydraColors.textPrimary,
                    ),
                    onPressed: () {
                      onInteraction?.call();
                      onTogglePlay();
                    },
                  ),
                  IconButton(
                    icon: Icon(
                      muted ? Icons.volume_off : Icons.volume_up,
                      size: 20,
                      color: VydraColors.textPrimary,
                    ),
                    tooltip: muted ? 'Unmute' : 'Mute',
                    onPressed: () {
                      onInteraction?.call();
                      onToggleMute();
                    },
                  ),
                  Text(
                    _formatDuration(value.position),
                    style: const TextStyle(
                      fontSize: 11,
                      color: VydraColors.textSecondary,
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
                          enabledThumbRadius: 6,
                        ),
                        overlayShape: const RoundSliderOverlayShape(
                          overlayRadius: 12,
                        ),
                      ),
                      child: Slider(
                        value: durationMs > 0 ? positionMs.toDouble() : 0,
                        max: durationMs > 0 ? durationMs.toDouble() : 1,
                        onChangeStart: (_) => onScrubStart?.call(),
                        onChangeEnd: (_) => onScrubEnd?.call(),
                        onChanged: (double v) {
                          onInteraction?.call();
                          final Duration target =
                              Duration(milliseconds: v.round());
                          if (onSeek != null) {
                            onSeek!(target);
                          } else {
                            controller.seekTo(target);
                          }
                        },
                      ),
                    ),
                  ),
                  Text(
                    _formatDuration(value.duration),
                    style: const TextStyle(
                      fontSize: 11,
                      color: VydraColors.textSecondary,
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
              );
            },
          ),
        ),
      ),
    );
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
  });

  final int durationMs;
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
    final bool isTrimmed = startMs > 0 || endMs < durationMs;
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
            max: durationMs.toDouble(),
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
    required this.exporting,
    required this.progress,
    required this.exportedPath,
    required this.exportedSizeBytes,
    required this.errorMessage,
    required this.previewingExport,
    required this.onExport,
    required this.onTogglePreview,
  });

  /// True for photo projects: the card explains that photo export
  /// comes later and hides the video export action.
  final bool photoProject;
  final bool hasVideo;
  final String rangeLabel;
  final bool exporting;
  final double? progress;
  final String? exportedPath;
  final int? exportedSizeBytes;
  final String? errorMessage;
  final bool previewingExport;
  final VoidCallback onExport;
  final VoidCallback onTogglePreview;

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
                label:
                    Text(exporting ? 'Exporting…' : 'Export trimmed video'),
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
          ],
        ],
      ),
    );
  }
}

/// One compact tile in the tools strip: icon in a soft square over
/// a small label, ~56px wide, in a horizontally scrolling row. The
/// selected tile (Trim, while its sliders are expanded) takes the
/// accent — the design system's "active tool" moment. Premium tools
/// wear a tiny silver "Pass" tag on the icon square's corner.
class _DockTile extends StatelessWidget {
  const _DockTile({
    required this.icon,
    required this.label,
    this.selected = false,
    this.premium = false,
    this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool premium;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final Widget iconBox = Container(
      width: 34,
      height: 34,
      decoration: BoxDecoration(
        color: selected || premium
            ? VydraColors.accentSoft
            : VydraColors.surfaceFrosted,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: VydraColors.border),
      ),
      child: Icon(
        icon,
        size: 17,
        color: selected
            ? VydraColors.accent
            : premium
                ? VydraColors.silver
                : VydraColors.textSecondary,
      ),
    );
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        width: 56,
        padding: const EdgeInsets.symmetric(vertical: 3),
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
            const SizedBox(height: 4),
            Text(
              label,
              maxLines: 2,
              textAlign: TextAlign.center,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 9.5,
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
    );
  }
}

/// One inert row in the placeholder settings sheet.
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
