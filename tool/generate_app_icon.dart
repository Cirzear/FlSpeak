import 'dart:io';
import 'dart:math' as math;

/// Generates layered pure-flat SVG sources for Apple Icon Composer
/// (macOS 26 / iOS 26 Liquid Glass `.icon`) plus a preview composite SVG.
///
/// Usage:
///   dart run tool/generate_app_icon.dart
///   dart run tool/generate_app_icon.dart --out=assets/icon
///   dart run tool/generate_app_icon.dart --color=#C44D78
///   dart run tool/generate_app_icon.dart --preferences=lib/core/preferences.dart
Future<void> main(List<String> args) async {
  var outputDir = 'assets/icon';
  var preferencesPath = 'lib/core/preferences.dart';
  String? colorOverride;

  for (final arg in args) {
    if (arg == '-h' || arg == '--help') {
      _printUsage();
      return;
    } else if (arg.startsWith('--out=')) {
      outputDir = arg.substring('--out='.length);
    } else if (arg.startsWith('--color=')) {
      colorOverride = arg.substring('--color='.length);
    } else if (arg.startsWith('--preferences=')) {
      preferencesPath = arg.substring('--preferences='.length);
    } else {
      stderr.writeln('Unknown argument: $arg');
      _printUsage();
      exitCode = 64;
      return;
    }
  }

  final String accentHex;
  final String colorSource;
  if (colorOverride != null) {
    accentHex = _normalizeHex(colorOverride);
    colorSource = 'CLI --color override';
  } else {
    accentHex = _readDefaultPrimaryColor(preferencesPath);
    colorSource = '$preferencesPath (defaultPrimaryColor)';
  }

  final geometry = _IconGeometry.fromSpec(_iconSpec);
  _validateGeometry(geometry);

  final layersDir = Directory('$outputDir${Platform.pathSeparator}layers');
  if (!layersDir.existsSync()) {
    layersDir.createSync(recursive: true);
  }

  final backSvg = _renderBackPillSvg(geometry, accentHex);
  final frontSvg = _renderFrontGlassSvg(geometry);
  final waveSvg = _renderWaveBarsSvg(geometry);
  final previewSvg = _renderPreviewCompositeSvg(geometry, accentHex);

  final layerOutputs = <String, String>{
    '01_back_pill.svg': backSvg,
    '02_front_glass.svg': frontSvg,
    '03_wave_bars.svg': waveSvg,
  };

  for (final entry in layerOutputs.entries) {
    _validateLayerSvg(entry.key, entry.value, geometry.spec.canvasSize);
    final file = File('${layersDir.path}${Platform.pathSeparator}${entry.key}');
    file.writeAsStringSync(entry.value);
  }

  final previewFile = File(
    '$outputDir${Platform.pathSeparator}preview_composite.svg',
  );
  previewFile.writeAsStringSync(previewSvg);

  final size = geometry.spec.canvasSize;
  stdout.writeln('Generated FlSpeak icon layers in "$outputDir":');
  stdout.writeln('  accent color: $accentHex (from $colorSource)');
  stdout.writeln(
    '  union bounds: ${geometry.unionWidth.toStringAsFixed(0)} x '
    '${geometry.unionHeight.toStringAsFixed(0)} '
    '(${(geometry.unionWidth / size * 100).toStringAsFixed(1)}% x '
    '${(geometry.unionHeight / size * 100).toStringAsFixed(1)}%), '
    'center (${geometry.unionCenterX.toStringAsFixed(1)}, '
    '${geometry.unionCenterY.toStringAsFixed(1)})',
  );
  stdout.writeln('  back pill:    ${geometry.back.describe()} fill=$accentHex');
  stdout.writeln('  front glass:  ${geometry.front.describe()} fill=#FFFFFF');
  stdout.writeln(
    '  overlap area: ${(geometry.overlapRatioBack * 100).toStringAsFixed(1)}% of back, '
    '${(geometry.overlapRatioFront * 100).toStringAsFixed(1)}% of front',
  );
  stdout.writeln(
    '  wave bars:    3 bars centered at '
    '(${geometry.front.centerX.toStringAsFixed(1)}, '
    '${geometry.front.centerY.toStringAsFixed(1)}), '
    'width=${geometry.spec.barWidth.toStringAsFixed(0)}, '
    'gap=${geometry.spec.barGap.toStringAsFixed(0)}, '
    'heights=${geometry.spec.sideBarHeight.toStringAsFixed(0)}/'
    '${geometry.spec.centerBarHeight.toStringAsFixed(0)}/'
    '${geometry.spec.sideBarHeight.toStringAsFixed(0)}, '
    'min clearance=${geometry.minBarClearance.toStringAsFixed(1)}px',
  );
  stdout.writeln(
    '  16x16 scale:  bar=${(geometry.spec.barWidth / 64).toStringAsFixed(2)}px, '
    'gap=${(geometry.spec.barGap / 64).toStringAsFixed(2)}px, '
    'pitch=${((geometry.spec.barWidth + geometry.spec.barGap) / 64).toStringAsFixed(2)}px',
  );
}

