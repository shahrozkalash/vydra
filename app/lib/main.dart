import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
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
/// from the gallery, and plays it in the editor preview. The six tabs and
/// their tool panels remain placeholders for M2 slices 2+, M3 and M4.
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
            border: Border.all(color: VydraColors.accent),
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.workspace_premium_outlined,
                size: 16,
                color: VydraColors.accent,
              ),
              SizedBox(width: 6),
              Text(
                'Vydra Pass',
                style: TextStyle(
                  color: VydraColors.accent,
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

/// Tiny "Vydra Pass" pill carried by premium tool tiles.
class _PassChip extends StatelessWidget {
  const _PassChip();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: VydraColors.accentSoft,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: VydraColors.accent),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Icon(
            Icons.workspace_premium_outlined,
            size: 11,
            color: VydraColors.accent,
          ),
          SizedBox(width: 4),
          Text(
            'Vydra Pass',
            style: TextStyle(
              color: VydraColors.accent,
              fontSize: 10,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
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

  Future<void> _createProject() async {
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _NameProjectDialog(),
    );
    if (name == null || !mounted) return;
    final Project project = await _store.create(name);
    await _reload();
    if (!mounted) return;
    await _openProject(project);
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
            'The source video file itself is not deleted.',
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
        title: const Text(
          'Vydra',
          style: TextStyle(fontWeight: FontWeight.w700),
        ),
        actions: const <Widget>[VydraPassChip()],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF14141D), VydraColors.background],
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
        FilledButton.icon(
          onPressed: _createProject,
          icon: const Icon(Icons.add),
          label: const Text('New Project'),
        ),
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
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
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
              'Your edits will live here. Start one and cut it by hand — '
              'or tell your AI what to make.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                color: VydraColors.textSecondary,
              ),
            ),
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: _createProject,
              icon: const Icon(Icons.add),
              label: const Text('New Project'),
            ),
          ],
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
        FilledButton(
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
    final bool hasVideo = project.sourceVideoPath != null;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[VydraColors.surface, VydraColors.surfaceRaised],
        ),
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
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
          child: const Icon(
            Icons.movie_outlined,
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
          hasVideo
              ? '${_formatDate(project.createdAt)} · Video imported'
              : _formatDate(project.createdAt),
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

/// The editor: preview with real playback on top, a header row (project
/// name + import state), the active tab's tool panel, and the six tabs
/// in a frosted bottom bar.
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
  int _tabIndex = 0;
  final ImagePicker _picker = ImagePicker();
  VideoPlayerController? _controller;
  bool _videoReady = false;
  bool _videoMissing = false;
  bool _importing = false;

  @override
  void initState() {
    super.initState();
    final String? path = widget.project.sourceVideoPath;
    if (path != null) {
      _loadVideo(path);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  /// Loads (or reloads) the preview player for [path]. A path that no
  /// longer exists on disk lands in the graceful missing-file state.
  Future<void> _loadVideo(String path) async {
    final File file = File(path);
    if (!await file.exists()) {
      if (!mounted) return;
      setState(() {
        _videoReady = false;
        _videoMissing = true;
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
        _videoReady = false;
        _videoMissing = true;
      });
      return;
    }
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
    });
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
      widget.project.sourceVideoPath = picked.path;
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

  void _togglePlay() {
    final VideoPlayerController? controller = _controller;
    if (controller == null || !controller.value.isInitialized) return;
    if (controller.value.isPlaying) {
      controller.pause();
    } else {
      // Replay from the start when parked on the last frame.
      if (controller.value.position >= controller.value.duration) {
        controller.seekTo(Duration.zero);
      }
      controller.play();
    }
  }

  String get _importStateLabel {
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
      appBar: AppBar(
        title: Text(widget.project.name),
        actions: const <Widget>[VydraPassChip()],
      ),
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF14141D), VydraColors.background],
          ),
        ),
        child: Column(
          children: <Widget>[
            _buildPreview(),
            _buildHeaderRow(),
            Expanded(
              child: AnimatedSwitcher(
                duration: VydraMotion.panel,
                switchInCurve: VydraMotion.spring,
                switchOutCurve: Curves.easeIn,
                transitionBuilder: (
                  Widget child,
                  Animation<double> animation,
                ) {
                  final Animation<Offset> slide = Tween<Offset>(
                    begin: const Offset(0.04, 0),
                    end: Offset.zero,
                  ).animate(animation);
                  return FadeTransition(
                    opacity: animation,
                    child: SlideTransition(position: slide, child: child),
                  );
                },
                child: _ToolPanel(
                  key: ValueKey<int>(_tabIndex),
                  tab: kEditorTabs[_tabIndex],
                  leadingAction: _tabIndex == 0
                      ? _ImportActionCard(
                          importing: _importing,
                          hasVideo:
                              widget.project.sourceVideoPath != null &&
                              !_videoMissing,
                          onTap: _importVideo,
                        )
                      : null,
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: ClipRect(
        child: BackdropFilter(
          filter: ui.ImageFilter.blur(sigmaX: 20, sigmaY: 20),
          child: NavigationBar(
            backgroundColor: VydraColors.surfaceFrosted,
            selectedIndex: _tabIndex,
            onDestinationSelected: (int index) {
              HapticFeedback.selectionClick();
              setState(() {
                _tabIndex = index;
              });
            },
            destinations: <Widget>[
              for (final EditorTab tab in kEditorTabs)
                NavigationDestination(
                  icon: Icon(tab.icon),
                  label: tab.label,
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Project name + import state, under the preview.
  Widget _buildHeaderRow() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Row(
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
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    color: VydraColors.textPrimary,
                  ),
                ),
                const SizedBox(height: 3),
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
        ],
      ),
    );
  }

  /// The preview stage: rounded frame (radius 20), thin border, and —
  /// once a video is loaded — the player with a frosted transport bar
  /// floating over its bottom edge.
  Widget _buildPreview() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: AspectRatio(
        aspectRatio: 16 / 9,
        child: Container(
          decoration: BoxDecoration(
            color: VydraColors.surface,
            borderRadius: VydraRadii.sheetRadius,
            border: Border.all(color: VydraColors.border),
          ),
          child: ClipRRect(
            borderRadius: VydraRadii.sheetRadius,
            child: _buildPreviewContent(),
          ),
        ),
      ),
    );
  }

  Widget _buildPreviewContent() {
    final VideoPlayerController? controller = _controller;
    if (_videoReady && controller != null) {
      return Stack(
        fit: StackFit.expand,
        children: <Widget>[
          Center(
            child: GestureDetector(
              onTap: _togglePlay,
              child: AspectRatio(
                aspectRatio: _safeAspectRatio(controller),
                child: VideoPlayer(controller),
              ),
            ),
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
            child: _TransportBar(
              controller: controller,
              onTogglePlay: _togglePlay,
            ),
          ),
        ],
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
            FilledButton.icon(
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
              FilledButton.icon(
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
  });

  final VideoPlayerController controller;
  final VoidCallback onTogglePlay;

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
                    onPressed: onTogglePlay,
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
                        onChanged: (double v) {
                          controller.seekTo(
                            Duration(milliseconds: v.round()),
                          );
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

/// The Edit tab's real action card: import (or replace) the source video.
class _ImportActionCard extends StatelessWidget {
  const _ImportActionCard({
    required this.importing,
    required this.hasVideo,
    required this.onTap,
  });

  final bool importing;
  final bool hasVideo;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: VydraColors.accentSoft,
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.accent),
      ),
      child: ListTile(
        leading: importing
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(
                Icons.file_upload_outlined,
                size: 22,
                color: VydraColors.accent,
              ),
        title: Text(
          hasVideo ? 'Replace video' : 'Import video',
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            color: VydraColors.textPrimary,
          ),
        ),
        subtitle: const Text(
          'Pick a clip from your gallery',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textSecondary,
          ),
        ),
        trailing: const Icon(
          Icons.chevron_right,
          size: 18,
          color: VydraColors.accent,
        ),
        onTap: importing ? null : onTap,
      ),
    );
  }
}

/// One tab's panel: optional leading action (the Edit tab's import card),
/// tagline, and its tools as tiles.
class _ToolPanel extends StatelessWidget {
  const _ToolPanel({super.key, required this.tab, this.leadingAction});

  final EditorTab tab;
  final Widget? leadingAction;

  @override
  Widget build(BuildContext context) {
    return ListView(
      // Bottom padding clears the frosted tab bar (extendBody is on).
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
      children: <Widget>[
        if (leadingAction != null) leadingAction!,
        Text(
          tab.tagline,
          style: const TextStyle(
            fontSize: 13,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        for (final EditorTool tool in tab.tools) _ToolRow(tool: tool),
        const SizedBox(height: 4),
        const Text(
          'These tools land across M2–M4.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textTertiary,
          ),
        ),
      ],
    );
  }
}

/// One tool tile: gradient surface, hairline border, its own icon in a
/// soft square, the user-facing name, and — for premium tools — the
/// Vydra Pass chip instead of the chevron.
class _ToolRow extends StatelessWidget {
  const _ToolRow({required this.tool});

  final EditorTool tool;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[VydraColors.surface, VydraColors.surfaceRaised],
        ),
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: ListTile(
        leading: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            color: tool.premium
                ? VydraColors.accentSoft
                : VydraColors.surfaceFrosted,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: VydraColors.border),
          ),
          child: Icon(
            tool.icon,
            size: 19,
            color: tool.premium
                ? VydraColors.accent
                : VydraColors.textSecondary,
          ),
        ),
        title: Text(
          tool.name,
          style: const TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w500,
            color: VydraColors.textPrimary,
          ),
        ),
        trailing: tool.premium
            ? const _PassChip()
            : const Icon(
                Icons.chevron_right,
                size: 18,
                color: VydraColors.textTertiary,
              ),
        onTap: () =>
            _showSnack(context, '${tool.name} arrives in a later milestone'),
      ),
    );
  }
}
