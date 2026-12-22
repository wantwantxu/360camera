import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../core/utils/angle_utils.dart';

/// True inverse-rectilinear spherical projection stitcher with smooth
/// cosine-weighted accumulation blending and bilinear source sampling.
class StitchProjector {
  StitchProjector({
    this.width = 2048,
    this.height = 1024,
  }) {
    reset();
  }

  final int width;
  final int height;
  late img.Image buffer;
  late Float32List _accumR;
  late Float32List _accumG;
  late Float32List _accumB;
  late Float32List _accumW;

  void reset() {
    buffer = img.Image(width: width, height: height, numChannels: 4);
    final total = width * height;
    _accumR = Float32List(total);
    _accumG = Float32List(total);
    _accumB = Float32List(total);
    _accumW = Float32List(total);
    for (var y = 0; y < height; y++) {
      final t = y / math.max(height - 1, 1);
      final r = (10 + (26 - 10) * (1 - (t - 0.5).abs() * 2)).round().clamp(0, 40);
      final g = (14 + (28 - 14) * (1 - (t - 0.5).abs() * 2)).round().clamp(0, 42);
      final b = (22 + (36 - 22) * (1 - (t - 0.5).abs() * 2)).round().clamp(0, 48);
      for (var x = 0; x < width; x++) {
        buffer.setPixelRgba(x, y, r, g, b, 255);
      }
    }
  }

  /// Projects a perspective camera frame onto the equirectangular sphere
  /// centered at ([yawDeg], [pitchDeg]) with optional [rollDeg].
  ///
  /// Uses the same convention as the viewer shader:
  /// - `yaw = 0°` -> `u = 0` seam, `yaw = 180°` -> `u = 0.5` center.
  /// - `pitch = +90°` -> `v = 0` zenith, `pitch = -90°` -> `v = 1` nadir.
  void projectFrame(
    img.Image source, {
    required double yawDeg,
    required double pitchDeg,
    double rollDeg = 0,
    double verticalFovDeg = 62.0,
  }) {
    if (source.width <= 1 || source.height <= 1) return;

    final aspect = source.width / source.height;
    final halfV = math.tan(degToRad(verticalFovDeg.clamp(25.0, 110.0)) * 0.5);
    final halfH = halfV * aspect;

    final yawRad = degToRad(yawDeg);
    final pitchRad = degToRad(pitchDeg);
    final rollRad = degToRad(rollDeg);

    final cy = math.cos(yawRad);
    final sy = math.sin(yawRad);
    final cp = math.cos(pitchRad);
    final sp = math.sin(pitchRad);
    final cr = math.cos(rollRad);
    final sr = math.sin(rollRad);

    // Camera center unit direction in world space (for tight bounding box & cone cull).
    final centerZ = cp * cy;
    final centerX = cp * sy;
    final centerY = sp;
    final maxHalfDiag = math.atan(math.sqrt(halfH * halfH + halfV * halfV));
    final minCos = math.cos(maxHalfDiag + 0.04);

    // Tight vertical row range on the equirectangular buffer.
    final vCenter = 0.5 - pitchDeg / 180.0;
    final vRadius = (radToDeg(maxHalfDiag) / 180.0) + 0.02;
    final yStart = ((vCenter - vRadius) * height).floor().clamp(0, height - 1);
    final yEnd = ((vCenter + vRadius) * height).ceil().clamp(0, height - 1);

    final srcW = source.width;
    final srcH = source.height;
    final invW = 1.0 / width;
    final invH = 1.0 / height;

    for (var y = yStart; y <= yEnd; y++) {
      final v = (y + 0.5) * invH;
      final phi = (0.5 - v) * math.pi;
      final cosPhi = math.cos(phi);
      final sinPhi = math.sin(phi);

      for (var x = 0; x < width; x++) {
        final u = (x + 0.5) * invW;
        final theta = u * 2.0 * math.pi;
        final wx = cosPhi * math.sin(theta);
        final wy = sinPhi;
        final wz = cosPhi * math.cos(theta);

        // Quick dot-product cone cull against camera optical axis.
        if (wx * centerX + wy * centerY + wz * centerZ < minCos) continue;

        // Inverse yaw (world -> yaw-aligned)
        final rx = wx * cy - wz * sy;
        final rz1 = wx * sy + wz * cy;
        final ry1 = wy;

        // Inverse pitch (yaw-aligned -> camera-aligned)
        final camY = ry1 * cp - rz1 * sp;
        final camZ = ry1 * sp + rz1 * cp;
        if (camZ <= 0.001) continue;

        // Inverse roll
        final finalX = rx * cr + camY * sr;
        final finalY = -rx * sr + camY * cr;

        // Project onto normalized image plane [-1, 1]
        final nx = (finalX / camZ) / halfH;
        final ny = -(finalY / camZ) / halfV;
        if (nx.abs() >= 1.0 || ny.abs() >= 1.0) continue;

        // Smooth raised-cosine edge feathering so seams disappear cleanly.
        final wxEdge = 1.0 - nx * nx;
        final wyEdge = 1.0 - ny * ny;
        final weight = (wxEdge * wxEdge) * (wyEdge * wyEdge);
        if (weight <= 0.0005) continue;

        // Bilinear sample from source camera frame.
        final sx = ((nx * 0.5 + 0.5) * (srcW - 1)).clamp(0.0, (srcW - 1).toDouble());
        final syF = ((ny * 0.5 + 0.5) * (srcH - 1)).clamp(0.0, (srcH - 1).toDouble());
        final x0 = sx.floor();
        final y0 = syF.floor();
        final x1 = math.min(x0 + 1, srcW - 1);
        final y1 = math.min(y0 + 1, srcH - 1);
        final tx = sx - x0;
        final ty = syF - y0;

        final p00 = source.getPixel(x0, y0);
        final p10 = source.getPixel(x1, y0);
        final p01 = source.getPixel(x0, y1);
        final p11 = source.getPixel(x1, y1);

        final rTop = p00.r + (p10.r - p00.r) * tx;
        final gTop = p00.g + (p10.g - p00.g) * tx;
        final bTop = p00.b + (p10.b - p00.b) * tx;
        final rBot = p01.r + (p11.r - p01.r) * tx;
        final gBot = p01.g + (p11.g - p01.g) * tx;
        final bBot = p01.b + (p11.b - p01.b) * tx;

        final r = rTop + (rBot - rTop) * ty;
        final g = gTop + (gBot - gTop) * ty;
        final b = bTop + (bBot - bTop) * ty;

        final idx = y * width + x;
        _accumR[idx] += r * weight;
        _accumG[idx] += g * weight;
        _accumB[idx] += b * weight;
        _accumW[idx] += weight;

        final totalW = _accumW[idx];
        buffer.setPixelRgba(
          x,
          y,
          (_accumR[idx] / totalW).round().clamp(0, 255),
          (_accumG[idx] / totalW).round().clamp(0, 255),
          (_accumB[idx] / totalW).round().clamp(0, 255),
          255,
        );
      }
    }
  }

  Uint8List encodeJpeg({int quality = 92}) =>
      Uint8List.fromList(img.encodeJpg(buffer, quality: quality));

  Uint8List encodePng() => Uint8List.fromList(img.encodePng(buffer));

  img.Image cloneBuffer() => buffer.clone();
}
