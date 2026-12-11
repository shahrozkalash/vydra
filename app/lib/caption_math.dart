/// Manual Captions maths (+96) — the Dart twin of
/// tools/caption_tools.py's cue rules, for the video editor's
/// Captions panel. Pure functions only: a caption cue in the
/// app is a TextItem with isCaption set (project.dart), and
/// everything here works on plain values so the Python proof
/// fixture (clip_test_results/captions_proof.md) can mirror it
/// exactly.
///
/// Rules carried over from the engine:
///  * wrap at 42 characters per line, at most 2 lines a card;
///    text that needs more lines becomes consecutive CARDS
///    sharing the cue's window in proportion to their length
///    (the engine's _wrap_lines + card split — no word is ever
///    dropped). One deviation: the engine REFUSES a single
///    word longer than 42 chars; the app hard-splits it, so a
///    pasted URL still captions instead of erroring.
///  * overlapping cues: sorted by start, the earlier cue's end
///    is trimmed to the next cue's start (the engine's
///    _fix_overlaps). One deviation: where the engine refuses
///    an unresolvable overlap (trim would empty the earlier
///    cue), the app drops that earlier cue and counts it, so
///    an imported .srt with a duplicated start still loads.
///  * SRT timestamps HH:MM:SS,mmm; VTT HH:MM:SS.mmm (MM:SS.mmm
///    also parses, as in the engine).
///
/// Style presets map the engine's ASS styles onto the text
/// system: the ASS font size is a fraction of frame height
/// (classic 4.8%, bold_center 6.8%, minimal 3.6%, karaoke
/// 5.4%) and the app's text size 1.0 renders at 7% of frame
/// height, so size = ASS fraction / 0.07. Colours are the ASS
/// primary colours (karaoke's &H0000E5FF is BGR for #FFE500).
/// The background pill is the app's reading of the ASS back
/// colour: a translucent black box behind the words, drawn in
/// the stage preview and baked into the export's text bitmap.
/// Karaoke without word timings shows the whole cue in the
/// highlight colour — manual cues carry no per-word timings,
/// so there is no moving highlight to render.

/// One caption style preset, in text-system values.
class CaptionStyleSpec {
  const CaptionStyleSpec({
    required this.id,
    required this.label,
    required this.colorArgb,
    required this.bold,
    required this.size,
    required this.bgArgb,
  });

  /// Engine style id: classic / bold_center / minimal / karaoke.
  final String id;
  final String label;

  /// Text colour, ARGB.
  final int colorArgb;
  final bool bold;

  /// TextItem.size multiplier (1.0 = 7% of frame height).
  final double size;

  /// Background pill colour, ARGB (translucent black).
  final int bgArgb;
}

/// The four presets, in panel order.
const List<CaptionStyleSpec> kCaptionStyles = <CaptionStyleSpec>[
  CaptionStyleSpec(
    id: 'classic',
    label: 'Classic',
    colorArgb: 0xFFFFFFFF,
    bold: false,
    size: 0.69,
    bgArgb: 0xB3000000,
  ),
  CaptionStyleSpec(
    id: 'bold_center',
    label: 'Bold Centre',
    colorArgb: 0xFFFFFFFF,
    bold: true,
    size: 0.97,
    bgArgb: 0xCC000000,
  ),
  CaptionStyleSpec(
    id: 'minimal',
    label: 'Minimal',
    colorArgb: 0xFFF2F2F2,
    bold: false,
    size: 0.51,
    bgArgb: 0x66000000,
  ),
  CaptionStyleSpec(
    id: 'karaoke',
    label: 'Karaoke',
    colorArgb: 0xFFFFE500,
    bold: true,
    size: 0.77,
    bgArgb: 0xB3000000,
  ),
];

/// The preset for [id]; unknown/null reads as Classic.
CaptionStyleSpec captionStyleById(String? id) {
  for (final CaptionStyleSpec s in kCaptionStyles) {
    if (s.id == id) return s;
  }
  return kCaptionStyles.first;
}

/// The three caption positions (engine: bottom/top/centre).
const List<String> kCaptionPositions = <String>[
  'bottom',
  'top',
  'centre',
];

