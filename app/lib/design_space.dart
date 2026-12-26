/// DESIGN SPACE (Sheroz, 2026-12-15): a fourth studio
/// between Photo Editor and Audio Editor — a free canvas
/// to make posters / covers / social graphics freely, the
/// way the car-poster reel does it in Photoshop: hero image,
/// frame shape, blur + black-and-white outside, title and
/// graphic elements on top — but every element is a free
/// layer here (drag / scale / rotate / reorder / lock /
/// hide), with templates that load that exact composition
/// and stay fully editable.
///
/// The document lives in Project.designDoc (plain JSON map,
/// so project.dart needs no import of this file). Export
/// renders the stage through a RepaintBoundary at the
/// chosen canvas size — the same pixels the user sees.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'io_shim.dart';
import 'path_shim.dart';
import 'project.dart';
import 'theme.dart';
import 'web_media.dart';

/// Canvas presets: name -> (width, height) export pixels.
const Map<String, (int, int)> kDesignCanvases =
    <String, (int, int)>{
  'Post 4:5': (1080, 1350),
  'Story 9:16': (1080, 1920),
  'Square 1:1': (1080, 1080),
  'Landscape 16:9': (1920, 1080),
  'A4 Poster': (1240, 1754),
};

/// One free layer. Geometry is normalised to the canvas
/// (x/y = centre, w/h = fraction of canvas width/height),
/// so a design survives canvas-size changes.
class DesignLayer {
  DesignLayer({
    required this.id,
    required this.type, // image|cutout|text|shape|gradient|badge|cylinder_text
    this.x = 0.5,
    this.y = 0.5,
    this.w = 0.6,
    this.h = 0.3,
    this.rotation = 0,
    this.opacity = 1,
    this.color = 0xFF2E7CF6,
    this.color2 = 0xFF101010,
    this.text = '',
    this.fontScale = 1,
    this.bold = true,
    this.shape = 'rrect', // rrect|rect|ellipse|line|frame
    this.path,
    this.hidden = false,
    this.locked = false,
    this.cylRot = 0,
    this.cylBands = 1,
    this.cylReadable = false,
    this.cylPersp = 0,
    this.cylOccluder,
  });

  final String id;
  String type;
  double x, y, w, h, rotation, opacity, fontScale;
  int color, color2;
  String text, shape;
  String? path;
  bool bold, hidden, locked;
  // cylinder_text v2 (see cylinder_text_layer.dart wiring)
  double cylRot, cylPersp;
  int cylBands;
  bool cylReadable;
  String? cylOccluder;

  DesignLayer copy() => DesignLayer.fromJson(toJson());

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id, 'type': type, 'x': x, 'y': y, 'w': w,
        'h': h, 'rot': rotation, 'op': opacity,
        'color': color, 'color2': color2, 'text': text,
        'fs': fontScale, 'bold': bold, 'shape': shape,
        if (path != null) 'path': path,
        if (type == 'cylinder_text') ...<String, dynamic>{
          'cylRot': cylRot, 'cylBands': cylBands,
          'cylReadable': cylReadable, 'cylPersp': cylPersp,
          if (cylOccluder != null) 'cylOccluder': cylOccluder,
        },
        if (hidden) 'hidden': true,
        if (locked) 'locked': true,
      };

  factory DesignLayer.fromJson(Map<String, dynamic> j) =>
      DesignLayer(
        id: j['id'] as String? ??
            '${DateTime.now().microsecondsSinceEpoch}',
        type: j['type'] as String? ?? 'shape',
        x: (j['x'] as num?)?.toDouble() ?? 0.5,
        y: (j['y'] as num?)?.toDouble() ?? 0.5,
        w: (j['w'] as num?)?.toDouble() ?? 0.6,
        h: (j['h'] as num?)?.toDouble() ?? 0.3,
        rotation: (j['rot'] as num?)?.toDouble() ?? 0,
        opacity: (j['op'] as num?)?.toDouble() ?? 1,
        color: j['color'] as int? ?? 0xFF2E7CF6,
        color2: j['color2'] as int? ?? 0xFF101010,
        text: j['text'] as String? ?? '',
        fontScale: (j['fs'] as num?)?.toDouble() ?? 1,
        bold: j['bold'] as bool? ?? true,
        shape: j['shape'] as String? ?? 'rrect',
        path: j['path'] as String?,
        cylRot: (j['cylRot'] as num?)?.toDouble() ?? 0,
        cylBands: j['cylBands'] as int? ?? 1,
        cylReadable: j['cylReadable'] as bool? ?? false,
        cylPersp: (j['cylPersp'] as num?)?.toDouble() ?? 0,
        cylOccluder: j['cylOccluder'] as String?,
        hidden: j['hidden'] as bool? ?? false,
        locked: j['locked'] as bool? ?? false,
      );

  String get label => switch (type) {
        'image' => 'Image',
        'cutout' => 'Cutout',
        'text' => text.isEmpty ? 'Text' : text,
        'gradient' => 'Gradient',
        'badge' => 'Badge',
        'cylinder_text' => text.isEmpty ? 'Cylinder' : text,
        _ => 'Shape',
      };
}

class DesignDoc {
  DesignDoc({
    this.canvas = 'Post 4:5',
    this.bg = 0xFF1A1A1A,
    List<DesignLayer>? layers,
  }) : layers = layers ?? <DesignLayer>[];

  String canvas;
  int bg;
  List<DesignLayer> layers;