void _printUsage() {
  stdout.writeln('''
Usage: dart run tool/generate_app_icon.dart [options]

Options:
  --out=<dir>            Output directory (default: assets/icon)
  --color=<#RRGGBB>      Override back pill solid hex color
  --preferences=<path>   Theme preferences source (default: lib/core/preferences.dart)
  -h, --help             Show this help message
''');
}

const _IconSpec _iconSpec = _IconSpec(
  canvasSize: 1024,
  backWidth: 620,
  backHeight: 420,
  frontWidth: 596,
  frontHeight: 404,
  offsetX: 144,
  offsetY: 184,
  barWidth: 54,
  barGap: 72,
  sideBarHeight: 136,
  centerBarHeight: 236,
  previewGlassFill: '#DFCED6',
  previewGlassOpacity: 0.60,
  previewGlassStroke: '#C9B3BE',
  previewGlassStrokeWidth: 2,
);

class _IconSpec {
  const _IconSpec({
    required this.canvasSize,
    required this.backWidth,
    required this.backHeight,
    required this.frontWidth,
    required this.frontHeight,
    required this.offsetX,
    required this.offsetY,
    required this.barWidth,
    required this.barGap,
    required this.sideBarHeight,
    required this.centerBarHeight,
    required this.previewGlassFill,
    required this.previewGlassOpacity,
    required this.previewGlassStroke,
    required this.previewGlassStrokeWidth,
  });

  final double canvasSize;
  final double backWidth;
  final double backHeight;
  final double frontWidth;
  final double frontHeight;
  final double offsetX;
  final double offsetY;
  final double barWidth;
  final double barGap;
  final double sideBarHeight;
  final double centerBarHeight;
  final String previewGlassFill;
  final double previewGlassOpacity;
  final String previewGlassStroke;
  final double previewGlassStrokeWidth;
}

class _PillRect {
  const _PillRect({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
  });

  final double x;
  final double y;
  final double width;
  final double height;

  double get radius => height / 2;
  double get centerX => x + width / 2;
  double get centerY => y + height / 2;
  double get right => x + width;
  double get bottom => y + height;

  double get area => (width - 2 * radius) * height + math.pi * radius * radius;

  bool contains(double px, double py) {
    final halfStraight = width / 2 - radius;
    final dx = math.max((px - centerX).abs() - halfStraight, 0.0);
    final dy = (py - centerY).abs();
    return dx * dx + dy * dy <= radius * radius;
  }

  /// Shortest distance from a point inside the pill to its stadium boundary.
  double innerClearance(double px, double py) {
    final halfStraight = width / 2 - radius;
    final clampedX = (px - centerX).clamp(-halfStraight, halfStraight);
    final distFromSpine = math.sqrt(
      math.pow(px - (centerX + clampedX), 2) + math.pow(py - centerY, 2),
    );
    return radius - distFromSpine;
  }

  String toSvgRect(String fill) {
    return '<rect x="${_fmt(x)}" y="${_fmt(y)}" '
        'width="${_fmt(width)}" height="${_fmt(height)}" '
        'rx="${_fmt(radius)}" ry="${_fmt(radius)}" fill="$fill"/>';
  }

  String describe() {
    return 'x=${_fmt(x)} y=${_fmt(y)} w=${_fmt(width)} h=${_fmt(height)} '
        'rx=${_fmt(radius)} center=(${_fmt(centerX)}, ${_fmt(centerY)})';
  }
}

class _IconGeometry {
  const _IconGeometry({
    required this.spec,
    required this.back,
    required this.front,
    required this.bars,
    required this.unionWidth,
    required this.unionHeight,
    required this.unionCenterX,
    required this.unionCenterY,
    required this.overlapRatioBack,
    required this.overlapRatioFront,
    required this.minBarClearance,
  });