/// The cue centre's y (frame fraction) for a position: bottom
/// sits in the lower safe area (the engine's 5.5%-of-height
/// margin plus half a two-line card), top mirrors it, centre
/// is the frame middle. x is always 0.5 for a fresh cue.
double captionYForPosition(String position) => switch (position) {
      'top' => 0.13,
      'centre' => 0.5,
      _ => 0.87,
    };

/// Normalises a position word ('center' -> 'centre', unknown
/// -> 'bottom'), like the engine's _norm_position.
String captionNormPosition(String? position) {
  final String p = (position ?? '').trim().toLowerCase();
  if (p == 'center') return 'centre';
  return kCaptionPositions.contains(p) ? p : 'bottom';
}

/// Wraps [text] into lines of at most [maxChars] characters
/// without splitting words (a word longer than the limit is
/// hard-split — see the header). Whitespace, including any
/// existing line breaks, collapses first. Greedy wrap, with
/// the engine's balanced two-line re-split when greedy needs
/// a third line but a balanced pair fits.
List<String> wrapCaptionLines(String text, {int maxChars = 42}) {
  final List<String> words = <String>[];
  for (final String w in text.split(RegExp(r'\s+'))) {
    if (w.isEmpty) continue;
    if (w.length <= maxChars) {
      words.add(w);
    } else {
      for (int i = 0; i < w.length; i += maxChars) {
        final int end =
            i + maxChars > w.length ? w.length : i + maxChars;
        words.add(w.substring(i, end));
      }
    }
  }
  if (words.isEmpty) return const <String>[];
  final List<String> lines = <String>[];
  List<String> cur = <String>[];
  int curLen = 0;
  for (final String w in words) {
    final int addLen = curLen == 0 ? w.length : w.length + 1;
    if (curLen + addLen <= maxChars) {
      cur.add(w);
      curLen += addLen;
    } else {
      lines.add(cur.join(' '));
      cur = <String>[w];
      curLen = w.length;
    }
  }
  if (cur.isNotEmpty) lines.add(cur.join(' '));
  if (lines.length > 2) {
    List<String>? best;
    int bestDiff = 1 << 30;
    for (int k = 1; k < words.length; k++) {
      final String l1 = words.sublist(0, k).join(' ');
      final String l2 = words.sublist(k).join(' ');
      if (l1.length <= maxChars && l2.length <= maxChars) {
        final int diff = (l1.length - l2.length).abs();
        if (diff < bestDiff) {
          bestDiff = diff;
          best = <String>[l1, l2];
        }
      }
    }
    if (best != null) return best;
  }
  return lines;
}

/// [text] as caption cards: each card is at most two wrapped
/// lines joined by '\n'. A short cue is one card.
List<String> captionCards(String text, {int maxChars = 42}) {
  final List<String> lines = wrapCaptionLines(text, maxChars: maxChars);
  return <String>[
    for (int i = 0; i < lines.length; i += 2)
      lines
          .sublist(i, i + 2 > lines.length ? lines.length : i + 2)
          .join('\n'),
  ];
}

/// One caption cue as plain values (the panel turns these into
/// TextItems; SRT import/export speaks in these).
typedef CaptionCue = ({int startMs, int endMs, String text});

/// Splits [text] into cards and shares the [startMs, endMs)
/// window across them in proportion to card length, the
/// engine's card timing. One card keeps the whole window.
List<CaptionCue> splitCaptionWindow(
  String text,
  int startMs,
  int endMs,
) {
  final List<String> cards = captionCards(text);
  if (cards.isEmpty) return const <CaptionCue>[];
  if (cards.length == 1) {
    return <CaptionCue>[
      (startMs: startMs, endMs: endMs, text: cards.first),
    ];
  }
  final int totalChars =
      cards.fold<int>(0, (int a, String c) => a + c.length);
  final int span = endMs - startMs;
  final List<CaptionCue> out = <CaptionCue>[];
  int t = startMs;
  for (int i = 0; i < cards.length; i++) {
    final int cardEnd = i == cards.length - 1
        ? endMs
        : t + (span * cards[i].length / totalChars).round();
    // Keep every card at least 1ms and inside the window, even
    // when the window is shorter than the card count.
    final int end = cardEnd.clamp(t + 1, endMs).toInt();
    out.add((startMs: t, endMs: end, text: cards[i]));
    t = end;
    if (t >= endMs && i < cards.length - 1) {
      // No time left for the remaining cards: fold their text
      // into this last shown card rather than dropping words.
      final String rest = cards.sublist(i + 1).join(' ');
      out[out.length - 1] = (
        startMs: out.last.startMs,
        endMs: endMs,
        text: '${out.last.text} $rest',
      );
      break;
    }
  }
  return out;
}

