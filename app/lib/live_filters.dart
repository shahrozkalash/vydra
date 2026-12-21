/// Vydra live-call style filters — inside the EXISTING Filters tool
/// (71 tools is enough, no new tile). WhatsApp-inspired behaviour,
/// own matrices/shapes, no copied assets.
///
/// Colour filters are 4x5 matrices for ColorFilter.matrix, applied
/// live to camera preview / photo / video frame identically.
/// Spatial effects (beauty, BG blur/replace, stickers, warp) are
/// parameter specs; rendering uses existing Finder mask + warp_math
/// where available, classical fallback otherwise (see
/// tools/live_filters.py, the measured reference implementation).
library;

enum LiveEffectKind { colour, beauty, bgBlur, bgReplace, sticker, warp }

class LiveFilter {
  const LiveFilter(this.name, this.kind, {this.matrix, this.vignette = 0,
      this.grain = 0, this.param = ''});
  final String name;
  final LiveEffectKind kind;
  final List<double>? matrix; // 20 values, ColorFilter.matrix layout
  final double vignette; // 0..1
  final double grain; // sigma
  final String param; // sticker/warp id
}

List<double> _m(List<List<double>> r) => <double>[
      ...r[0], 0, ...r[1], 0, ...r[2], 0, 0, 0, 0, 1, 0,
    ];

const List<double> _luma = <double>[0.2126, 0.7152, 0.0722];

final List<LiveFilter> liveFilters = <LiveFilter>[
  LiveFilter('Original', LiveEffectKind.colour,
      matrix: _m([[1,0,0,0],[0,1,0,0],[0,0,1,0]])),
  LiveFilter('Black & White', LiveEffectKind.colour, vignette: 0.25,
      matrix: _m([[..._luma,0],[..._luma,0],[..._luma,0]])),
  LiveFilter('Noir', LiveEffectKind.colour, vignette: 0.55, grain: 6,
      matrix: _m([[0.2658,0.894,0.0903,-32],[0.2658,0.894,0.0903,-32],
                  [0.2658,0.894,0.0903,-32]])),
  LiveFilter('Vintage', LiveEffectKind.colour, vignette: 0.4, grain: 8,
      matrix: _m([[0.393,0.769,0.189,10],[0.349,0.686,0.168,5],
                  [0.272,0.534,0.131,-8]])),
  LiveFilter('Cool', LiveEffectKind.colour, vignette: 0.1,
      matrix: _m([[0.92,0,0.04,-4],[0,1.0,0.03,0],[0.02,0,1.14,8]])),
  LiveFilter('Warm', LiveEffectKind.colour, vignette: 0.1,
      matrix: _m([[1.14,0.02,0,8],[0,1.03,0,2],[0,0.02,0.86,-6]])),
  LiveFilter('Cinematic', LiveEffectKind.colour, vignette: 0.35, grain: 3,
      matrix: _m([[1.08,-0.06,-0.04,-6],[-0.03,1.05,-0.02,-2],
                  [-0.06,0.04,1.10,4]])),
  LiveFilter('Vivid', LiveEffectKind.colour, vignette: 0.05,
      matrix: _m([[1.25,-0.14,-0.11,0],[-0.11,1.25,-0.14,0],
                  [-0.14,-0.11,1.25,0]])),
  LiveFilter('Fade', LiveEffectKind.colour, vignette: 0.15, grain: 4,
      matrix: _m([[0.82,0.06,0.06,28],[0.06,0.82,0.06,28],
                  [0.06,0.06,0.82,30]])),
  const LiveFilter('Beauty', LiveEffectKind.beauty),
  const LiveFilter('BG Blur', LiveEffectKind.bgBlur),
  const LiveFilter('BG Replace', LiveEffectKind.bgReplace),
  const LiveFilter('Sunglasses', LiveEffectKind.sticker, param: 'sunglasses'),
  const LiveFilter('Crown', LiveEffectKind.sticker, param: 'crown'),
  const LiveFilter('Hearts', LiveEffectKind.sticker, param: 'hearts'),
  const LiveFilter('Big Head', LiveEffectKind.warp, param: 'bulge'),
  const LiveFilter('Pinch', LiveEffectKind.warp, param: 'pinch'),
];
