import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'theme.dart';

void main() {
  runApp(const VydraApp());
}

/// Vydra — Stage 5 / M1 shell.
///
/// M1 is the skeleton plus the build pipeline only: a project-list home and
/// an editor shell carrying the six decided tabs. Editing features land in
/// M2 (core editing), M3 (tool tabs) and M4 (AI Studio).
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

/// One editor tab: label and icon for the bottom navigation, plus the
/// user-facing tool names it will carry (MODULES.md, 2026-12-02 layout).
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
  final List<String> tools;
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
    tools: <String>[
      'Video Tools',
      'Editor Core',
      'Speed & Reverse',
      'Keyframes',
      'Clean Cut (I-frame)',
      'Multicam',
      'Nested Sequences',
      'Text Editor',
    ],
  ),
  EditorTab(
    label: 'Color & Image',
    icon: Icons.color_lens_outlined,
    tagline: 'Grade, sharpen and steady the picture.',
    tools: <String>[
      'Color Studio',
      'Clarity & Sharpen',
      'Perspective',
      'Motion Blur',
      'LockSteady',
      'Mask Blur',
      'Color Scopes',
      'Color Tools',
      'Smart Continuity',
    ],
  ),
  EditorTab(
    label: 'Effects & Tracking',
    icon: Icons.blur_on,
    tagline: 'Overlays, animation and things that follow the action.',
    tools: <String>[
      'Auto Follow',
      '3D Track',
      'Overlays',
      'Animation',
      'Cutout',
      'Particles',
      'Chroma Key',
      'Split Screen',
    ],
  ),
  EditorTab(
    label: 'Audio',
    icon: Icons.graphic_eq,
    tagline: 'Sound, layers and voice.',
    tools: <String>[
      'Audio Tools',
      'Audio Split',
      'Voice Enhance',
    ],
  ),
  EditorTab(
    label: 'AI Studio',
    icon: Icons.auto_awesome,
    tagline: 'Your own AI drives the edit — or show it a reference.',
    tools: <String>[
      'Match This Edit',
      'AI Edit Session',
      'Brush Tracker',
      'Object Remover',
      'Best Thumbnail',
    ],
  ),
  EditorTab(
    label: 'Export & License',
    icon: Icons.ios_share,
    tagline: 'Finish, check and share — and Vydra Pass.',
    tools: <String>[
      'Vydra Pass',
      'Quality Inspector',
      'GIF Export',
      'Thumbnail',
      'Platform Presets',
    ],
  ),
];

void _showSnack(BuildContext context, String message) {
  ScaffoldMessenger.of(context).showSnackBar(
    SnackBar(content: Text(message)),
  );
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

/// Home: the project list. M1 shows the empty state only; real projects
/// arrive with M2's project layer.
class ProjectListScreen extends StatelessWidget {
  const ProjectListScreen({super.key});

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
      body: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Icon(
                Icons.video_library_outlined,
                size: 64,
                color: VydraColors.textTertiary,
              ),
              const SizedBox(height: 20),
              const Text(
                'No projects yet',
                style: TextStyle(
                  fontSize: 20,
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
                onPressed: () => _showSnack(context, 'Coming in M2'),
                icon: const Icon(Icons.add),
                label: const Text('New Project'),
              ),
              const SizedBox(height: 12),
              TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (BuildContext context) =>
                          const EditorScreen(),
                    ),
                  );
                },
                child: const Text('Preview the editor shell (M1)'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The editor shell: preview placeholder on top, the active tab's tool
/// panel below, and the six tabs as bottom navigation.
class EditorScreen extends StatefulWidget {
  const EditorScreen({super.key});

  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  int _tabIndex = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Untitled project'),
        actions: const <Widget>[VydraPassChip()],
      ),
      body: Column(
        children: <Widget>[
          const _PreviewPlaceholder(),
          Expanded(
            child: IndexedStack(
              index: _tabIndex,
              children: <Widget>[
                for (final EditorTab tab in kEditorTabs)
                  _ToolPanel(tab: tab),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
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
    );
  }
}

/// 16:9 preview stage placeholder — the real preview lands in M2.
class _PreviewPlaceholder extends StatelessWidget {
  const _PreviewPlaceholder();

  @override
  Widget build(BuildContext context) {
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
          child: const Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Icon(
                  Icons.play_circle_outline,
                  size: 40,
                  color: VydraColors.textTertiary,
                ),
                SizedBox(height: 8),
                Text(
                  'Preview arrives in M2',
                  style: TextStyle(
                    fontSize: 13,
                    color: VydraColors.textSecondary,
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

/// One tab's placeholder panel: tagline plus its tools by user-facing name.
class _ToolPanel extends StatelessWidget {
  const _ToolPanel({required this.tab});

  final EditorTab tab;

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      children: <Widget>[
        Text(
          tab.tagline,
          style: const TextStyle(
            fontSize: 13,
            color: VydraColors.textSecondary,
          ),
        ),
        const SizedBox(height: 12),
        for (final String tool in tab.tools) _ToolRow(tab: tab, name: tool),
        const SizedBox(height: 4),
        const Text(
          'M1 shell — these tools land across M2–M4.',
          style: TextStyle(
            fontSize: 12,
            color: VydraColors.textTertiary,
          ),
        ),
      ],
    );
  }
}

class _ToolRow extends StatelessWidget {
  const _ToolRow({required this.tab, required this.name});

  final EditorTab tab;
  final String name;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        color: VydraColors.surface,
        borderRadius: VydraRadii.cardRadius,
        border: Border.all(color: VydraColors.border),
      ),
      child: ListTile(
        leading: Icon(tab.icon, size: 20, color: VydraColors.textSecondary),
        title: Text(
          name,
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
        onTap: () => _showSnack(context, '$name is not in the M1 shell yet'),
      ),
    );
  }
}