/// The overlap fix as an index plan over bare time spans, so
/// callers holding richer objects (the panel's TextItems)
/// keep each cue's identity and styling: returns the kept
/// spans in start order as (source index, final endMs), plus
/// trimmed/dropped counts. A span with end <= start drops; a
/// trim that would empty the earlier span drops it instead.
({List<({int index, int endMs})> kept, int trimmed, int dropped})
    captionOverlapPlan(List<({int startMs, int endMs})> spans) {
  final List<int> order = List<int>.generate(spans.length, (int i) => i)
    ..sort((int i, int j) {
      final int byStart = spans[i].startMs.compareTo(spans[j].startMs);
      return byStart != 0
          ? byStart
          : spans[i].endMs.compareTo(spans[j].endMs);
    });
  final List<({int index, int startMs, int endMs})> kept =
      <({int index, int startMs, int endMs})>[];
  int trimmed = 0;
  int dropped = 0;
  for (final int i in order) {
    final ({int startMs, int endMs}) span = spans[i];
    if (span.endMs <= span.startMs) {
      dropped++;
      continue;
    }
    while (kept.isNotEmpty && kept.last.endMs > span.startMs) {
      final ({int index, int startMs, int endMs}) prev = kept.last;
      if (span.startMs <= prev.startMs) {
        kept.removeLast();
        dropped++;
      } else {
        kept[kept.length - 1] = (
          index: prev.index,
          startMs: prev.startMs,
          endMs: span.startMs,
        );
        trimmed++;
        break;
      }
    }
    kept.add((index: i, startMs: span.startMs, endMs: span.endMs));
  }
  return (
    kept: <({int index, int endMs})>[
      for (final ({int index, int startMs, int endMs}) k in kept)
        (index: k.index, endMs: k.endMs),
    ],
    trimmed: trimmed,
    dropped: dropped,
  );
}

/// Sorts [cues] by start and trims overlaps (earlier end ->
/// next start). Returns the fixed cues plus how many were
/// trimmed and how many dropped (a trim that would empty a
/// cue drops it; a cue with end <= start or empty text drops
/// too).
({List<CaptionCue> cues, int trimmed, int dropped})
    fixCaptionOverlaps(List<CaptionCue> cues) {
  final List<CaptionCue> usable = <CaptionCue>[
    for (final CaptionCue c in cues)
      if (c.text.trim().isNotEmpty) c,
  ];
  final int emptyDropped = cues.length - usable.length;
  final ({List<({int index, int endMs})> kept, int trimmed, int dropped})
      plan = captionOverlapPlan(<({int startMs, int endMs})>[
    for (final CaptionCue c in usable)
      (startMs: c.startMs, endMs: c.endMs),
  ]);
  return (
    cues: <CaptionCue>[
      for (final ({int index, int endMs}) k in plan.kept)
        (
          startMs: usable[k.index].startMs,
          endMs: k.endMs,
          text: usable[k.index].text,
        ),
    ],
    trimmed: plan.trimmed,
    dropped: plan.dropped + emptyDropped,
  );
}

/// HH:MM:SS,mmm — the SRT timestamp.
String formatSrtTime(int ms) {
  final int total = ms < 0 ? 0 : ms;
  final int h = total ~/ 3600000;
  final int m = (total % 3600000) ~/ 60000;
  final int s = (total % 60000) ~/ 1000;
  final int milli = total % 1000;
  String two(int v) => v.toString().padLeft(2, '0');
  return '${two(h)}:${two(m)}:${two(s)},'
      '${milli.toString().padLeft(3, '0')}';
}