  factory _IconGeometry.fromSpec(_IconSpec spec) {
    final unionWidth = spec.offsetX + spec.backWidth / 2 + spec.frontWidth / 2;
    final unionHeight =
        spec.offsetY + spec.backHeight / 2 + spec.frontHeight / 2;
    final left = (spec.canvasSize - unionWidth) / 2;
    final top = (spec.canvasSize - unionHeight) / 2;

    final back = _PillRect(
      x: left,
      y: top,
      width: spec.backWidth,
      height: spec.backHeight,
    );
    final front = _PillRect(
      x: left + unionWidth - spec.frontWidth,
      y: top + unionHeight - spec.frontHeight,
      width: spec.frontWidth,
      height: spec.frontHeight,
    );

    final pitch = spec.barWidth + spec.barGap;
    final heights = [
      spec.sideBarHeight,
      spec.centerBarHeight,
      spec.sideBarHeight,
    ];
    final bars = <_PillRect>[];
    for (var i = 0; i < 3; i++) {
      final barCenterX = front.centerX + (i - 1) * pitch;
      final barHeight = heights[i];
      bars.add(
        _PillRect(
          x: barCenterX - spec.barWidth / 2,
          y: front.centerY - barHeight / 2,
          width: spec.barWidth,
          height: barHeight,
        ),
      );
    }

    final overlap = _estimateOverlapArea(back, front);
    final minClearance = _computeMinBarClearance(front, bars);

    final minX = math.min(back.x, front.x);
    final maxX = math.max(back.right, front.right);
    final minY = math.min(back.y, front.y);
    final maxY = math.max(back.bottom, front.bottom);

    return _IconGeometry(
      spec: spec,
      back: back,
      front: front,
      bars: bars,
      unionWidth: maxX - minX,
      unionHeight: maxY - minY,
      unionCenterX: (minX + maxX) / 2,
      unionCenterY: (minY + maxY) / 2,
      overlapRatioBack: overlap / back.area,
      overlapRatioFront: overlap / front.area,
      minBarClearance: minClearance,
    );
  }

  final _IconSpec spec;
  final _PillRect back;
  final _PillRect front;
  final List<_PillRect> bars;
  final double unionWidth;
  final double unionHeight;
  final double unionCenterX;
  final double unionCenterY;
  final double overlapRatioBack;
  final double overlapRatioFront;
  final double minBarClearance;
}

double _estimateOverlapArea(_PillRect a, _PillRect b, {double step = 1.0}) {
  final x0 = math.max(a.x, b.x);
  final x1 = math.min(a.right, b.right);
  final y0 = math.max(a.y, b.y);
  final y1 = math.min(a.bottom, b.bottom);
  if (x1 <= x0 || y1 <= y0) return 0;

  final nx = ((x1 - x0) / step).ceil();
  final ny = ((y1 - y0) / step).ceil();
  final dx = (x1 - x0) / nx;
  final dy = (y1 - y0) / ny;
  var hits = 0;

  for (var i = 0; i < nx; i++) {
    final x = x0 + (i + 0.5) * dx;
    for (var j = 0; j < ny; j++) {
      final y = y0 + (j + 0.5) * dy;
      if (a.contains(x, y) && b.contains(x, y)) {
        hits++;
      }
    }
  }
  return hits * dx * dy;
}

double _computeMinBarClearance(_PillRect pill, List<_PillRect> bars) {
  var minClearance = double.infinity;
  for (final bar in bars) {
    final r = bar.width / 2;
    // Check both semicircular cap centers and cardinal extremes against pill edge.
    final samplePoints = <(double, double)>[
      (bar.centerX, bar.y),
      (bar.centerX, bar.bottom),
      (bar.x, bar.y + r),
      (bar.right, bar.y + r),
      (bar.x, bar.bottom - r),
      (bar.right, bar.bottom - r),
    ];
    for (final (px, py) in samplePoints) {
      minClearance = math.min(minClearance, pill.innerClearance(px, py));
    }
  }
  return minClearance;
}

String _renderBackPillSvg(_IconGeometry g, String accentHex) {
  final s = _fmt(g.spec.canvasSize);
  return '''
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="$s" height="$s" viewBox="0 0 $s $s">
  ${g.back.toSvgRect(accentHex)}
</svg>
''';
}

String _renderFrontGlassSvg(_IconGeometry g) {
  final s = _fmt(g.spec.canvasSize);
  return '''
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="$s" height="$s" viewBox="0 0 $s $s">
  ${g.front.toSvgRect('#FFFFFF')}
</svg>
''';
}

String _renderWaveBarsSvg(_IconGeometry g) {
  final s = _fmt(g.spec.canvasSize);
  final barLines = g.bars
      .map((bar) {
        final r = bar.width / 2;
        return '  <rect x="${_fmt(bar.x)}" y="${_fmt(bar.y)}" '
            'width="${_fmt(bar.width)}" height="${_fmt(bar.height)}" '
            'rx="${_fmt(r)}" ry="${_fmt(r)}" fill="#FFFFFF"/>';
      })
      .join('\n');
  return '''
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="$s" height="$s" viewBox="0 0 $s $s">
$barLines
</svg>
''';
}