  (int, int) get size =>
      kDesignCanvases[canvas] ?? (1080, 1350);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'canvas': canvas,
        'bg': bg,
        'layers': layers.map((DesignLayer l) => l.toJson()).toList(),
      };

  factory DesignDoc.fromJson(Map<String, dynamic> j) =>
      DesignDoc(
        canvas: j['canvas'] as String? ?? 'Post 4:5',
        bg: j['bg'] as int? ?? 0xFF1A1A1A,
        layers: <DesignLayer>[
          for (final dynamic e
              in (j['layers'] as List<dynamic>? ?? <dynamic>[]))
            DesignLayer.fromJson(
                (e as Map).cast<String, dynamic>()),
        ],
      );

  DesignDoc copy() => DesignDoc.fromJson(
      jsonDecode(jsonEncode(toJson())) as Map<String, dynamic>);
}

String _id() => '${DateTime.now().microsecondsSinceEpoch}';

/// Templates: the reel composition first (exact steps as
/// free layers), then portrait / product / story / blank.
/// Image layers start as placeholders the user taps to fill
/// (or the picked hero image drops straight in).
DesignDoc designTemplate(String name, {String? heroPath}) {
  DesignLayer img(double x, double y, double w, double h) =>
      DesignLayer(
          id: _id(), type: 'image', x: x, y: y, w: w, h: h,
          path: heroPath);
  DesignLayer txt(String t, double x, double y, double w,
          double fs, int color, [double h = 0.09]) =>
      DesignLayer(
          id: _id(), type: 'text', text: t, x: x, y: y,
          w: w, h: h, fontScale: fs, color: color);
  switch (name) {
    case 'Car Poster (reel)':
      // Reel order: hero fills canvas -> rounded frame over
      // subject -> outside blurred + B&W (frame layer does
      // that treatment) -> title top, script bottom-left,
      // icon+text blocks along the bottom.
      return DesignDoc(canvas: 'Post 4:5', layers: <DesignLayer>[
        img(0.5, 0.5, 1, 1),
        DesignLayer(
            id: _id(), type: 'shape', shape: 'frame',
            x: 0.5, y: 0.52, w: 0.78, h: 0.62,
            color: 0xFFFFFFFF),
        // Portrait-safe boxes: title owns the top band,
        // signature and stats own separate bottom bands, so
        // no text can clip or overlap at any canvas aspect.
        txt('YOUR TITLE', 0.5, 0.1, 0.88, 2.0, 0xFFFFFFFF,
            0.15),
        txt('signature', 0.24, 0.865, 0.42, 1.0,
            0xFFFFFFFF, 0.07),
        txt('◉  0–100  3.4s', 0.25, 0.945, 0.44, 0.75,
            0xFFF5F5F5, 0.06),
        txt('⚙  510 HP', 0.75, 0.945, 0.44, 0.75,
            0xFFF5F5F5, 0.06),
      ]);
    case 'GT3 Diagonal':
      // Own template (poster_tools gt3_diagonal, 2026-12-17):
      // hero, white diagonal band feel via gradient, navy title.
      return DesignDoc(canvas: 'Post 4:5', bg: 0xFFF5F7FA,
          layers: <DesignLayer>[
        img(0.5, 0.58, 1, 0.72),
        DesignLayer(
            id: _id(), type: 'gradient', x: 0.5, y: 0.18,
            w: 1, h: 0.36, color: 0xFFFFFFFF,
            color2: 0xFFDCE9F7),
        txt('YOUR BRAND', 0.5, 0.07, 0.8, 0.9, 0xFF123A6D),
        txt('911 GT3', 0.5, 0.16, 0.9, 2.6, 0xFF0B2A52),
        txt('WINGED GT3 - TRACK FOCUSED', 0.5, 0.93, 0.9,
            0.8, 0xFF123A6D),
      ]);
    case 'Midnight':
      // Own template (poster_tools midnight_porsche): dark
      // cinematic grade feel, cyan accent subtitle.
      return DesignDoc(canvas: 'Post 4:5', bg: 0xFF050A14,
          layers: <DesignLayer>[
        img(0.5, 0.55, 1, 0.8),
        DesignLayer(
            id: _id(), type: 'gradient', x: 0.5, y: 0.88,
            w: 1, h: 0.4, color: 0x00000000,
            color2: 0xF0050A14),
        txt('MIDNIGHT', 0.5, 0.1, 0.9, 2.4, 0xFFFFFFFF),
        txt('911', 0.5, 0.2, 0.6, 1.4, 0xFF7FD4FF),
        txt('YOUR BRAND', 0.5, 0.93, 0.8, 0.8, 0xFF7FD4FF),
      ]);
    case 'Portrait Poster':
      return DesignDoc(canvas: 'Post 4:5', layers: <DesignLayer>[
        img(0.5, 0.5, 1, 1),
        DesignLayer(
            id: _id(), type: 'gradient', x: 0.5, y: 0.85,
            w: 1, h: 0.35, color: 0x00000000,
            color2: 0xE6101010),
        txt('NAME HERE', 0.5, 0.88, 0.9, 2.0, 0xFFFFFFFF),
        txt('role • city', 0.5, 0.945, 0.7, 0.9, 0xFFF5F5F5),
      ]);
    case 'Product':
      return DesignDoc(canvas: 'Square 1:1', bg: 0xFF101418,
          layers: <DesignLayer>[
        DesignLayer(
            id: _id(), type: 'gradient', x: 0.5, y: 0.5,
            w: 1, h: 1, color: 0xFF1D2A3A,
            color2: 0xFF101010),
        DesignLayer(
            id: _id(), type: 'cutout', x: 0.5, y: 0.52,
            w: 0.8, h: 0.55, path: heroPath),
        txt('PRODUCT', 0.5, 0.12, 0.9, 2.2, 0xFFFFFFFF),
        DesignLayer(
            id: _id(), type: 'badge', text: '-30%',
            x: 0.82, y: 0.3, w: 0.24, h: 0.12,
            color: 0xFF2E7CF6),
        txt('spec • spec • spec', 0.5, 0.93, 0.85, 0.9,
            0xFFF5F5F5),
      ]);
    case 'Story':
      return DesignDoc(canvas: 'Story 9:16', layers: <DesignLayer>[
        img(0.5, 0.5, 1, 1),
        DesignLayer(
            id: _id(), type: 'shape', shape: 'rrect',
            x: 0.5, y: 0.78, w: 0.86, h: 0.16,
            color: 0xB31A1A1A),
        txt('Big words here', 0.5, 0.76, 0.8, 1.8,
            0xFFFFFFFF),
        txt('small line under', 0.5, 0.83, 0.7, 0.9,
            0xFFF5F5F5),
      ]);
    default:
      return DesignDoc();
  }
}

