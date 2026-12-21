/// Cylinder Text v2 for Design Space (2026-12-15).
///
/// Python twin: tools/cylinder_text_tools.py (measured).
/// This file is the Dart render layer, NOT yet imported by
/// design_space.dart: wiring steps at the bottom. Keeping it
/// unimported means the current build cannot break; the
/// compile gate is the first Actions build after wiring.
///
/// Render path (helpers' analytic GPU warp, mesh fallback):
/// strip texture rendered once per text/font change
/// (integer repeats + solved tracking, same math as Python
/// render_strip), then Canvas.drawVertices mesh: columns at
/// cylinder angles, x = cx + R*sin(th)*D/(D-R*cos(th))
/// (perspective, D = camera distance; D=inf orthographic),
/// UV u from strip angle, vertex colours = Lambert +
/// specular + Fresnel shade (BlendMode.modulate).
/// Front and back are two painters so the occluder cutout
/// layer sits between them in the stack (sandwich).
/// Mesh chord error at 96 cols, R=440: ~0.9px (estimate);
/// fragment-shader path below is exact vs Python and is
/// the export-parity route once the .frag asset is
/// registered in pubspec (flutter > shaders).
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

class CylinderBandSpec {
  const CylinderBandSpec({
    required this.text,
    this.dy = 0,
    this.radiusScale = 1,
    this.fontScale = 1,
    this.speed = 1,
    this.direction = 1,
    this.phaseDeg = 0,
    this.color = 0xFFFFFFFF,
    this.outlineColor = 0xFF101014,
    this.outline = 0,
    this.backDim = 0.45,
    this.readableBack = false,
    this.perspective = 0, // camera distance / R, 0 = inf
    this.lightAngleDeg = -35,
    this.specular = 0.3,
    this.rim = 0.2,
    this.ambient = 0.62,
  });

  final String text;
  final double dy, radiusScale, fontScale, speed, phaseDeg;
  final int direction;
  final int color, outlineColor;
  final double outline, backDim, perspective;
  final bool readableBack;
  final double lightAngleDeg, specular, rim, ambient;

  double rotationAt(double baseDeg) =>
      phaseDeg + direction * speed * baseDeg;
}