String _renderPreviewCompositeSvg(_IconGeometry g, String accentHex) {
  final spec = g.spec;
  final s = _fmt(spec.canvasSize);
  final barLines = g.bars
      .map((bar) {
        final r = bar.width / 2;
        return '  <rect x="${_fmt(bar.x)}" y="${_fmt(bar.y)}" '
            'width="${_fmt(bar.width)}" height="${_fmt(bar.height)}" '
            'rx="${_fmt(r)}" ry="${_fmt(r)}" fill="#FFFFFF"/>';
      })
      .join('\n');

  return '''
<?xml version="1.0" encoding="UTF-8"?>
<!-- Preview composite only. Do NOT import into Icon Composer. -->
<!-- Generated by tool/generate_app_icon.dart to verify proportions and overlap. -->
<svg xmlns="http://www.w3.org/2000/svg" width="$s" height="$s" viewBox="0 0 $s $s">
  <rect x="0" y="0" width="$s" height="$s" fill="#FFFFFF"/>
  ${g.back.toSvgRect(accentHex)}
  <rect x="${_fmt(g.front.x)}" y="${_fmt(g.front.y)}" width="${_fmt(g.front.width)}" height="${_fmt(g.front.height)}" rx="${_fmt(g.front.radius)}" ry="${_fmt(g.front.radius)}" fill="${spec.previewGlassFill}" fill-opacity="${spec.previewGlassOpacity}" stroke="${spec.previewGlassStroke}" stroke-width="${_fmt(spec.previewGlassStrokeWidth)}"/>
$barLines
</svg>
''';
}

String _readDefaultPrimaryColor(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    throw StateError('Theme preferences file not found: $path');
  }
  final source = file.readAsStringSync();
  final match = RegExp(
    r'const\s+int\s+defaultPrimaryColor\s*=\s*0x[Ff]{2}([0-9A-Fa-f]{6})\s*;',
  ).firstMatch(source);
  if (match == null) {
    throw StateError(
      'Could not find "const int defaultPrimaryColor = 0xFFRRGGBB;" in $path',
    );
  }
  return '#${match.group(1)!.toUpperCase()}';
}

String _normalizeHex(String input) {
  final trimmed = input.trim();
  final match = RegExp(r'^#?([0-9A-Fa-f]{6})$').firstMatch(trimmed);
  if (match == null) {
    throw FormatException('Invalid hex color "$input". Expected #RRGGBB.');
  }
  return '#${match.group(1)!.toUpperCase()}';
}

void _validateGeometry(_IconGeometry g) {
  final size = g.spec.canvasSize;
  final center = size / 2;
  final widthFraction = g.unionWidth / size;
  final heightFraction = g.unionHeight / size;

  if (widthFraction < 0.70 || widthFraction > 0.75) {
    throw StateError(
      'Union width fraction ${(widthFraction * 100).toStringAsFixed(1)}% '
      'is outside the 70%-75% safe zone.',
    );
  }
  if (heightFraction > 0.75) {
    throw StateError(
      'Union height fraction ${(heightFraction * 100).toStringAsFixed(1)}% '
      'exceeds the 75% safe zone.',
    );
  }
  if ((g.unionCenterX - center).abs() > 0.01 ||
      (g.unionCenterY - center).abs() > 0.01) {
    throw StateError('Union bounding box is not centered on canvas.');
  }
  if (g.overlapRatioBack < 0.35 ||
      g.overlapRatioBack > 0.45 ||
      g.overlapRatioFront < 0.35 ||
      g.overlapRatioFront > 0.45) {
    throw StateError(
      'Overlap ratio (back=${(g.overlapRatioBack * 100).toStringAsFixed(1)}%, '
      'front=${(g.overlapRatioFront * 100).toStringAsFixed(1)}%) '
      'is outside 35%-45%.',
    );
  }
  if (g.minBarClearance <= 0) {
    throw StateError('Wave bars extend outside the front glass pill.');
  }
}

void _validateLayerSvg(String filename, String svg, double canvasSize) {
  final s = _fmt(canvasSize);
  final expectedSize = 'width="$s" height="$s" viewBox="0 0 $s $s"';
  if (!svg.contains(expectedSize)) {
    throw StateError('$filename does not declare $expectedSize.');
  }

  const forbiddenTokens = [
    '<filter',
    '<mask',
    '<clipPath',
    '<linearGradient',
    '<radialGradient',
    '<pattern',
    '<text',
    '<image',
    '<style',
    '<fe',
    'stroke=',
    'filter=',
    'opacity=',
    'fill-opacity=',
    'stroke-opacity=',
    'box-shadow',
    'backdrop-filter',
  ];
  for (final token in forbiddenTokens) {
    if (svg.contains(token)) {
      throw StateError('$filename contains forbidden SVG feature: $token');
    }
  }

  final bgRect = RegExp('x="0"\\s+y="0"\\s+width="$s"\\s+height="$s"');
  if (bgRect.hasMatch(svg)) {
    throw StateError('$filename contains a full-canvas background rect.');
  }
}

String _fmt(double value) {
  final rounded = value.roundToDouble();
  if ((value - rounded).abs() < 1e-9) {
    return rounded.toInt().toString();
  }
  return value.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}