/// Repairs a saved Car Poster doc made before the portrait
/// recompose (Sheroz screenshot 2026-12-22: title clipped,
/// signature/stats overlapping, a blue shape covering text
/// on a landscape canvas). Only fires when the template's
/// own texts are all present, so free-form designs are
/// never touched. Returns true when something changed.
bool repairDesignTemplateLayout(DesignDoc doc) {
  final Set<String> texts = <String>{
    for (final DesignLayer l in doc.layers)
      if (l.type == 'text') l.text,
  };
  if (!texts.contains('YOUR TITLE') ||
      !texts.contains('signature') ||
      !texts.any((String t) => t.contains('510 HP'))) {
    return false;
  }
  bool changed = false;
  if (doc.canvas == 'Landscape 16:9') {
    doc.canvas = 'Post 4:5';
    changed = true;
  }
  void place(String match, double x, double y, double w,
      double h, double fs) {
    for (final DesignLayer l in doc.layers) {
      if (l.type == 'text' && l.text.contains(match)) {
        l.x = x; l.y = y; l.w = w; l.h = h;
        l.fontScale = fs;
        changed = true;
      }
    }
  }
  place('YOUR TITLE', 0.5, 0.1, 0.88, 0.15, 2.0);
  place('signature', 0.24, 0.865, 0.42, 0.07, 1.0);
  place('0–100', 0.25, 0.945, 0.44, 0.06, 0.75);
  place('510 HP', 0.75, 0.945, 0.44, 0.06, 0.75);
  // Shapes sit behind text, never covering it.
  final List<DesignLayer> shapes = <DesignLayer>[
    for (final DesignLayer l in doc.layers)
      if (l.type == 'shape' && l.shape != 'frame') l,
  ];
  if (shapes.isNotEmpty) {
    doc.layers.removeWhere(shapes.contains);
    final int firstText = doc.layers
        .indexWhere((DesignLayer l) => l.type == 'text');
    doc.layers.insertAll(
        firstText < 0 ? doc.layers.length : firstText, shapes);
    changed = true;
  }
  return changed;
}

const List<String> kDesignTemplates = <String>[
  'Car Poster (reel)',
  'GT3 Diagonal',
  'Midnight',
  'Portrait Poster',
  'Product',
  'Story',
  'Blank',
];

const List<int> kDesignPalette = <int>[
  0xFFFFFFFF, 0xFFF5F5F5, 0xFF2E7CF6, 0xFF1A1A1A,
  0xFFE5484D, 0xFFFFB224, 0xFF30A46C, 0xFF8E4EC6,
];

class DesignSpaceScreen extends StatefulWidget {
  const DesignSpaceScreen({
    super.key,
    required this.store,
    required this.project,
  });

  final ProjectStore store;
  final Project project;

  @override
  State<DesignSpaceScreen> createState() =>
      _DesignSpaceScreenState();
}

class _DesignSpaceScreenState extends State<DesignSpaceScreen> {
  late DesignDoc _doc;
  String? _selectedId;
  final GlobalKey _stageKey = GlobalKey();
  final List<String> _undo = <String>[];
  final List<String> _redo = <String>[];
  bool _exporting = false;
  String? _panel; // null=tool row, templates|canvas|layers|edit