/// Render the seamless text strip texture: width
/// round(2*pi*R), integer repeats, tracking solved exact.
Future<ui.Image> renderCylinderStrip(
  CylinderBandSpec spec,
  double radius,
  double fontSize,
) async {
  final int w = (2 * math.pi * radius).round();
  final String tile = '${spec.text}  ';
  TextPainter measure(double tracking) => TextPainter(
        text: TextSpan(
          text: tile,
          style: TextStyle(
            fontSize: fontSize,
            fontWeight: FontWeight.w800,
            letterSpacing: tracking,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
  final double tw = measure(0).width;
  int repeats = 1;
  double best = double.infinity;
  for (int n = 1; n < 25; n++) {
    final double tr = (w / n - tw) / tile.length;
    if (tr.abs() <= 0.45 * fontSize && tr.abs() < best) {
      best = tr.abs();
      repeats = n;
    }
  }
  final double tileW = w / repeats;
  final double tracking = (tileW - tw) / tile.length;
  final TextPainter tp = TextPainter(
    text: TextSpan(
      text: tile,
      style: TextStyle(
        fontSize: fontSize,
        fontWeight: FontWeight.w800,
        letterSpacing: tracking,
        color: Color(spec.color),
      ),
    ),
    textDirection: TextDirection.ltr,
  )..layout();
  final double h = tp.height + spec.outline * 2 + 8;
  final ui.PictureRecorder rec = ui.PictureRecorder();
  final Canvas canvas = Canvas(rec);
  for (int r = 0; r < repeats; r++) {
    tp.paint(canvas, Offset(r * tileW, spec.outline + 4));
  }
  final ui.Picture pic = rec.endRecording();
  return pic.toImage(w, h.ceil());
}

/// One side (front or back) of one band as a textured mesh.
class CylinderSidePainter extends CustomPainter {
  const CylinderSidePainter({
    required this.strip,
    required this.spec,
    required this.center,
    required this.radius,
    required this.rotationDeg,
    required this.back,
    this.columns = 96,
  });

  final ui.Image strip;
  final CylinderBandSpec spec;
  final Offset center;
  final double radius;
  final double rotationDeg;
  final bool back;
  final int columns;

  @override
  void paint(Canvas canvas, Size size) {
    final double rot = rotationDeg * math.pi / 180;
    final double d = spec.perspective > 1.05
        ? spec.perspective * radius
        : double.infinity;
    final double light = spec.lightAngleDeg * math.pi / 180;
    final List<Offset> pos = <Offset>[];
    final List<Offset> uv = <Offset>[];
    final List<Color> cols = <Color>[];
    final List<int> idx = <int>[];
    final double halfH = strip.height / 2;
    for (int i = 0; i <= columns; i++) {
      // screen angle across the visible disc
      final double a = -math.pi / 2 + math.pi * i / columns;
      final double thF = a; // front root (ortho approx of
      // the analytic perspective root; shader path exact)
      final double th = back
          ? (spec.readableBack ? math.pi + thF : math.pi - thF)
          : thF;
      final double thPoint = back && !spec.readableBack
          ? math.pi - thF
          : (back ? math.pi - thF : thF);
      final double z = radius * math.cos(thPoint);
      final double scale =
          d.isInfinite ? 1.0 : d / (d - z);
      final double x =
          center.dx + radius * math.sin(thPoint) * scale;
      final double u = ((th - rot) % (2 * math.pi)) /
          (2 * math.pi) *
          strip.width;
      final double lam =
          math.max(0.0, math.cos(thPoint - light));
      double shade = spec.ambient +
          (1 - spec.ambient) * lam +
          spec.rim * math.pow(1 - math.cos(thPoint).abs(), 2);
      final double specPow = spec.specular *
          math.pow(
              math.max(0.0, math.cos(thPoint - light / 2)), 24);
      shade = (shade + specPow) * (back ? spec.backDim : 1);
      final int g = (shade.clamp(0.0, 1.4) / 1.4 * 255).round();
      final Color vc = Color.fromARGB(255, g, g, g);
      pos.add(Offset(x, center.dy + spec.dy - halfH * scale));
      pos.add(Offset(x, center.dy + spec.dy + halfH * scale));
      uv.add(Offset(u, 0));
      uv.add(Offset(u, strip.height.toDouble()));
      cols.add(vc);
      cols.add(vc);
      if (i < columns) {
        final int b = i * 2;
        idx.addAll(<int>[b, b + 1, b + 2, b + 1, b + 3, b + 2]);
      }
    }
    final ui.Vertices verts = ui.Vertices(
      ui.VertexMode.triangles,
      pos,
      textureCoordinates: uv,
      colors: cols,
      indices: idx,
    );
    final Paint paint = Paint()
      ..shader = ImageShader(
        strip,
        TileMode.repeated,
        TileMode.clamp,
        Matrix4.identity().storage,
      );
    canvas.drawVertices(verts, BlendMode.modulate, paint);
  }

  @override
  bool shouldRepaint(CylinderSidePainter old) =>
      old.rotationDeg != rotationDeg ||
      old.strip != strip ||
      old.back != back ||
      old.center != center ||
      old.radius != radius;
}

/// Exact fragment-shader route (register as
/// shaders/cylinder_text.frag in pubspec, load with
/// FragmentProgram.fromAsset). Inverse ray-cylinder both
/// roots + Lambert/specular/Fresnel; Python twin is the
/// reference, target GPU diff <= 2/255 (unverified until
/// wired on device).
const String kCylinderFragmentShader = r'''
#version 460 core
#include <flutter/runtime_effect.glsl>
precision highp float;
uniform vec2 uSize;
uniform vec2 uCenter;
uniform float uRadius;
uniform float uRotation;   // radians
uniform float uBack;       // 0 front, 1 back
uniform float uReadable;   // 0 mirror, 1 readable back
uniform float uPersp;      // camera distance / R, 0 = inf
uniform float uLight;      // radians
uniform float uAmbient;
uniform float uBackDim;
uniform float uSpecular;
uniform float uRim;
uniform sampler2D uStrip;
out vec4 fragColor;
void main() {
  vec2 p = FlutterFragCoord().xy;
  float dx = p.x - uCenter.x;
  float R = uRadius;
  float thF;
  float scaleF = 1.0;
  float scaleB = 1.0;
  float thB;
  if (uPersp > 1.05) {
    float D = uPersp * R;
    float arg = clamp(dx * D / (R * sqrt(D * D + dx * dx)),
                      -1.0, 1.0);
    float phi = atan(dx, D);
    thF = asin(arg) - phi;
    thB = 3.14159265 - asin(arg) - phi;
    scaleF = D / (D - R * cos(thF));
    scaleB = D / (D - R * cos(thB));
    if (abs(dx) > R * D / sqrt(D * D - R * R)) discard;
  } else {
    if (abs(dx) > R) discard;
    thF = asin(clamp(dx / R, -1.0, 1.0));
    thB = 3.14159265 - thF;
  }
  float th = uBack > 0.5
      ? (uReadable > 0.5 ? 3.14159265 + thF : thB)
      : thF;
  float thPoint = uBack > 0.5 ? thB : thF;
  float scale = uBack > 0.5 ? scaleB : scaleF;
  vec2 stripSize = vec2(textureSize(uStrip, 0));
  float u = mod(th - uRotation, 6.2831853) / 6.2831853;
  float v = 0.5 + (p.y - uCenter.y) / scale / stripSize.y;
  if (v < 0.0 || v > 1.0) discard;
  vec4 tex = texture(uStrip, vec2(u, v));
  float lam = max(0.0, cos(thPoint - uLight));
  float shade = uAmbient + (1.0 - uAmbient) * lam
      + uRim * pow(1.0 - abs(cos(thPoint)), 2.0);
  shade += uSpecular *
      pow(max(0.0, cos(thPoint - uLight * 0.5)), 24.0);
  if (uBack > 0.5) shade *= uBackDim;
  float fade = smoothstep(0.0, 0.10, cos(thF));
  fragColor = vec4(tex.rgb * shade, tex.a * fade);
}
''';

/// WIRING PLAN (design_space.dart, ~4-6h with parity):
/// 1. DesignLayer type 'cylinder_text' + JSON keys cylRot,
///    cylBands (list of band specs), cylOccluder (layer id),
///    cylReadable, cylPersp. (Fields added 2026-12-15.)
/// 2. Stage stack: for a cylinder layer emit back painters
///    (bands radius-desc) below the occluder cutout z and
///    front painters above it, sharing selection/gestures.
/// 3. Controls: rotation slider + animate (sine_loop
///    easing), band add/remove, counter-rotate toggle,
///    readable-back toggle with contrast guard, perspective
///    + light sliders, presets flat/readable/triple.
/// 4. Export: same painters in RepaintBoundary (preview =
///    export); rotating MP4 via frame sequence export.
/// 5. Parity vs Python grid; shader route if mesh chord
///    error visible at export size.