/// The cues as an .srt document: sorted, overlap-fixed,
/// numbered from 1, each cue's wrapped lines as stored.
String buildSrt(List<CaptionCue> cues) {
  final List<CaptionCue> fixed = fixCaptionOverlaps(cues).cues;
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < fixed.length; i++) {
    if (i > 0) b.write('\n');
    b.write('${i + 1}\n');
    b.write('${formatSrtTime(fixed[i].startMs)} --> '
        '${formatSrtTime(fixed[i].endMs)}\n');
    b.write('${fixed[i].text.trim()}\n');
  }
  return b.toString();
}

/// Parses one subtitle timestamp (HH:MM:SS,mmm / HH:MM:SS.mmm
/// / MM:SS.mmm) to milliseconds; null when unparseable.
int? parseSubtitleTimestamp(String raw) {
  final String s = raw.trim().replaceAll(',', '.');
  final List<String> parts = s.split(':');
  try {
    if (parts.length == 3) {
      final int h = int.parse(parts[0]);
      final int m = int.parse(parts[1]);
      final double sec = double.parse(parts[2]);
      return ((h * 3600 + m * 60 + sec) * 1000).round();
    }
    if (parts.length == 2) {
      final int m = int.parse(parts[0]);
      final double sec = double.parse(parts[1]);
      return ((m * 60 + sec) * 1000).round();
    }
  } catch (_) {
    return null;
  }
  return null;
}

/// Parses an .srt or .vtt document (detected by the WEBVTT
/// header) into cues, the engine's tolerant reader: NOTE /
/// STYLE / REGION blocks skipped, markup tags stripped, cue
/// lines joined with a space (wrapping happens when the cues
/// land as TextItems). Unparseable blocks are counted in
/// [skipped], never fatal.
({List<CaptionCue> cues, int skipped}) parseSubtitles(String content) {
  String text = content.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  if (text.startsWith('\uFEFF')) text = text.substring(1);
  final List<String> lines = text.split('\n');
  final bool isVtt =
      lines.isNotEmpty && lines.first.trim().startsWith('WEBVTT');
  final List<List<String>> blocks = <List<String>>[];
  List<String> cur = <String>[];
  for (int i = isVtt ? 1 : 0; i < lines.length; i++) {
    if (lines[i].trim().isEmpty) {
      if (cur.isNotEmpty) {
        blocks.add(cur);
        cur = <String>[];
      }
    } else {
      cur.add(lines[i]);
    }
  }
  if (cur.isNotEmpty) blocks.add(cur);

  final RegExp timeRe =
      RegExp(r'^\s*([0-9:,.]+)\s*-->\s*([0-9:,.]+)');
  final RegExp tagRe = RegExp(r'<[^>]+>|\{[^}]*\}');
  final List<CaptionCue> cues = <CaptionCue>[];
  int skipped = 0;
  for (final List<String> blk in blocks) {
    final String first = blk.first.trim();
    if (isVtt &&
        (first.startsWith('NOTE') ||
            first.startsWith('STYLE') ||
            first.startsWith('REGION'))) {
      continue;
    }
    int timeIdx = -1;
    if (blk.first.contains('-->')) {
      timeIdx = 0;
    } else if (blk.length >= 2 && blk[1].contains('-->')) {
      timeIdx = 1;
    }
    if (timeIdx < 0) {
      skipped++;
      continue;
    }
    final RegExpMatch? m = timeRe.firstMatch(blk[timeIdx]);
    final int? start =
        m == null ? null : parseSubtitleTimestamp(m.group(1)!);
    final int? end =
        m == null ? null : parseSubtitleTimestamp(m.group(2)!);
    if (start == null || end == null || end <= start) {
      skipped++;
      continue;
    }
    final String cueText = blk
        .sublist(timeIdx + 1)
        .map((String l) => l.replaceAll(tagRe, '').trim())
        .where((String l) => l.isNotEmpty)
        .join(' ')
        .trim();
    if (cueText.isEmpty) {
      skipped++;
      continue;
    }
    cues.add((startMs: start, endMs: end, text: cueText));
  }
  return (cues: cues, skipped: skipped);
}