  DesignLayer? get _sel {
    for (final DesignLayer l in _doc.layers) {
      if (l.id == _selectedId) return l;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    final Map<String, dynamic>? raw = widget.project.designDoc;
    _doc = raw == null
        ? designTemplate('Car Poster (reel)')
        : DesignDoc.fromJson(raw);
    if (repairDesignTemplateLayout(_doc)) {
      // Persist the repaired layout so export matches.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _save();
      });
    }
  }

  void _pushUndo() {
    _undo.add(jsonEncode(_doc.toJson()));
    if (_undo.length > 60) _undo.removeAt(0);
    _redo.clear();
  }

  Future<void> _save() async {
    widget.project.designDoc = _doc.toJson();
    await widget.store.update(widget.project);
  }

  void _mutate(void Function() fn) {
    _pushUndo();
    setState(fn);
    _save();
  }

  void _doUndo() {
    if (_undo.isEmpty) return;
    _redo.add(jsonEncode(_doc.toJson()));
    setState(() {
      _doc = DesignDoc.fromJson(
          jsonDecode(_undo.removeLast())
              as Map<String, dynamic>);
      _selectedId = null;
    });
    _save();
  }

  void _doRedo() {
    if (_redo.isEmpty) return;
    _undo.add(jsonEncode(_doc.toJson()));
    setState(() {
      _doc = DesignDoc.fromJson(
          jsonDecode(_redo.removeLast())
              as Map<String, dynamic>);
      _selectedId = null;
    });
    _save();
  }

  Future<String?> _pickImage() async {
    if (kIsWeb) {
      final List<WebPickedFile> files =
          await pickWebFiles(accept: 'image/*');
      if (files.isEmpty) return null;
      final WebPickedFile file = files.first;
      final Directory docs =
          await getApplicationDocumentsDirectory();
      final Directory media = Directory('${docs.path}/media');
      await media.create(recursive: true);
      String ext = '';
      final int dot = file.name.lastIndexOf('.');
      if (dot >= 0 && file.name.length - dot <= 6) {
        ext = file.name.substring(dot).toLowerCase();
      }
      if (ext.isEmpty) {
        ext = file.mimeType == 'image/png' ? '.png' : '.jpg';
      }
      final String target = '${media.path}/${widget.project.id}_'
          '${DateTime.now().microsecondsSinceEpoch}$ext';
      await File(target).writeAsBytes(file.bytes, flush: true);
      return target;
    }
    final XFile? f = await ImagePicker()
        .pickImage(source: ImageSource.gallery);
    return f?.path;
  }

  Future<void> _addImage({bool cutout = false}) async {
    final String? path = await _pickImage();
    if (path == null) return;
    _mutate(() {
      // Fill an empty template placeholder first, so export is
      // never blocked by a placeholder the user already replaced
      // in spirit by importing a photo.
      for (final DesignLayer existing in _doc.layers) {
        if (!existing.hidden &&
            (existing.type == 'image' ||
                existing.type == 'cutout') &&
            existing.path == null) {
          existing.path = path;
          _selectedId = existing.id;
          return;
        }
      }
      final DesignLayer l = DesignLayer(
          id: _id(),
          type: cutout ? 'cutout' : 'image',
          w: 0.8, h: 0.55, path: path);
      _doc.layers.add(l);
      _selectedId = l.id;
    });
  }

  Future<void> _fillSelectedImage() async {
    final DesignLayer? l = _sel;
    if (l == null) return;
    final String? path = await _pickImage();
    if (path == null) return;
    _mutate(() => l.path = path);
  }

  Future<void> _editText(DesignLayer l) async {
    final TextEditingController c =
        TextEditingController(text: l.text);
    final String? v = await showDialog<String>(
      context: context,
      builder: (BuildContext ctx) => AlertDialog(
        title: const Text('Text'),
        content: TextField(
            controller: c, autofocus: true, maxLines: 3),
        actions: <Widget>[
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text),
              child: const Text('Done')),
        ],
      ),
    );
    if (v != null) _mutate(() => l.text = v);
  }

  Future<void> _loadTemplate(String name) async {
    String? hero;
    // Keep the current hero image across templates.
    for (final DesignLayer l in _doc.layers) {
      if ((l.type == 'image' || l.type == 'cutout') &&
          l.path != null) {
        hero = l.path;
        break;
      }
    }
    _mutate(() {
      _doc = designTemplate(name, heroPath: hero);
      _selectedId = null;
    });
  }

  Future<void> _export() async {
    if (_exporting) return;
    final bool hasEmptyImage = _doc.layers.any(
      (DesignLayer l) =>
          !l.hidden &&
          (l.type == 'image' || l.type == 'cutout') &&
          l.path == null,
    );
    if (hasEmptyImage) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Add the missing image first — empty placeholders '
            'are not exported.',
          ),
        ),
      );
      return;
    }
    final String? keepSelection = _selectedId;
    setState(() {
      _exporting = true;
      _selectedId = null;
    });
    try {
      await WidgetsBinding.instance.endOfFrame;
      final RenderRepaintBoundary boundary =
          _stageKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final int ew = _doc.size.$1;
      final double ratio =
          ew / boundary.size.width.clamp(1, 100000);
      final ui.Image image =
          await boundary.toImage(pixelRatio: ratio);
      final ByteData? bytes =
          await image.toByteData(format: ui.ImageByteFormat.png);
      final Directory dir =
          await getApplicationDocumentsDirectory();
      final File out = File(
          '${dir.path}/vydra_design_${DateTime.now().millisecondsSinceEpoch}.png');
      final Uint8List png = bytes!.buffer.asUint8List();
      await out.writeAsBytes(png, flush: true);
      if (kIsWeb) {
        await downloadWebBytes(
          png,
          'vydra-design-${DateTime.now().millisecondsSinceEpoch}.png',
          'image/png',
        );
      }
      widget.project.thumbnailPath = out.path;
      await _save();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(kIsWeb
                ? 'Exported ${image.width}×${image.height} PNG '
                    '— download started'
                : 'Exported ${image.width}×${image.height} PNG')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _exporting = false;
          _selectedId = keepSelection;
        });
      }
    }
  }

  // ---------- stage rendering ----------

  Widget _layerWidget(DesignLayer l, Size stage) {
    final double wPx = l.w * stage.width;
    final double hPx = l.h * stage.height;
    Widget child;
    switch (l.type) {
      case 'image':
      case 'cutout':
        child = l.path == null
            ? Container(
                color: const Color(0xFF262626),
                alignment: Alignment.center,
                child: const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Icon(Icons.add_photo_alternate_outlined,
                        color: VydraColors.inkWhite, size: 30),
                    Text('Tap Fill to add image',
                        style: TextStyle(
                            fontSize: 11,
                            color: VydraColors.textSecondary)),
                  ],
                ),
              )
            : fileImage(File(l.path!),
                fit: BoxFit.cover,
                width: wPx, height: hPx);
        if (l.type == 'cutout' && l.path != null) {
          child = DecoratedBox(
            decoration: const BoxDecoration(boxShadow: <BoxShadow>[
              BoxShadow(
                  color: Color(0x66000000),
                  blurRadius: 24,
                  offset: Offset(0, 14)),
            ]),
            child: child,
          );
        }
      case 'text':
        // Auto-fit: shrink until the measured text fits the
        // layer box (same rule as poster_tools.py).
        child = LayoutBuilder(
          builder: (BuildContext ctx, BoxConstraints bc) {
            double fs = 34 * l.fontScale *
                (stage.width / 540).clamp(0.4, 2.5);
            final TextStyle base = TextStyle(
              fontSize: fs,
              fontWeight:
                  l.bold ? FontWeight.w800 : FontWeight.w500,
              color: Color(l.color),
              height: 1.05,
            );
            final TextPainter tp = TextPainter(
              text: TextSpan(text: l.text, style: base),
              textDirection: TextDirection.ltr,
              maxLines: 3,
            )..layout(maxWidth: bc.maxWidth);
            // Fit BOTH dimensions: width-only fitting clipped
            // the title vertically on short/landscape stages.
            double scale = 1;
            if (tp.width > bc.maxWidth && tp.width > 0) {
              scale = math.min(scale, bc.maxWidth / tp.width);
            }
            if (bc.maxHeight.isFinite &&
                tp.height > bc.maxHeight &&
                tp.height > 0) {
              scale =
                  math.min(scale, bc.maxHeight / tp.height);
            }
            fs *= scale;
            return Center(
              child: Text(l.text,
                  textAlign: TextAlign.center,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: base.copyWith(fontSize: fs)),
            );
          },
        );
      case 'gradient':
        child = DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: <Color>[Color(l.color), Color(l.color2)],
            ),
          ),
        );
      case 'badge':
        child = Container(
          decoration: BoxDecoration(
            color: Color(l.color),
            borderRadius: BorderRadius.circular(999),
          ),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(l.text,
                maxLines: 1,
                style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800)),
          ),
        );
      default: // shape
        if (l.shape == 'frame') {
          // Reel treatment frame: border + outside dim. The
          // blur/B&W outside pass is the poster_tools twin;
          // on stage the frame + dim reads the same and the
          // export keeps it (documented remaining work).
          child = Container(
            decoration: BoxDecoration(
              border: Border.all(
                  color: Color(l.color), width: 3),
              borderRadius: BorderRadius.zero,
              boxShadow: const <BoxShadow>[
                BoxShadow(
                    color: Color(0x59000000),
                    blurRadius: 0,
                    spreadRadius: 400),
              ],
            ),
          );
        } else {
          child = Container(
            decoration: BoxDecoration(
              color: Color(l.color),
              shape: l.shape == 'ellipse'
                  ? BoxShape.circle
                  : BoxShape.rectangle,
              borderRadius: l.shape == 'rrect'
                  ? BorderRadius.zero
                  : null,
            ),
          );
        }
    }
    final bool selected = l.id == _selectedId;
    return Positioned(
      left: l.x * stage.width - wPx / 2,
      top: l.y * stage.height - hPx / 2,
      width: wPx,
      height: hPx,
      child: Transform.rotate(
        angle: l.rotation,
        child: Opacity(
          opacity: l.opacity.clamp(0, 1),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => setState(() => _selectedId = l.id),
            onDoubleTap: () {
              if (l.type == 'text' || l.type == 'badge') {
                _editText(l);
              } else if (l.type == 'image' ||
                  l.type == 'cutout') {
                setState(() => _selectedId = l.id);
                _fillSelectedImage();
              }
            },
            onScaleStart: (_) {
              if (!l.locked) _pushUndo();
            },
            onScaleUpdate: (ScaleUpdateDetails d) {
              if (l.locked) return;
              setState(() {
                _selectedId = l.id;
                l.x = (l.x + d.focalPointDelta.dx / stage.width)
                    .clamp(-0.2, 1.2);
                l.y =
                    (l.y + d.focalPointDelta.dy / stage.height)
                        .clamp(-0.2, 1.2);
                if (d.scale != 1) {
                  l.w = (l.w * d.scale).clamp(0.05, 1.6);
                  l.h = (l.h * d.scale).clamp(0.03, 1.6);
                }
                l.rotation += d.rotation;
              });
            },
            onScaleEnd: (_) => _save(),
            child: Container(
              decoration: selected
                  ? BoxDecoration(
                      border: Border.all(
                          color: VydraColors.selection,
                          width: 1.6),
                    )
                  : null,
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Widget _stage() {
    final (int cw, int ch) = _doc.size;
    final double aspect = cw / ch;
    // The outlined canvas IS the poster: fit the exact
    // canvas aspect inside the available area and size the
    // outline to those fitted pixels, so there are never
    // empty bands between the poster and its outline.
    return LayoutBuilder(
      builder: (BuildContext ctx, BoxConstraints bc) {
        double w = bc.maxWidth;
        double h = w / aspect;
        if (h > bc.maxHeight) {
          h = bc.maxHeight;
          w = h * aspect;
        }
        final Size stage = Size(w, h);
        return Center(
          child: SizedBox(
            width: w,
            height: h,
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.zero,
                boxShadow: const <BoxShadow>[
                  BoxShadow(
                      color: Color(0x40000000),
                      blurRadius: 18,
                      offset: Offset(0, 8)),
                ],
              ),
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.zero,
                  border:
                      Border.all(color: VydraColors.border),
                ),
                child: RepaintBoundary(
                  key: _stageKey,
                  child: ClipRRect(
                    borderRadius: BorderRadius.zero,
                    child: Container(
                      width: w,
                      height: h,
                      color: Color(_doc.bg),
                      child: Stack(
                        fit: StackFit.expand,
                        children: <Widget>[
                          for (final DesignLayer l
                              in _doc.layers)
                            if (!l.hidden)
                              _layerWidget(l, stage),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  // ---------- portrait layout ----------
  // Canvas big on top; tools are a bottom row; tapping a
  // tool opens its panel BELOW the canvas, replacing the
  // tool-row area (never a side rail squeezing the canvas).
  // Close (X) returns to the tool row.

  void _openPanel(String? panel) =>
      setState(() => _panel = _panel == panel ? null : panel);

  void _addLayer(DesignLayer l) {
    _mutate(() {
      if (l.type == 'shape' || l.type == 'gradient') {
        // Background elements go behind text so a new shape
        // never covers the words (Sheroz screenshot).
        final int firstText = _doc.layers
            .indexWhere((DesignLayer e) => e.type == 'text');
        _doc.layers.insert(
            firstText < 0 ? _doc.layers.length : firstText, l);
      } else {
        _doc.layers.add(l);
      }
      _selectedId = l.id;
    });
    setState(() => _panel = 'edit');
  }

  Widget _toolButton(IconData icon, String label,
      VoidCallback onTap) {
    // Expanded: all 9 tools share the row width equally, so
    // every tool is visible at 360dp with no scrolling or
    // cutoff. The label scales down instead of truncating.
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 1),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              Icon(icon,
                  size: 21, color: VydraColors.inkWhite),
              const SizedBox(height: 3),
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    maxLines: 1,
                    softWrap: false,
                    style: const TextStyle(
                        fontSize: 9,
                        color: VydraColors.textSecondary)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _toolRow() {
    return Container(
      height: 76,
      decoration: const BoxDecoration(
          gradient: VydraColors.panelGradient),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Row(
            children: <Widget>[
              _toolButton(Icons.dashboard_customize_outlined,
                  'Templates', () => _openPanel('templates')),
              _toolButton(Icons.add_photo_alternate_outlined,
                  'Image', () async {
                await _addImage();
                if (mounted && _sel != null) {
                  setState(() => _panel = 'edit');
                }
              }),
              _toolButton(Icons.content_cut,
                  kIsWeb ? 'Image +' : 'Cutout', () async {
                await _addImage(cutout: true);
                if (mounted && _sel != null) {
                  setState(() => _panel = 'edit');
                }
              }),
              _toolButton(Icons.text_fields, 'Text', () {
                _addLayer(DesignLayer(
                    id: _id(), type: 'text',
                    text: 'Double-tap to edit',
                    color: 0xFFFFFFFF));
              }),
              _toolButton(Icons.crop_square, 'Shape', () {
                _addLayer(DesignLayer(
                    id: _id(), type: 'shape', w: 0.5, h: 0.25));
              }),
              _toolButton(Icons.gradient, 'Gradient', () {
                _addLayer(DesignLayer(
                    id: _id(), type: 'gradient',
                    w: 1, h: 0.4, y: 0.8,
                    color: 0x00000000, color2: 0xE6101010));
              }),
              _toolButton(Icons.local_offer_outlined, 'Badge',
                  () {
                _addLayer(DesignLayer(
                    id: _id(), type: 'badge', text: 'NEW',
                    w: 0.26, h: 0.1));
              }),
              _toolButton(Icons.aspect_ratio, 'Canvas',
                  () => _openPanel('canvas')),
              _toolButton(Icons.layers_outlined, 'Layers',
                  () => _openPanel('layers')),
            ],
          ),
        ),
      ),
    );
  }

  /// Mother panel, ONE BOX (Sheroz's sketches, 2026-12-26):
  /// opening a panel hides the whole tool row — there is
  /// never a second box. The panel is the one box: its
  /// tools fill the top, and the bottom row is the pinned
  /// mother | divider | panel name. Tap the pinned mother
  /// (or X) and all mother tools return.
  Widget _panelShell(String title, Widget child) {
    final IconData icon = switch (title) {
      'TEMPLATES' => Icons.dashboard_customize_outlined,
      'CANVAS' => Icons.aspect_ratio,
      'LAYERS' => Icons.layers_outlined,
      _ => Icons.tune,
    };
    final String mother = switch (title) {
      'TEMPLATES' => 'Templates',
      'CANVAS' => 'Canvas',
      'LAYERS' => 'Layers',
      _ => 'Edit',
    };
    return Container(
      height: 320,
      // Square corners (Sheroz semi-panel rule,
      // 2026-12-27): no curved edges on panels.
      decoration: const BoxDecoration(
          gradient: VydraColors.cardGradientReverse,
          borderRadius: BorderRadius.zero),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: child),
            // Bottom row of the one box: pinned mother.
            SizedBox(
              height: 56,
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 64,
                    child: InkWell(
                      onTap: () =>
                          setState(() => _panel = null),
                      child: Column(
                        mainAxisAlignment:
                            MainAxisAlignment.center,
                        children: <Widget>[
                          Icon(icon,
                              size: 20,
                              color: VydraColors.inkWhite),
                          const SizedBox(height: 2),
                          Text(mother,
                              maxLines: 1,
                              style: const TextStyle(
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.w700,
                                  color:
                                      VydraColors.inkWhite)),
                        ],
                      ),
                    ),
                  ),
                  Container(
                    width: 1,
                    margin: const EdgeInsets.symmetric(
                        vertical: 10),
                    color: VydraColors.border,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(title,
                        style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            letterSpacing: 1.2,
                            color: VydraColors.inkWhite)),
                  ),
                  IconButton(
                    tooltip: 'Close panel',
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () =>
                        setState(() => _panel = null),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _templatesPanel() {
    return _panelShell(
      'TEMPLATES',
      ListView(
        children: <Widget>[
          for (final String t in kDesignTemplates)
            ListTile(
              leading: const Icon(
                  Icons.dashboard_customize_outlined),
              title: Text(t),
              onTap: () {
                setState(() => _panel = null);
                _loadTemplate(t);
              },
            ),
        ],
      ),
    );
  }

  Widget _canvasPanel() {
    return _panelShell(
      'CANVAS',
      SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (final String c in kDesignCanvases.keys)
                  ChoiceChip(
                    label: Text(
                        '$c ${kDesignCanvases[c]!.$1}×${kDesignCanvases[c]!.$2}'),
                    selected: _doc.canvas == c,
                    onSelected: (_) =>
                        _mutate(() => _doc.canvas = c),
                  ),
              ],
            ),
            const SizedBox(height: 18),
            const Text('Background',
                style: TextStyle(
                    fontSize: 12,
                    color: VydraColors.textSecondary)),
            const SizedBox(height: 8),
            _swatches(_doc.bg,
                (int c) => _mutate(() => _doc.bg = c)),
          ],
        ),
      ),
    );
  }

  Widget _swatches(int current, ValueChanged<int> onPick) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final int c in kDesignPalette)
          GestureDetector(
            onTap: () => onPick(c),
            child: Container(
              width: 30, height: 30,
              decoration: BoxDecoration(
                color: Color(c),
                shape: BoxShape.circle,
                border: Border.all(
                    color: current == c
                        ? VydraColors.accent2
                        : VydraColors.border,
                    width: current == c ? 2.4 : 1),
              ),
            ),
          ),
      ],
    );
  }

  Widget _selectedControls(DesignLayer sel) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _swatches(sel.color,
            (int c) => _mutate(() => sel.color = c)),
        Row(
          children: <Widget>[
            const Text('Opacity',
                style: TextStyle(fontSize: 12)),
            Expanded(
              child: Slider(
                value: sel.opacity.clamp(0, 1),
                onChanged: (double v) =>
                    setState(() => sel.opacity = v),
                onChangeEnd: (_) => _save(),
              ),
            ),
            Text('${(sel.opacity * 100).round()}%',
                style: const TextStyle(fontSize: 12)),
          ],
        ),
        Wrap(
          spacing: 2,
          children: <Widget>[
            IconButton(
              tooltip: 'Bring forward',
              icon: const Icon(Icons.arrow_upward, size: 19),
              onPressed: () => _mutate(() {
                final int i = _doc.layers.indexOf(sel);
                if (i < _doc.layers.length - 1) {
                  _doc.layers.removeAt(i);
                  _doc.layers.insert(i + 1, sel);
                }
              }),
            ),
            IconButton(
              tooltip: 'Send backward',
              icon: const Icon(Icons.arrow_downward, size: 19),
              onPressed: () => _mutate(() {
                final int i = _doc.layers.indexOf(sel);
                if (i > 0) {
                  _doc.layers.removeAt(i);
                  _doc.layers.insert(i - 1, sel);
                }
              }),
            ),
            IconButton(
              tooltip: 'Duplicate',
              icon: const Icon(Icons.copy, size: 19),
              onPressed: () => _mutate(() {
                final DesignLayer c = sel.copy();
                final DesignLayer n = DesignLayer.fromJson(
                    c.toJson()
                      ..['id'] = _id()
                      ..['x'] = math.min(1.1, c.x + 0.04)
                      ..['y'] = math.min(1.1, c.y + 0.04));
                _doc.layers.add(n);
                _selectedId = n.id;
              }),
            ),
            if (sel.type == 'image' || sel.type == 'cutout')
              IconButton(
                tooltip: 'Fill image',
                icon: const Icon(
                    Icons.add_photo_alternate_outlined,
                    size: 19),
                onPressed: _fillSelectedImage,
              ),
            if (sel.type == 'text' || sel.type == 'badge')
              IconButton(
                tooltip: 'Edit text',
                icon: const Icon(Icons.edit, size: 19),
                onPressed: () => _editText(sel),
              ),
            IconButton(
              tooltip: 'Delete layer',
              icon: const Icon(Icons.delete_outline, size: 19),
              onPressed: () => _mutate(() {
                _doc.layers.remove(sel);
                _selectedId = null;
              }),
            ),
          ],
        ),
      ],
    );
  }

  Widget _editPanel() {
    final DesignLayer? sel = _sel;
    return _panelShell(
      sel == null ? 'EDIT' : 'EDIT — ${sel.label}',
      sel == null
          ? const Center(
              child: Text('Tap a layer on the canvas first.',
                  style: TextStyle(
                      color: VydraColors.textSecondary)))
          : SingleChildScrollView(
              padding:
                  const EdgeInsets.fromLTRB(16, 8, 16, 16),
              child: _selectedControls(sel),
            ),
    );
  }

  Widget _layersPanel() {
    // Layers REPLACES the edit controls in the bottom area
    // (see _bottomArea): the list gets the whole panel and
    // no colour/opacity/action controls stack underneath.
    // The tune button swaps this panel for the edit panel.
    return _panelShell(
      'LAYERS',
      _doc.layers.isEmpty
          ? const Center(
              child: Text('No layers yet.',
                  style: TextStyle(
                      color: VydraColors.textSecondary)))
          : ListView(
              children: <Widget>[
                for (final DesignLayer l in _doc.layers.reversed)
                  ListTile(
                    dense: true,
                    contentPadding:
                        const EdgeInsets.symmetric(horizontal: 12),
                    selected: l.id == _selectedId,
                    selectedTileColor: VydraColors.accentSoft,
                    title: Text(l.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 13)),
                    leading: Icon(
                      switch (l.type) {
                        'image' => Icons.image_outlined,
                        'cutout' => Icons.content_cut,
                        'text' => Icons.text_fields,
                        'gradient' => Icons.gradient,
                        'badge' => Icons.local_offer_outlined,
                        _ => Icons.crop_square,
                      },
                      size: 17,
                      color: l.id == _selectedId
                          ? VydraColors.accent2
                          : VydraColors.inkWhite,
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        IconButton(
                          tooltip: 'Edit layer',
                          iconSize: 18,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                              minWidth: 36, minHeight: 36),
                          icon: const Icon(Icons.tune),
                          onPressed: () => setState(() {
                            _selectedId = l.id;
                            _panel = 'edit';
                          }),
                        ),
                        IconButton(
                          tooltip: l.hidden
                              ? 'Show layer'
                              : 'Hide layer',
                          iconSize: 18,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                              minWidth: 36, minHeight: 36),
                          icon: Icon(l.hidden
                              ? Icons.visibility_off_outlined
                              : Icons.visibility_outlined),
                          onPressed: () => _mutate(
                              () => l.hidden = !l.hidden),
                        ),
                        IconButton(
                          tooltip: l.locked
                              ? 'Unlock layer'
                              : 'Lock layer',
                          iconSize: 18,
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints(
                              minWidth: 36, minHeight: 36),
                          icon: Icon(l.locked
                              ? Icons.lock_outline
                              : Icons.lock_open_outlined),
                          onPressed: () => _mutate(
                              () => l.locked = !l.locked),
                        ),
                      ],
                    ),
                    onTap: () =>
                        setState(() => _selectedId = l.id),
                  ),
              ],
            ),
    );
  }

  Widget _bottomArea() {
    return switch (_panel) {
      'templates' => _templatesPanel(),
      'canvas' => _canvasPanel(),
      'layers' => _layersPanel(),
      'edit' => _editPanel(),
      _ => _toolRow(),
    };
  }

  Widget _topBar() {
    return Container(
      decoration: const BoxDecoration(
          gradient: VydraColors.panelGradient),
      child: SafeArea(
        bottom: false,
        child: SizedBox(
          height: 56,
          child: Row(
            children: <Widget>[
              IconButton(
                tooltip: 'Back',
                icon: const Icon(Icons.arrow_back),
                onPressed: () => Navigator.maybePop(context),
              ),
              IconButton(
                tooltip: 'Undo',
                icon: const Icon(Icons.undo),
                onPressed: _undo.isEmpty ? null : _doUndo,
              ),
              IconButton(
                tooltip: 'Redo',
                icon: const Icon(Icons.redo),
                onPressed: _redo.isEmpty ? null : _doRedo,
              ),
              Expanded(
                child: Text(widget.project.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontSize: 13,
                        color: VydraColors.textSecondary)),
              ),
              Padding(
                padding: const EdgeInsets.only(right: 10),
                child: InkWell(
                  onTap: _exporting ? null : _export,
                  borderRadius: BorderRadius.circular(999),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 9),
                    decoration: BoxDecoration(
                      gradient: VydraColors.primaryGradient,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (_exporting)
                          const SizedBox(
                              width: 15, height: 15,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white))
                        else
                          const Icon(Icons.ios_share,
                              size: 16, color: Colors.white),
                        const SizedBox(width: 6),
                        Text(
                            'Export ${_doc.size.$1}×${_doc.size.$2}',
                            style: const TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                color: Colors.white)),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: DecoratedBox(
        decoration: const BoxDecoration(
            gradient: VydraColors.interfaceWash),
        child: Column(
          children: <Widget>[
            _topBar(),
            // Canvas: big, centred, fits width, ~55% of the
            // screen height; the bottom area takes the rest.
            // No outline around this whole area: _stage sizes
            // its own outline to the exact canvas aspect.
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
                child: _stage(),
              ),
            ),
            _bottomArea(),
          ],
        ),
      ),
    );
  }
}
