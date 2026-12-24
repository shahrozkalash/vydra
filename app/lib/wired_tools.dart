/// Wired-tools registry (2026-12-22, Sheroz: "Wire the completed
/// tool like eraser, enhancer" + "add all tools under their main
/// tool"). The 22 local-only tools + Live Filters + Copy Edit +
/// Eraser + Enhancer, each with its home family and the real
/// in-app engine it rides. No fake tiles: every entry's Apply
/// runs an existing pipeline (grade layers, photo adjustment
/// layers, text/shape/overlay creation, timeline ops, Cutout,
/// Background Eraser, Enhancer brain). Where the in-app route is
/// an approximation of the Python toolbox engine, [limit] says so
/// plainly in the panel.
library;

import 'project.dart';

enum WiredKind {
  grade, // adds a named grade layer (video) / adjustment layer (photo)
  photoGrade, // grade + skin/enhancer/recolour companion layer in photo
  text, // creates a real text item/layer styled for the tool
  shape, // creates a real shape/overlay layer
  timeline, // real timeline operation
  existing, // opens the already-wired panel (Eraser/Enhancer/Design)
  analysis, // frame-analysis driven (WB Fix / Copy Edit)
  liveFilter, // Live Filters list -> grade layer per filter
  reel, // reel pixel engine bake -> real layer (reel_tools.dart)
}

/// Strict editor scope (Sheroz 2026-12-22: "separate the
/// video tools, which doesn't work for video" — photo-only
/// tools must never show in Video and vice versa).
enum WiredScope { photo, video, both }

class WiredTool {
  const WiredTool(this.id, this.name, this.family, this.kind, this.blurb,
      this.limit, {this.recipe, this.scope = WiredScope.both});
  final String id;
  final String name;
  final String family; // Trim/Text/Overlay/Effects/Colour/Photo…
  final WiredKind kind;
  final String blurb;
  final String limit;
  final GradeSettings? recipe; // at strength 100, scaled on apply
  final WiredScope scope;
  bool inScope({required bool photoMode}) =>
      scope == WiredScope.both ||
      (photoMode && scope == WiredScope.photo) ||
      (!photoMode && scope == WiredScope.video);
}

GradeSettings scaleGrade(GradeSettings g, int strength) {
  final double s = strength.clamp(0, 100) / 100.0;
  int v(int x) => (x * s).round().clamp(-100, 100);
  int a(int x) => (x * s).round().clamp(0, 100);
  return GradeSettings(
    exposure: v(g.exposure), contrast: v(g.contrast),
    highlights: v(g.highlights), shadows: v(g.shadows),
    whites: v(g.whites), blacks: v(g.blacks),
    brilliance: v(g.brilliance), fade: v(g.fade),
    saturation: v(g.saturation), vibrance: v(g.vibrance),
    temperature: v(g.temperature), tint: v(g.tint),
    vignette: v(g.vignette), grain: a(g.grain),
    clarity: v(g.clarity), texture: v(g.texture),
    dehaze: v(g.dehaze), glow: a(g.glow), defringe: a(g.defringe),
    vignetteMidpoint: g.vignetteMidpoint,
    vignetteFeather: g.vignetteFeather,
    vignetteRoundness: g.vignetteRoundness,
    grainSize: g.grainSize, grainRoughness: g.grainRoughness,
    polish: a(g.polish), nrLuminance: a(g.nrLuminance),
    nrColor: a(g.nrColor), nrDetail: g.nrDetail,
    sharpen: a(g.sharpen),
    sharpenRadius: g.sharpenRadius, sharpenDetail: g.sharpenDetail,
    sharpenMasking: g.sharpenMasking,
    caRed: v(g.caRed), caBlue: v(g.caBlue),
    perspectiveH: v(g.perspectiveH), perspectiveV: v(g.perspectiveV),
    hsl: <int>[for (final int x in g.hsl) v(x)],
    curves: <int>[for (final int x in g.curves) v(x)],
    wheels: <double>[for (final double x in g.wheels) x * s],
  );
}

const List<WiredTool> kWiredTools = <WiredTool>[
  // Colour family
  WiredTool('wb_fix', 'White Balance Fix', 'Colour', WiredKind.analysis,
      'Reads this frame and neutralises its colour cast.',
      'Grey-world from frame means; or tap WB eyedropper in Colour and pick a grey/white spot.'),
  WiredTool('studio_preset', 'Studio Preset', 'Colour', WiredKind.grade,
      'Clean studio light: lifted shadows, soft contrast, polish.',
      'Grade-layer recipe of studio_preset_tools.py.',
      recipe: GradeSettings(exposure: 8, contrast: 12, shadows: 28,
          highlights: -18, whites: 10, vibrance: 14, clarity: 10,
          polish: 45, sharpen: 25)),
  WiredTool('halftone', 'Halftone', 'Colour', WiredKind.grade,
      'Print-dot look: mono punch, coarse grain, hard contrast.',
      'Dot screen itself is toolbox-only; in-app is the print grade + grain.',
      recipe: GradeSettings(contrast: 42, saturation: -55, fade: 12,
          grain: 70, grainSize: 80, grainRoughness: 85, texture: 35)),
  WiredTool('flare', 'Flare', 'Colour', WiredKind.grade,
      'Warm lens flare glow with lifted blacks.',
      'Glow-pass recipe; shaped flare streaks stay in the toolbox.',
      recipe: GradeSettings(exposure: 6, blacks: 22, temperature: 26,
          glow: 65, fade: 14, highlights: 12)),
  WiredTool('live_filters', 'Live Filters', 'Colour', WiredKind.liveFilter,
      'WhatsApp-style live filters: B&W, Noir, Beauty, BG Blur…',
      'Colour filters are exact grade layers; Beauty/BG/stickers open their real panels.'),
  WiredTool('copy_edit', 'Copy Edit', 'Colour', WiredKind.analysis,
      'Pick a reference picture — copy its light and colour here.',
      'Matches exposure/contrast/cast from frame statistics.'),
  WiredTool('enhancer', 'Enhancer', 'Colour', WiredKind.existing,
      'Own enhancer brain: detail + clarity, never softer.',
      'Photo: brain layer. Video: sharpen/clarity grade layer.'),
  // Effects family — Dehaze FIRST so it is the first chip
  // Sheroz sees under Effects (2026-12-22: "couldn't find
  // dehaz tool"). Real dark-channel grade, both editors.
  WiredTool('dehaze', 'Dehaze', 'Effects', WiredKind.grade,
      'Clear haze and fog; negative strength adds haze back.',
      'Dark-channel dehaze grade layer; fine slider in Adjust > Effects.',
      recipe: GradeSettings(dehaze: 70, clarity: 10)),
  // Overlay / Effects family
  WiredTool('eraser', 'Eraser', 'Overlay', WiredKind.existing,
      'Remove the background / erase a subject.',
      'Photo: Background Eraser. Video: Cutout panel.'),
  WiredTool('blend_key', 'Blend Key', 'Overlay', WiredKind.grade,
      'Screen-blend keying grade for black-background assets.',
      'Levels recipe; per-asset alpha extraction stays in the toolbox.',
      recipe: GradeSettings(blacks: -38, contrast: 26, saturation: 12)),
  WiredTool('light_strip', 'Light Strip', 'Overlay', WiredKind.grade,
      'Bright exposure strip across the frame.',
      'Full-frame exposure + glow; lasso strip shape stays in the toolbox.',
      recipe: GradeSettings(exposure: 34, highlights: 20, glow: 40,
          temperature: 10)),
  WiredTool('fill', 'Fill', 'Overlay', WiredKind.existing,
      'Fill / remove an object area.',
      'Opens Mask Blur region fill; temporal inpaint stays in the toolbox.'),
  WiredTool('mask_edge', 'Mask Edge Refine', 'Overlay', WiredKind.grade,
      'Tighten cutout edges: contrast + decontamination grade.',
      'Edge grade only; alpha shrink/feather stays in the toolbox.',
      recipe: GradeSettings(contrast: 16, clarity: 22, saturation: -8,
          sharpen: 30)),
  WiredTool('white_edge', 'White Edge Remover', 'Overlay', WiredKind.grade,
      'Kill the white halo around cutouts.',
      'Halo-suppression grade; alpha minimum stays in the toolbox.',
      recipe: GradeSettings(highlights: -30, whites: -22, contrast: 10,
          saturation: 8)),
  // Text / Design family
  WiredTool('cylinder_text', 'Cylinder Text', 'Text', WiredKind.text,
      'Big curved-look title text behind the subject style.',
      'Creates styled text; true cylinder wrap stays in the toolbox.'),
  WiredTool('vanishing_text', 'Vanishing Point Text', 'Text', WiredKind.text,
      'Text laid on the ground plane, perspective style.',
      'Creates styled text; plane homography stays in the toolbox.'),
  WiredTool('highlight', 'Highlight + Magnifier', 'Text', WiredKind.shape,
      'Outline highlight box over the subject.',
      'Creates a highlight shape; mask outline stays in the toolbox.'),
  WiredTool('poster', 'Poster Maker', 'Text', WiredKind.text,
      'Poster title + subtitle over your picture.',
      'Creates poster text layers; auto layout stays in Design Space.'),
  WiredTool('design_space', 'Design Space', 'Text', WiredKind.existing,
      'Posters, thumbnails and design templates.',
      'Opens Design Space.'),
  // Photo Adjust family
  WiredTool('dark_circles', 'Dark Circles', 'Photo Adjust', WiredKind.photoGrade,
      'Lift under-eye shadows, keep skin detail.',
      'Shadow-lift + polish layer; eye-located mask stays in the toolbox.',
      scope: WiredScope.photo, recipe: GradeSettings(shadows: 38, brilliance: 18, polish: 40,
          nrColor: 25)),
  WiredTool('face_fix', 'Face Fix', 'Photo Adjust', WiredKind.photoGrade,
      'Even face light and skin tone.',
      'Polish + skin layer; symmetry warp stays in the toolbox.',
      scope: WiredScope.photo, recipe: GradeSettings(brilliance: 16, shadows: 20, polish: 55,
          clarity: -8)),
  WiredTool('hair_masking', 'Hair Masking', 'Photo Adjust', WiredKind.photoGrade,
      'Hair detail and shine.',
      'Texture/sharpen layer; hair alpha mask stays in the toolbox.',
      scope: WiredScope.photo, recipe: GradeSettings(texture: 42, clarity: 24, sharpen: 35,
          vibrance: 10)),
  WiredTool('lip_color', 'Lip Color', 'Photo Adjust', WiredKind.photoGrade,
      'Richer lip colour.',
      'Red-band HSL layer; lip-located mask stays in the toolbox.',
      scope: WiredScope.photo, recipe: GradeSettings(saturation: 10, vibrance: 18,
          hsl: <int>[0, 55, -6, 0, 30, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
  WiredTool('portrait_retouch', 'Portrait Retouch', 'Photo Adjust',
      WiredKind.photoGrade,
      'Studio portrait: face light, clean background, detail finish.',
      'Grade + skin + enhancer layers; subject alpha stays in the toolbox.',
      scope: WiredScope.photo, recipe: GradeSettings(exposure: 6, shadows: 24, highlights: -14,
          vibrance: 12, polish: 50, clarity: 12, sharpen: 28,
          vignette: 24)),
  // Reel tools 2026-12-22 (exact reel defaults, pixel bake)
  WiredTool('slit_golden', 'Slit Golden Light', 'Effects', WiredKind.reel,
      'Jagged golden light slit, dark outside, orange glow.',
      'Bakes current frame as a layer; strip auto-placed, sliders tune it.'),
  WiredTool('aura_sunset', 'Aura Sunset', 'Effects', WiredKind.reel,
      'Red sun disc + aura behind subject, sunset colour wash.',
      'Subject zone protected; Finder cutout alpha is the upgrade.'),
  WiredTool('karaoke_glow', 'Karaoke Glow', 'Text', WiredKind.reel,
      'Words append one-by-one, chartreuse glow grows, reset.',
      'Creates timed glow text items; edit words in Text panel.', scope: WiredScope.video),
  WiredTool('passport_straighten', 'Head Straighten', 'Photo Passport',
      WiredKind.reel,
      'Passport: cutout, forehead-pin straighten, violet #5F44D6.',
      'Tilt slider bakes a layer; subject ellipse here, real cutout in toolbox.', scope: WiredScope.photo),
  WiredTool('dual_lighting', 'Dual Lighting', 'Photo Effects',
      WiredKind.reel,
      'B&W portrait, red #ff0000 gradient left, blue #0903fc right, Lighter Color.',
      'Reel exact: Linear 0/180, Scale 100, both fills 100% grouped; bakes a layer.', scope: WiredScope.photo),
  WiredTool('faded_brighten', 'Faded Photo Brighten', 'Photo Colour',
      WiredKind.reel,
      'Duplicate, lifted RGB Curves, Hue/Sat Master S+33.',
      'Reel exact: curve steep above diagonal, endpoints fixed; bakes a layer.', scope: WiredScope.photo),
  // Trim family
  WiredTool('clean_cut', 'Clean Cut', 'Trim', WiredKind.timeline,
      'Split at the playhead on a clean frame boundary.',
      'Splits the selected clip at the playhead.', scope: WiredScope.video),
  WiredTool('multicam', 'Multicam', 'Trim', WiredKind.timeline,
      'Stack angles: duplicate the clip to an overlay track.',
      'Angle stack for manual sync; auto-sync stays in the toolbox.', scope: WiredScope.video),
  WiredTool('nested', 'Nested Sequences', 'Trim', WiredKind.timeline,
      'Group the timeline into a nested sequence clip.',
      'Duplicates timeline as overlay group; true nesting is roadmap.', scope: WiredScope.video),
];

WiredTool? wiredToolById(String? id) {
  for (final WiredTool t in kWiredTools) {
    if (t.id == id) return t;
  }
  return null;
}

/// Live filter name -> grade layer (colour filters exact-ish;
/// spatial ones handled by opening their real panels).
GradeSettings? liveFilterGrade(String name) => switch (name) {
      'Original' => const GradeSettings(),
      'Black & White' => const GradeSettings(saturation: -100, vignette: 25),
      'Noir' => const GradeSettings(
          saturation: -100, contrast: 38, blacks: -24, vignette: 55, grain: 30),
      'Vintage' => const GradeSettings(
          temperature: 24, fade: 26, saturation: -22, vignette: 40, grain: 40),
      'Cool' => const GradeSettings(temperature: -30, tint: -6, vignette: 10),
      'Warm' => const GradeSettings(temperature: 32, vignette: 10),
      'Cinematic' => const GradeSettings(
          contrast: 20, saturation: -12, temperature: -8, vignette: 35, grain: 15),
      'Vivid' => const GradeSettings(saturation: 42, vibrance: 24, vignette: 5),
      'Fade' => const GradeSettings(fade: 38, saturation: -18, vignette: 15, grain: 20),
      'Beauty' => const GradeSettings(polish: 60, clarity: -14, brilliance: 12),
      _ => null, // BG Blur/Replace, stickers, warp -> real panels
    };

/// Lightroom-style grouping (Sheroz 2026-12-22: tools easy to
/// find, group related like Lightroom panels/tabs). Every wired
/// tool sits in exactly one group; the panel shows these as
/// underline tabs, related tools one tap away.
const List<String> kWiredGroups = <String>[
  'Light', 'Color', 'Effects', 'Detail', 'Portrait', 'Mask', 'Text',
  'Timeline',
];

const Map<String, String> kWiredGroupOf = <String, String>{
  'wb_fix': 'Light', 'studio_preset': 'Light', 'light_strip': 'Light',
  'copy_edit': 'Color', 'live_filters': 'Color', 'halftone': 'Color',
  'lip_color': 'Portrait',
  'dehaze': 'Effects',
  'flare': 'Effects', 'blend_key': 'Effects', 'highlight': 'Effects',
  'enhancer': 'Detail', 'hair_masking': 'Detail',
  'dark_circles': 'Portrait', 'face_fix': 'Portrait',
  'portrait_retouch': 'Portrait', 'passport_straighten': 'Portrait',
  'eraser': 'Mask', 'fill': 'Mask', 'mask_edge': 'Mask',
  'white_edge': 'Mask',
  'cylinder_text': 'Text', 'vanishing_text': 'Text', 'poster': 'Text',
  'design_space': 'Text', 'karaoke_glow': 'Text',
  'slit_golden': 'Light', 'aura_sunset': 'Effects',
  'dual_lighting': 'Effects', 'faded_brighten': 'Color',
  'clean_cut': 'Timeline', 'multicam': 'Timeline', 'nested': 'Timeline',
};

List<WiredTool> wiredToolsFor({required bool photoMode}) => <WiredTool>[
      for (final WiredTool t in kWiredTools)
        if (t.inScope(photoMode: photoMode)) t,
    ];

/// Groups that actually have tools in this editor — Photo
/// never sees Timeline, Video never sees Portrait.
List<String> wiredGroupsFor({required bool photoMode}) => <String>[
      for (final String g in kWiredGroups)
        if (wiredToolsInGroup(g, photoMode: photoMode).isNotEmpty) g,
    ];

List<WiredTool> wiredToolsInGroup(String group,
        {required bool photoMode}) =>
    <WiredTool>[
      for (final WiredTool t in kWiredTools)
        if (kWiredGroupOf[t.id] == group &&
            t.inScope(photoMode: photoMode))
          t,
    ];

/// Tool search (Sheroz 2026-12-22: families clear, find a
/// tool fast). Matches name, family group and blurb;
/// common spellings alias to the real tool.
List<WiredTool> wiredSearch(String query, {required bool photoMode}) {
  String q = query.trim().toLowerCase();
  if (q.isEmpty) return const <WiredTool>[];
  const Map<String, String> alias = <String, String>{
    'dehaz': 'dehaze', 'haze': 'dehaze', 'fog': 'dehaze',
    'lip': 'lip color', 'bg': 'eraser', 'background': 'eraser',
  };
  q = alias[q] ?? q;
  return <WiredTool>[
    for (final WiredTool t in kWiredTools)
      if (t.inScope(photoMode: photoMode) &&
          ('${t.name} ${kWiredGroupOf[t.id]} ${t.blurb}'
              .toLowerCase()
              .contains(q)))
        t,
  ];
}
