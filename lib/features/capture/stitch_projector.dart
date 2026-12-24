import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../core/constants.dart';
import '../../core/utils/angle_utils.dart';

/// Orientation-driven equirectangular stitcher for multi-frame panoramas.
///
/// Every camera frame is warped onto the sphere from the measured device
/// attitude (yaw / pitch / roll) through a pinhole → equirectangular mapping
/// and resampled with bilinear filtering. To hide the imperfections of real
/// hand-held capture the projector then:
///
/// 1. **Calibrates the camera FOV** from the still's aspect ratio and the
///    configured diagonal FOV (phone main cameras are ~80° diagonal).
/// 2. **Refines the pose photometrically**: a coarse-to-fine ZNCC search over
///    yaw / pitch / roll against the pixels already on the canvas absorbs
///    gyroscope drift. An optional second yaw candidate (gyro-predicted
///    heading) is scored too and the better one seeds the search.
/// 3. **Matches exposure** with a per-channel least-squares gain + offset fit
///    on the overlap (Brown & Lowe style), so auto-exposure steps between
///    frames do not show up as bright/dark bands.
/// 4. **Composites with an adaptive seam**: flat overlap (low colour
///    disagreement) is smoothly averaged, textured overlap keeps the sharper
///    frame (narrow transition), which prevents double edges from residual
///    attitude error.
/// 5. **Fills uncovered pixels** (polar caps, missed directions) with a
///    smooth diffusion from neighbouring coverage instead of leaving black
///    holes.
///
/// The implementation works on raw typed arrays (no per-pixel `image`
/// object access), so a full 4096×2048 panorama from 24–26 frames stitches in
/// a few seconds on a phone and well under a second on a desktop CPU.
/// When true the pose refinement prints its search trace (diagnostics).
bool stitchDebugRefine = false;

/// Angular low-pass window used by the exposure fit (diagnostics / tuning).
double stitchExpoWindowDeg = 0.9;

class StitchProjector {
  StitchProjector({
    this.width = PanoConstants.stitchWidth4k,
    this.height = PanoConstants.stitchHeight4k,
  }) {
    _initTables();
    reset();
  }

  final int width;
  final int height;

  late Uint8List _rgba;
  late Float32List _weights;
  late Float32List _sinLon;
  late Float32List _cosLon;
  double? _referenceLuma;
  bool _hasCoverage = false;
  Float32List _lumaScratchA = Float32List(0);
  Float32List _lumaScratchB = Float32List(0);
  final List<_FrameRef> _frameRefs = [];

  /// Number of frames projected since the last [reset].
  int frameCount = 0;

  /// Diagnostics for the most recently projected frame.
  double debugLastYawDeltaDeg = 0;
  double debugLastPitchDeltaDeg = 0;
  double debugLastRollDeltaDeg = 0;
  double debugLastGain = 1;
  double debugLastOffset = 0;
  double debugLastCorr = 0;
  double debugLastVerticalFovDeg = 0;

  /// Fraction of pixels that were covered by at least one frame.
  double get coverageRatio {
    var covered = 0;
    final total = width * height;
    for (var i = 0; i < total; i++) {
      if (_weights[i] > 0) covered++;
    }
    return covered / total;
  }

  void _initTables() {
    _sinLon = Float32List(width);
    _cosLon = Float32List(width);
    for (var x = 0; x < width; x++) {
      final lon = (x + 0.5) / width * math.pi * 2;
      _sinLon[x] = math.sin(lon);
      _cosLon[x] = math.cos(lon);
    }
  }

  void reset() {
    _rgba = Uint8List(width * height * 4);
    _weights = Float32List(width * height);
    // Neutral dark backdrop used only for pixels that never get coverage.
    for (var y = 0; y < height; y++) {
      final t = y / math.max(height - 1, 1);
      final lift = 1 - (t - 0.5).abs() * 2;
      final r = (12 + 14 * lift).round().clamp(0, 255);
      final g = (16 + 14 * lift).round().clamp(0, 255);
      final b = (24 + 16 * lift).round().clamp(0, 255);
      var i = y * width * 4;
      for (var x = 0; x < width; x++) {
        _rgba[i] = r;
        _rgba[i + 1] = g;
        _rgba[i + 2] = b;
        _rgba[i + 3] = 255;
        i += 4;
      }
    }
    _referenceLuma = null;
    _hasCoverage = false;
    _frameRefs.clear();
    frameCount = 0;
    debugLastYawDeltaDeg = 0;
    debugLastPitchDeltaDeg = 0;
    debugLastRollDeltaDeg = 0;
    debugLastGain = 1;
    debugLastOffset = 0;
    debugLastCorr = 0;
  }

  // ---------------------------------------------------------------------------
  // Public API
  // ---------------------------------------------------------------------------

  img.Image get buffer => _toImage();

  set buffer(img.Image image) {
    final resized = image.width == width && image.height == height
        ? image
        : img.copyResize(
            image,
            width: width,
            height: height,
            interpolation: img.Interpolation.cubic,
          );
    _rgba = Uint8List.fromList(resized.getBytes(order: img.ChannelOrder.rgba));
    _weights = Float32List(width * height);
    for (var i = 0; i < _weights.length; i++) {
      _weights[i] = 1;
    }
    _referenceLuma = null;
    _hasCoverage = true;
    _frameRefs.clear();
    frameCount = 1;
  }

  /// Projects a decoded image (EXIF orientation is baked in).
  void projectFrame(
    img.Image source, {
    required double yawDeg,
    required double pitchDeg,
    double rollDeg = 0,
    double? altYawDeg,
    double? diagonalFovDeg,
    double? verticalFovDeg,
  }) {
    final oriented = img.bakeOrientation(source);
    projectRgba(
      rgba: oriented.getBytes(order: img.ChannelOrder.rgba),
      imageWidth: oriented.width,
      imageHeight: oriented.height,
      yawDeg: yawDeg,
      pitchDeg: pitchDeg,
      rollDeg: rollDeg,
      altYawDeg: altYawDeg,
      diagonalFovDeg: diagonalFovDeg,
      verticalFovDeg: verticalFovDeg,
    );
  }

  /// Projects raw RGBA pixels (already orientation-normalised).
  ///
  /// [altYawDeg] is an optional independent yaw estimate for the same frame
  /// (the gyroscope-predicted heading). Both candidate poses are scored on the
  /// overlap; the one with the higher correlation seeds the refinement.
  void projectRgba({
    required Uint8List rgba,
    required int imageWidth,
    required int imageHeight,
    required double yawDeg,
    required double pitchDeg,
    double rollDeg = 0,
    double? altYawDeg,
    double? diagonalFovDeg,
    double? verticalFovDeg,
  }) {
    if (imageWidth < 8 ||
        imageHeight < 8 ||
        rgba.length < imageWidth * imageHeight * 4) {
      return;
    }
    debugLastYawDeltaDeg = 0;
    debugLastPitchDeltaDeg = 0;
    debugLastRollDeltaDeg = 0;
    debugLastGain = 1;
    debugLastOffset = 0;
    debugLastCorr = 0;

    final tan = _tansFor(imageWidth, imageHeight, diagonalFovDeg, verticalFovDeg);
    final tanH = tan.$1;
    final tanV = tan.$2;
    debugLastVerticalFovDeg = radToDeg(2 * math.atan(tanV));

    // A global mean-brightness ratio is NOT a valid exposure correction (two
    // frames looking at different parts of a room have different means), so
    // the fallback is the identity transform until the overlap proves
    // otherwise.
    final fallbackGain = _frameGain(rgba, imageWidth, imageHeight);
    final base = _geometryFor(yawDeg, pitchDeg, rollDeg, tanH, tanV);
    if (base.bw < 4 || base.bh < 4) return;

    var fix = _OrientationFix(
      gainR: fallbackGain,
      gainG: fallbackGain,
      gainB: fallbackGain,
    );
    if (_hasCoverage) {
      fix = _refineOrientation(
        base: base,
        yawDeg: yawDeg,
        pitchDeg: pitchDeg,
        rollDeg: rollDeg,
        tanH: tanH,
        tanV: tanV,
        rgba: rgba,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        fallbackGain: fallbackGain,
        altYawDeg: altYawDeg,
      );
    }
    debugLastYawDeltaDeg = fix.dYawDeg;
    debugLastPitchDeltaDeg = fix.dPitchDeg;
    debugLastRollDeltaDeg = fix.dRollDeg;
    debugLastGain = (fix.gainR + fix.gainG + fix.gainB) / 3;
    debugLastOffset = (fix.offsetR + fix.offsetG + fix.offsetB) / 3;
    debugLastCorr = fix.corr;

    final geo = fix.dYawDeg == 0 && fix.dPitchDeg == 0 && fix.dRollDeg == 0
        ? base
        : _geometryFor(
            yawDeg + fix.dYawDeg,
            pitchDeg + fix.dPitchDeg,
            rollDeg + fix.dRollDeg,
            tanH,
            tanV,
          );
    if (geo.bw < 4 || geo.bh < 4) return;

    const edge = 1.06;
    final bw = geo.bw;
    final bh = geo.bh;
    final patchRgb = Uint8List(bw * bh * 3);
    final patchAlpha = Uint8List(bw * bh);

    final gR = fix.gainR;
    final gG = fix.gainG;
    final gB = fix.gainB;
    final oR = fix.offsetR;
    final oG = fix.offsetG;
    final oB = fix.offsetB;

    final fw = geo.fx, fv = geo.fy, fz = geo.fz;
    final rx = geo.r1x, ry = geo.r1y, rz = geo.r1z;
    final ux = geo.u1x, uy = geo.u1y, uz = geo.u1z;

    var valid = 0;
    for (var py = 0; py < bh; py++) {
      final lat = 90 - (geo.y0 + py + 0.5) / height * 180;
      final latR = lat * math.pi / 180;
      final sinLat = math.sin(latR);
      final cosLat = math.cos(latR);
      final rowBase = py * bw;
      for (var px = 0; px < bw; px++) {
        final cx = geo.x0 + px;
        final xi = ((cx % width) + width) % width;
        final dx = cosLat * _sinLon[xi];
        final dz = cosLat * _cosLon[xi];
        final fwd = dx * fw + sinLat * fv + dz * fz;
        if (fwd <= 0.05) continue;
        final inv = 1.0 / fwd;
        final camX = (dx * rx + sinLat * ry + dz * rz) * inv;
        final camY = (dx * ux + sinLat * uy + dz * uz) * inv;
        final u = camX / tanH;
        final v = camY / tanV;
        final au = u.abs();
        final av = v.abs();
        if (au > edge || av > edge) continue;
        final weight = _axisWeight(au) * _axisWeight(av);
        if (weight < 0.02) continue;

        // Bilinear sample from the source frame (pixel-centre convention,
        // identical to renderPerspectiveFrame).
        final uc = u.clamp(-1.0, 1.0);
        final vc = v.clamp(-1.0, 1.0);
        final fx =
            ((uc + 1) * 0.5 * imageWidth - 0.5).clamp(0.0, imageWidth - 1.0);
        final fy =
            ((1 - vc) * 0.5 * imageHeight - 0.5).clamp(0.0, imageHeight - 1.0);
        var x0 = fx.floor();
        var y0 = fy.floor();
        if (x0 < 0) x0 = 0;
        if (y0 < 0) y0 = 0;
        if (x0 > imageWidth - 1) x0 = imageWidth - 1;
        if (y0 > imageHeight - 1) y0 = imageHeight - 1;
        final x1 = x0 + 1 < imageWidth ? x0 + 1 : x0;
        final y1 = y0 + 1 < imageHeight ? y0 + 1 : y0;
        final tx = fx - x0;
        final ty = fy - y0;
        final i00 = (y0 * imageWidth + x0) * 4;
        final i10 = (y0 * imageWidth + x1) * 4;
        final i01 = (y1 * imageWidth + x0) * 4;
        final i11 = (y1 * imageWidth + x1) * 4;
        final w00 = (1 - tx) * (1 - ty);
        final w10 = tx * (1 - ty);
        final w01 = (1 - tx) * ty;
        final w11 = tx * ty;

        final r = rgba[i00] * w00 + rgba[i10] * w10 + rgba[i01] * w01 + rgba[i11] * w11;
        final g = rgba[i00 + 1] * w00 + rgba[i10 + 1] * w10 + rgba[i01 + 1] * w01 + rgba[i11 + 1] * w11;
        final b = rgba[i00 + 2] * w00 + rgba[i10 + 2] * w10 + rgba[i01 + 2] * w01 + rgba[i11 + 2] * w11;

        final pi = rowBase + px;
        final oi = pi * 3;
        patchRgb[oi] = (r * gR + oR).round().clamp(0, 255);
        patchRgb[oi + 1] = (g * gG + oG).round().clamp(0, 255);
        patchRgb[oi + 2] = (b * gB + oB).round().clamp(0, 255);
        patchAlpha[pi] = (weight * 255).round().clamp(1, 255);
        valid++;
      }
    }
    if (valid < 200) return;

    // Colour disagreement map against the mosaic (0–255, max channel delta).
    Uint8List? diffMap;
    if (_hasCoverage) {
      final diffs = Uint8List(bw * bh);
      var hasOverlap = false;
      for (var py = 0; py < bh; py++) {
        final wy = geo.y0 + py;
        if (wy < 0 || wy >= height) continue;
        final rowBase = py * bw;
        final wrow = wy * width;
        for (var px = 0; px < bw; px++) {
          if (patchAlpha[rowBase + px] == 0) continue;
          final wx = ((geo.x0 + px) % width + width) % width;
          final ci = wrow + wx;
          if (_weights[ci] <= 0) continue;
          final pi = (rowBase + px) * 3;
          final oi = ci * 4;
          final dr = (patchRgb[pi] - _rgba[oi]).abs();
          final dg = (patchRgb[pi + 1] - _rgba[oi + 1]).abs();
          final db = (patchRgb[pi + 2] - _rgba[oi + 2]).abs();
          diffs[rowBase + px] = math.max(dr, math.max(dg, db));
          hasOverlap = true;
        }
      }
      if (hasOverlap) diffMap = _blurBox5(diffs, bw, bh);
    }

    final tieBias = fix.frameVarS >= 9 ? 0.5 : 0.0;
    for (var py = 0; py < bh; py++) {
      final wy = geo.y0 + py;
      if (wy < 0 || wy >= height) continue;
      final rowBase = py * bw;
      final wrow = wy * width;
      for (var px = 0; px < bw; px++) {
        final a = patchAlpha[rowBase + px];
        if (a == 0) continue;
        final wx = ((geo.x0 + px) % width + width) % width;
        final ci = wrow + wx;
        final w = a / 255.0;
        final prevW = _weights[ci];
        final pi = (rowBase + px) * 3;
        final oi = ci * 4;
        if (prevW <= 0) {
          _rgba[oi] = patchRgb[pi];
          _rgba[oi + 1] = patchRgb[pi + 1];
          _rgba[oi + 2] = patchRgb[pi + 2];
          _rgba[oi + 3] = 255;
          _weights[ci] = w;
        } else {
          final seamT = (0.5 + tieBias + (w - prevW) / 0.12).clamp(0.0, 1.0);
          final seam = seamT * seamT * (3 - 2 * seamT);
          final smooth = w / (prevW + w);
          final diff = diffMap == null ? 255 : diffMap[rowBase + px];
          double f;
          if (diff <= 14) {
            f = smooth;
          } else if (diff >= 42) {
            f = seam;
          } else {
            final m = (42 - diff) / 28.0;
            final sm = m * m * (3 - 2 * m);
            f = seam + (smooth - seam) * sm;
          }
          final inv = 1 - f;
          _rgba[oi] = (_rgba[oi] * inv + patchRgb[pi] * f).round().clamp(0, 255);
          _rgba[oi + 1] =
              (_rgba[oi + 1] * inv + patchRgb[pi + 1] * f).round().clamp(0, 255);
          _rgba[oi + 2] =
              (_rgba[oi + 2] * inv + patchRgb[pi + 2] * f).round().clamp(0, 255);
          if (w > prevW) _weights[ci] = w;
        }
      }
    }
    _hasCoverage = true;
    _rememberFrame(
      rgba: rgba,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      gainR: gR,
      gainG: gG,
      gainB: gB,
      offR: oR,
      offG: oG,
      offB: oB,
      yawDeg: yawDeg + fix.dYawDeg,
      pitchDeg: pitchDeg + fix.dPitchDeg,
      rollDeg: rollDeg + fix.dRollDeg,
      tanH: tanH,
      tanV: tanV,
    );
    frameCount++;
  }

  /// Keeps a small, exposure-corrected copy of the projected frame so later
  /// frames can fit their exposure against a single clean partner frame
  /// instead of the blended mosaic (blending lowers contrast and would bias
  /// the fit).
  void _rememberFrame({
    required Uint8List rgba,
    required int imageWidth,
    required int imageHeight,
    required double gainR,
    required double gainG,
    required double gainB,
    required double offR,
    required double offG,
    required double offB,
    required double yawDeg,
    required double pitchDeg,
    required double rollDeg,
    required double tanH,
    required double tanV,
  }) {
    const smallW = 240;
    final smallH = math.max(8, (smallW * imageHeight / imageWidth).round());
    final smallRgba = Uint8List(smallW * smallH * 4);
    for (var y = 0; y < smallH; y++) {
      final y0 = y * imageHeight ~/ smallH;
      final y1 = math.max(y0 + 1, (y + 1) * imageHeight ~/ smallH);
      for (var x = 0; x < smallW; x++) {
        final x0 = x * imageWidth ~/ smallW;
        final x1 = math.max(x0 + 1, (x + 1) * imageWidth ~/ smallW);
        var sr = 0.0, sg = 0.0, sb = 0.0;
        var cnt = 0;
        for (var yy = y0; yy < y1; yy++) {
          final row = yy * imageWidth;
          for (var xx = x0; xx < x1; xx++) {
            final o = (row + xx) * 4;
            sr += rgba[o];
            sg += rgba[o + 1];
            sb += rgba[o + 2];
            cnt++;
          }
        }
        final inv = 1.0 / cnt;
        final o = (y * smallW + x) * 4;
        smallRgba[o] = (sr * inv * gainR + offR).round().clamp(0, 255);
        smallRgba[o + 1] = (sg * inv * gainG + offG).round().clamp(0, 255);
        smallRgba[o + 2] = (sb * inv * gainB + offB).round().clamp(0, 255);
        smallRgba[o + 3] = 255;
      }
    }
    final pxAngle = radToDeg(2 * math.atan(tanH)) / smallW;
    final radius = ((0.9 / pxAngle - 1) / 2).round().clamp(1, 6);
    final blurred = _boxBlurRgb(smallRgba, smallW, smallH, radius);
    final rgb = Uint8List(smallW * smallH * 3);
    for (var i = 0; i < rgb.length; i++) {
      rgb[i] = blurred[i].round().clamp(0, 255);
    }
    final b = _basisFor(yawDeg, pitchDeg, rollDeg);
    _frameRefs.add(_FrameRef(
      rgb: rgb,
      w: smallW,
      h: smallH,
      fx: b.fx,
      fy: b.fy,
      fz: b.fz,
      r1x: b.r1x,
      r1y: b.r1y,
      r1z: b.r1z,
      u1x: b.u1x,
      u1y: b.u1y,
      u1z: b.u1z,
      tanH: tanH,
      tanV: tanV,
    ));
    if (_frameRefs.length > 48) _frameRefs.removeAt(0);
  }

  /// Fills pixels that never received any coverage (polar caps, skipped
  /// directions) by diffusing colour from neighbouring covered pixels, then
  /// smooths the filled area so no visible ring or blotch remains.
  /// Original camera coverage is never overwritten.
  void fillHoles() {
    final total = width * height;
    final known = Uint8List(total);
    final queue = <int>[];
    for (var i = 0; i < total; i++) {
      if (_weights[i] > 0) known[i] = 1;
    }
    for (var y = 0; y < height; y++) {
      final row = y * width;
      for (var x = 0; x < width; x++) {
        final i = row + x;
        if (known[i] != 0) continue;
        final left = row + ((x - 1 + width) % width);
        final right = row + ((x + 1) % width);
        final up = y > 0 ? i - width : -1;
        final down = y < height - 1 ? i + width : -1;
        if (known[left] != 0 ||
            known[right] != 0 ||
            (up >= 0 && known[up] != 0) ||
            (down >= 0 && known[down] != 0)) {
          queue.add(i);
        }
      }
    }
    var head = 0;
    var guard = 0;
    while (head < queue.length && guard < total * 8) {
      guard++;
      final i = queue[head++];
      if (known[i] != 0) continue;
      final y = i ~/ width;
      final x = i - y * width;
      final left = y * width + ((x - 1 + width) % width);
      final right = y * width + ((x + 1) % width);
      final up = y > 0 ? i - width : -1;
      final down = y < height - 1 ? i + width : -1;
      var r = 0.0, g = 0.0, b = 0.0, wsum = 0.0;
      var holeNeighbors = 0;
      void take(int j) {
        if (j < 0) return;
        if (known[j] == 0) {
          holeNeighbors++;
          return;
        }
        final o = j * 4;
        final w = known[j] == 1 ? 1.0 : 0.35;
        r += _rgba[o] * w;
        g += _rgba[o + 1] * w;
        b += _rgba[o + 2] * w;
        wsum += w;
      }

      take(left);
      take(right);
      take(up);
      take(down);
      if (wsum > 0) {
        final o = i * 4;
        _rgba[o] = (r / wsum).round().clamp(0, 255);
        _rgba[o + 1] = (g / wsum).round().clamp(0, 255);
        _rgba[o + 2] = (b / wsum).round().clamp(0, 255);
        _rgba[o + 3] = 255;
        known[i] = 2;
        if (holeNeighbors > 0) {
          if (known[left] == 0) queue.add(left);
          if (known[right] == 0) queue.add(right);
          if (up >= 0 && known[up] == 0) queue.add(up);
          if (down >= 0 && known[down] == 0) queue.add(down);
        }
      }
    }
    final smooth = Uint8List.fromList(_rgba);
    for (var pass = 0; pass < 3; pass++) {
      final src = Uint8List.fromList(_rgba);
      for (var y = 0; y < height; y++) {
        final row = y * width;
        final upRow = y > 0 ? row - width : row;
        final downRow = y < height - 1 ? row + width : row;
        for (var x = 0; x < width; x++) {
          final i = row + x;
          if (_weights[i] > 0) continue;
          final left = row + ((x - 1 + width) % width);
          final right = row + ((x + 1) % width);
          final up = upRow + x;
          final down = downRow + x;
          for (var c = 0; c < 3; c++) {
            smooth[i * 4 + c] = ((src[left * 4 + c] +
                        src[right * 4 + c] +
                        src[up * 4 + c] +
                        src[down * 4 + c] +
                        src[i * 4 + c] * 2) /
                    6)
                .round();
          }
        }
      }
      _rgba.setAll(0, smooth);
    }
  }

  /// Raw RGBA snapshot so JPEG encoding can run on a background isolate.
  Uint8List snapshotRgba() => Uint8List.fromList(_rgba);

  Uint8List encodeJpeg({int quality = 92}) =>
      Uint8List.fromList(img.encodeJpg(_toImage(), quality: quality));

  Uint8List encodePng() => Uint8List.fromList(img.encodePng(_toImage()));

  img.Image cloneBuffer() => _toImage().clone();

  img.Image _toImage() {
    return img.Image.fromBytes(
      width: width,
      height: height,
      bytes: _rgba.buffer,
      bytesOffset: _rgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
  }

  // ---------------------------------------------------------------------------
  // FOV / geometry
  // ---------------------------------------------------------------------------

  (double, double) _tansFor(
    int imageWidth,
    int imageHeight,
    double? diagonalFovDeg,
    double? verticalFovDeg,
  ) {
    final aspect = imageWidth / imageHeight;
    if (verticalFovDeg != null && verticalFovDeg > 10 && verticalFovDeg < 140) {
      final tanV = math.tan(verticalFovDeg * math.pi / 360);
      return (tanV * aspect, tanV);
    }
    final diag = (diagonalFovDeg ?? PanoConstants.cameraDiagonalFovDeg)
        .clamp(30.0, 140.0);
    final diagonalTan = math.tan(diag * math.pi / 360);
    final hypot = math.sqrt(
      imageWidth * imageWidth + imageHeight * imageHeight,
    );
    final tanH = diagonalTan * imageWidth / hypot;
    final tanV = diagonalTan * imageHeight / hypot;
    return (tanH, tanV);
  }

  _Basis _basisFor(double yawDeg, double pitchDeg, double rollDeg) {
    final yaw = degToRad(normalizeDeg360(yawDeg));
    final pitch = degToRad(clampPitch(pitchDeg));
    final roll = degToRad(rollDeg);
    final sy = math.sin(yaw);
    final cy = math.cos(yaw);
    final sp = math.sin(pitch);
    final cp = math.cos(pitch);
    final fx = sy * cp;
    final fy = sp;
    final fz = cy * cp;
    final rx = cy;
    const ry = 0.0;
    final rz = -sy;
    final ux = -sp * sy;
    final uy = cp;
    final uz = -sp * cy;
    final cr = math.cos(roll);
    final sr = math.sin(roll);
    return _Basis(
      fx: fx,
      fy: fy,
      fz: fz,
      r1x: rx * cr - ux * sr,
      r1y: ry * cr - uy * sr,
      r1z: rz * cr - uz * sr,
      u1x: ux * cr + rx * sr,
      u1y: uy * cr + ry * sr,
      u1z: uz * cr + rz * sr,
    );
  }

  /// Projects the framing rectangle of a pose onto the canvas. The 6% margin
  /// lets polar rings avoid a full-width scan while still covering slivers.
  _PoseGeometry _geometryFor(
    double yawDeg,
    double pitchDeg,
    double rollDeg,
    double tanH,
    double tanV,
  ) {
    final b = _basisFor(yawDeg, pitchDeg, rollDeg);
    const edge = 1.06;
    var latMin = 90.0;
    var latMax = -90.0;
    var lonHalf = 0.0;
    for (final u in const [-edge, 0.0, edge]) {
      for (final v in const [-edge, 0.0, edge]) {
        var dx = b.fx + u * tanH * b.r1x + v * tanV * b.u1x;
        var dy = b.fy + u * tanH * b.r1y + v * tanV * b.u1y;
        var dz = b.fz + u * tanH * b.r1z + v * tanV * b.u1z;
        final len = math.sqrt(dx * dx + dy * dy + dz * dz);
        if (len < 1e-6) continue;
        dx /= len;
        dy /= len;
        dz /= len;
        final lat = radToDeg(math.asin(dy.clamp(-1.0, 1.0)));
        final lon = radToDeg(math.atan2(dx, dz));
        latMin = math.min(latMin, lat);
        latMax = math.max(latMax, lat);
        lonHalf = math.max(lonHalf, normalizeDeg180(lon - yawDeg).abs());
      }
    }
    latMin = (latMin - 1.5).clamp(-89.9, 89.9);
    latMax = (latMax + 1.5).clamp(-89.9, 89.9);
    lonHalf = (lonHalf + 1.5).clamp(0.0, 180.0);

    final y0 = ((90 - latMax) / 180 * height).floor().clamp(0, height - 1);
    final y1 = ((90 - latMin) / 180 * height).ceil().clamp(1, height);
    if (y1 <= y0) {
      return _PoseGeometry.fromBasis(b, y0: y0, x0: 0, bw: 0, bh: 0);
    }
    final xCenter = normalizeDeg360(yawDeg) / 360 * width;
    final halfPx = lonHalf / 360 * width;
    final x0 = (xCenter - halfPx).floor() - 1;
    final bw = (halfPx * 2).ceil() + 3;
    final bh = y1 - y0;
    return _PoseGeometry.fromBasis(b, y0: y0, x0: x0, bw: bw, bh: bh);
  }

  // ---------------------------------------------------------------------------
  // Photometric pose + exposure refinement
  // ---------------------------------------------------------------------------

  double _lumaAt(int pixelIndex) {
    final o = pixelIndex * 4;
    return _rgba[o] * 0.299 + _rgba[o + 1] * 0.587 + _rgba[o + 2] * 0.114;
  }

  _OrientationFix _refineOrientation({
    required _PoseGeometry base,
    required double yawDeg,
    required double pitchDeg,
    required double rollDeg,
    required double tanH,
    required double tanV,
    required Uint8List rgba,
    required int imageWidth,
    required int imageHeight,
    required double fallbackGain,
    double? altYawDeg,
  }) {
    const fallback = _OrientationFix(gainR: 1, gainG: 1, gainB: 1);

    // Sample rays from the base framing that already have mosaic coverage.
    // Aim for ~4500 rays so thin ring-to-ring overlaps still give a stable
    // ZNCC estimate.
    final stride =
        math.max(1, math.sqrt(base.bw * base.bh / 4500.0).floor());

    // Frame luma buffers matched to the angular blur of the mosaic luma:
    // a fine copy (~1° window) for sub-degree alignment and a heavily
    // blurred copy (~1.6° window) whose correlation basin is wide enough for
    // the 1.5° coarse grid to never step over the peak.
    final hfovDeg = radToDeg(2 * math.atan(tanH));
    final pxAngleCanvas = 360.0 / width;
    final pxAngleFrame = hfovDeg / imageWidth;
    const fineWindowDeg = 1.0;
    final fineRadius =
        ((fineWindowDeg / pxAngleFrame - 1) / 2).round().clamp(1, 16);
    final fineCanvasRadius =
        ((fineWindowDeg / pxAngleCanvas - 1) / 2).round().clamp(1, 8);
    final frameFine = _boxBlurLuma(rgba, imageWidth, imageHeight, fineRadius);
    const coarseWindowDeg = 1.6;
    final coarseRadiusFrame =
        ((coarseWindowDeg / pxAngleFrame - 1) / 2).round().clamp(2, 24);
    final coarseRadiusCanvas =
        ((coarseWindowDeg / pxAngleCanvas - 1) / 2).round().clamp(2, 14);
    final frameCoarse =
        _boxBlurLuma(rgba, imageWidth, imageHeight, coarseRadiusFrame);

    final rayX = <double>[];
    final rayY = <double>[];
    final rayZ = <double>[];
    final rayW = <double>[];
    final canvasFine = <double>[];
    final canvasCoarse = <double>[];
    void collect(_PoseGeometry geo) {
      if (geo.bw < 4 || geo.bh < 4) return;
      for (var py = 0; py < geo.bh; py += stride) {
        final cy = geo.y0 + py;
        if (cy < 0 || cy >= height) continue;
        final lat = 90 - (cy + 0.5) / height * 180;
        final latR = degToRad(lat);
        final sinLat = math.sin(latR);
        final cosLat = math.cos(latR);
        for (var px = 0; px < geo.bw; px += stride) {
          final cx = ((geo.x0 + px) % width + width) % width;
          final ci = cy * width + cx;
          if (_weights[ci] < 0.25) continue;
          rayX.add(cosLat * _sinLon[cx]);
          rayY.add(sinLat);
          rayZ.add(cosLat * _cosLon[cx]);
          // Texture weight from the mosaic gradient: smooth sky or blank
          // walls carry almost no say while edges and foliage drive the
          // alignment (crucial for the upper ring, which overlaps mostly sky).
          final xm = cx > 0 ? cx - 1 : width - 1;
          final xp = cx < width - 1 ? cx + 1 : 0;
          final ym = cy > 0 ? cy - 1 : cy;
          final yp = cy < height - 1 ? cy + 1 : cy;
          final gx = _lumaAt(cy * width + xp) - _lumaAt(cy * width + xm);
          final gy = _lumaAt(yp * width + cx) - _lumaAt(ym * width + cx);
          rayW.add(0.05 + math.sqrt(gx * gx + gy * gy));
          canvasFine.add(_blurredLumaAt(ci, fineCanvasRadius));
          canvasCoarse.add(_blurredLumaAt(ci, coarseRadiusCanvas));
        }
      }
    }

    collect(base);
    final altNorm = altYawDeg == null ? null : normalizeDeg360(altYawDeg);
    final altOffset = altNorm == null ? 0.0 : normalizeDeg180(altNorm - yawDeg);
    if (altNorm != null && altOffset.abs() > 1.5) {
      collect(_geometryFor(altNorm, pitchDeg, rollDeg, tanH, tanV));
    }
    final total = rayX.length;
    if (total < 120) return fallback;
    var weightSum = 0.0;
    for (final w in rayW) {
      weightSum += w;
    }
    final weightMean = weightSum / total;
    for (var k = 0; k < total; k++) {
      rayW[k] = rayW[k] / weightMean;
    }

    // Near the poles a pinhole frame has almost no lateral texture to lock
    // yaw / roll against (the axes become degenerate), so the measured
    // attitude is trusted as-is and only exposure is matched.
    final polar = pitchDeg.abs() > 78;

    ({double corr, int used, double varC, double varS})? evaluate(
      double yawC,
      double pitchC,
      double rollC, {
      required bool coarseMode,
    }) {
      final b = _basisFor(yawC, pitchC, rollC);
      final fx = b.fx, fy = b.fy, fz = b.fz;
      final rx = b.r1x, ry = b.r1y, rz = b.r1z;
      final ux = b.u1x, uy = b.u1y, uz = b.u1z;
      final canvas = coarseMode ? canvasCoarse : canvasFine;
      final buf = coarseMode ? frameCoarse : frameFine;
      var n = 0;
      var wSum = 0.0;
      var sumC = 0.0;
      var sumS = 0.0;
      var sumCC = 0.0;
      var sumSS = 0.0;
      var sumCS = 0.0;
      for (var k = 0; k < total; k++) {
        final dx = rayX[k];
        final dy = rayY[k];
        final dz = rayZ[k];
        final fwd = dx * fx + dy * fy + dz * fz;
        if (fwd <= 0.05) continue;
        final inv = 1.0 / fwd;
        final u = ((dx * rx + dy * ry + dz * rz) * inv) / tanH;
        final v = ((dx * ux + dy * uy + dz * uz) * inv) / tanV;
        if (u.abs() > 0.97 || v.abs() > 0.97) continue;
        final s = _sampleGrid(
          buf,
          imageWidth,
          imageHeight,
          (u + 1) * 0.5 * imageWidth - 0.5,
          (1 - v) * 0.5 * imageHeight - 0.5,
          wrapX: false,
        );
        if (s < 0) continue;
        final w = rayW[k];
        final c = canvas[k];
        n++;
        wSum += w;
        sumC += w * c;
        sumS += w * s;
        sumCC += w * c * c;
        sumSS += w * s * s;
        sumCS += w * c * s;
      }
      if (n < 100 || wSum < 1e-6) return null;
      final meanC = sumC / wSum;
      final meanS = sumS / wSum;
      final varC = sumCC / wSum - meanC * meanC;
      final varS = sumSS / wSum - meanS * meanS;
      final denom = math.sqrt(math.max(0.0, varC) * math.max(0.0, varS));
      final corr =
          denom < 1e-6 ? 0.0 : (sumCS / wSum - meanC * meanS) / denom;
      return (corr: corr, used: n, varC: varC, varS: varS);
    }

    // Evaluate the measured attitude in BOTH resolutions. Coarse and fine
    // correlations live on different scales and must never be compared with
    // each other.
    var startYaw = yawDeg;
    var zeroFine = evaluate(yawDeg, pitchDeg, rollDeg, coarseMode: false);
    var zeroCoarse = evaluate(yawDeg, pitchDeg, rollDeg, coarseMode: true);
    var zeroUsable = zeroFine != null &&
        zeroFine.varC >= 9 &&
        zeroFine.varS >= 9 &&
        zeroCoarse != null;
    if (altNorm != null && altOffset.abs() > 1.5) {
      final altFine = evaluate(altNorm, pitchDeg, rollDeg, coarseMode: false);
      final altCoarse = evaluate(altNorm, pitchDeg, rollDeg, coarseMode: true);
      final altUsable = altFine != null &&
          altFine.varC >= 9 &&
          altFine.varS >= 9 &&
          altCoarse != null;
      if (altUsable &&
          (!zeroUsable || altFine.corr > zeroFine.corr + 0.01)) {
        startYaw = altNorm;
        zeroFine = altFine;
        zeroCoarse = altCoarse;
        zeroUsable = true;
      }
    }
    if (!zeroUsable || zeroFine == null || zeroCoarse == null) {
      return fallback;
    }
    final zeroCorr = zeroFine.corr;
    final zeroVarS = zeroFine.varS;
    final zeroUsed = zeroFine.used;
    final minUsed = (zeroUsed * 0.7).ceil();
    final yawShift = normalizeDeg180(startYaw - yawDeg);

    // Prior: each degree of correction must pay a small correlation penalty,
    // so ambiguous overlap (repetitive walls) keeps the measured attitude.
    const priorPerDeg2 = 0.0002;
    double penalized(double corr, double dy, double dp, double dr) =>
        corr - priorPerDeg2 * (dy * dy + dp * dp + dr * dr);
    final zeroScore = penalized(zeroCorr, 0, 0, 0);

    if (polar) {
      final exp = _fitExposure(
        yaw: startYaw,
        pitch: pitchDeg,
        roll: rollDeg,
        tanH: tanH,
        tanV: tanV,
        rgba: rgba,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        stride: math.max(stride, 2),
        corr: zeroCorr,
      );
      return _OrientationFix(
        dYawDeg: yawShift,
        gainR: exp.gainR,
        gainG: exp.gainG,
        gainB: exp.gainB,
        offsetR: exp.offsetR,
        offsetG: exp.offsetG,
        offsetB: exp.offsetB,
        corr: zeroCorr,
        frameVarS: zeroVarS,
        used: zeroUsed,
      );
    }

    // Coarse grid over yaw × pitch × roll on the blurred pyramid. Scored
    // against the coarse zero baseline.
    var coarseBestScore = penalized(zeroCoarse.corr, 0, 0, 0);
    var coarseYaw = 0.0;
    var coarsePitch = 0.0;
    var coarseRoll = 0.0;
    for (final dr in const [-3.0, -1.5, 0.0, 1.5, 3.0]) {
      for (var dy = -9.0; dy <= 9.0; dy += 1.5) {
        for (var dp = -6.0; dp <= 6.0; dp += 1.5) {
          if (dy == 0 && dp == 0 && dr == 0) continue;
          final r = evaluate(
            startYaw + dy,
            pitchDeg + dp,
            rollDeg + dr,
            coarseMode: true,
          );
          if (r == null || r.used < minUsed || r.varS < 6) continue;
          final score = penalized(r.corr, dy, dp, dr);
          if (score > coarseBestScore + 0.0008) {
            coarseBestScore = score;
            coarseYaw = dy;
            coarsePitch = dp;
            coarseRoll = dr;
          }
        }
      }
    }


    // Fine stage at full resolution: Gauss-Newton (Lucas-Kanade style)
    // alignment on the blurred luma using frame gradients. Around thin ring
    // overlaps the correlation landscape is a narrow curved ridge (pitch and
    // roll trade off along the overlap strip) where any grid or pattern
    // search stalls; the normal equations follow the ridge directly.
    var fineYaw = 0.0;
    var finePitch = 0.0;
    var fineRoll = 0.0;
    var fineCorr = zeroCorr;
    var fineVarS = zeroVarS;
    var fineScore = zeroScore;
    final trace = stitchDebugRefine
        ? 'zero corr=${zeroCorr.toStringAsFixed(4)} coarse=($coarseYaw,$coarsePitch,$coarseRoll) '
            'coarseCorr=${coarseBestScore.toStringAsFixed(4)}'
        : null;
    {
      final fw = imageWidth;
      final fh = imageHeight;
      final gradX = Float32List(fw * fh);
      final gradY = Float32List(fw * fh);
      for (var y = 0; y < fh; y++) {
        final row = y * fw;
        for (var x = 0; x < fw; x++) {
          final l = x > 0 ? frameFine[row + x - 1] : frameFine[row + x];
          final r = x < fw - 1 ? frameFine[row + x + 1] : frameFine[row + x];
          final up = y > 0 ? frameFine[row - fw + x] : frameFine[row + x];
          final dn = y < fh - 1 ? frameFine[row + fw + x] : frameFine[row + x];
          gradX[row + x] = (r - l) * 0.5;
          gradY[row + x] = (dn - up) * 0.5;
        }
      }
      final su = Float64List(total);
      final sv = Float64List(total);
      final ss = Float64List(total);
      final sc = Float64List(total);
      final valid = Uint8List(total);
      final tmp = Float64List(2);

      bool project(_Basis b, int k, Float64List out) {
        final dx = rayX[k], dy = rayY[k], dz = rayZ[k];
        final fwd = dx * b.fx + dy * b.fy + dz * b.fz;
        if (fwd <= 0.05) return false;
        final inv = 1.0 / fwd;
        final u = ((dx * b.r1x + dy * b.r1y + dz * b.r1z) * inv) / tanH;
        final v = ((dx * b.u1x + dy * b.u1y + dz * b.u1z) * inv) / tanV;
        if (u.abs() > 0.97 || v.abs() > 0.97) return false;
        out[0] = u;
        out[1] = v;
        return true;
      }

      const epsDeg = 0.2;
      var curYaw = coarseYaw;
      var curPitch = coarsePitch;
      var curRoll = coarseRoll;
      var aborted = false;
      for (var iter = 0; iter < 8; iter++) {
        final b = _basisFor(
          startYaw + curYaw,
          pitchDeg + curPitch,
          rollDeg + curRoll,
        );
        final bx = _basisFor(
          startYaw + curYaw + epsDeg,
          pitchDeg + curPitch,
          rollDeg + curRoll,
        );
        final bp = _basisFor(
          startYaw + curYaw,
          pitchDeg + curPitch + epsDeg,
          rollDeg + curRoll,
        );
        final br = _basisFor(
          startYaw + curYaw,
          pitchDeg + curPitch,
          rollDeg + curRoll + epsDeg,
        );
        var count = 0;
        var wSum = 0.0;
        var sumS = 0.0, sumSS = 0.0, sumC = 0.0, sumCC = 0.0;
        for (var k = 0; k < total; k++) {
          valid[k] = 0;
          if (!project(b, k, tmp)) continue;
          final fx = ((tmp[0] + 1) * 0.5 * fw - 0.5).clamp(0.0, fw - 1.0);
          final fy = ((1 - tmp[1]) * 0.5 * fh - 0.5).clamp(0.0, fh - 1.0);
          final s = _sampleGrid(frameFine, fw, fh, fx, fy, wrapX: false);
          final c = canvasFine[k];
          su[k] = tmp[0];
          sv[k] = tmp[1];
          ss[k] = s;
          sc[k] = c;
          valid[k] = 1;
          count++;
          final w = rayW[k];
          wSum += w;
          sumS += w * s;
          sumSS += w * s * s;
          sumC += w * c;
          sumCC += w * c * c;
        }
        if (count < 150 || wSum < 1e-6) {
          aborted = true;
          break;
        }
        final meanS = sumS / wSum;
        final meanC = sumC / wSum;
        final varS = sumSS / wSum - meanS * meanS;
        final varC = sumCC / wSum - meanC * meanC;
        if (varS < 4 || varC < 4) {
          aborted = true;
          break;
        }
        final stdS = math.sqrt(varS);
        final stdC = math.sqrt(varC);
        final ata = Float64List(6);
        final atb = Float64List(3);
        for (var k = 0; k < total; k++) {
          if (valid[k] == 0) continue;
          final fx = ((su[k] + 1) * 0.5 * fw - 0.5).clamp(0.0, fw - 1.0);
          final fy = ((1 - sv[k]) * 0.5 * fh - 0.5).clamp(0.0, fh - 1.0);
          final gx = _sampleGrid(gradX, fw, fh, fx, fy, wrapX: false);
          final gy = _sampleGrid(gradY, fw, fh, fx, fy, wrapX: false);
          var g0 = 0.0, g1 = 0.0, g2 = 0.0;
          // Normalised (u,v) deltas → pixel deltas for the per-pixel
          // gradients: dx_px = du * 0.5 * fw, dy_px = -dv * 0.5 * fh (pixel y
          // grows downward while v grows upward).
          if (project(bx, k, tmp)) {
            g0 = (gx * (tmp[0] - su[k]) * 0.5 * fw -
                    gy * (tmp[1] - sv[k]) * 0.5 * fh) /
                epsDeg;
          }
          if (project(bp, k, tmp)) {
            g1 = (gx * (tmp[0] - su[k]) * 0.5 * fw -
                    gy * (tmp[1] - sv[k]) * 0.5 * fh) /
                epsDeg;
          }
          if (project(br, k, tmp)) {
            g2 = (gx * (tmp[0] - su[k]) * 0.5 * fw -
                    gy * (tmp[1] - sv[k]) * 0.5 * fh) /
                epsDeg;
          }
          g0 /= stdS;
          g1 /= stdS;
          g2 /= stdS;
          final r = (sc[k] - meanC) / stdC - (ss[k] - meanS) / stdS;
          final w = rayW[k];
          ata[0] += w * g0 * g0;
          ata[1] += w * g0 * g1;
          ata[2] += w * g0 * g2;
          ata[3] += w * g1 * g1;
          ata[4] += w * g1 * g2;
          ata[5] += w * g2 * g2;
          atb[0] += w * g0 * r;
          atb[1] += w * g1 * r;
          atb[2] += w * g2 * r;
        }
        // Levenberg damping keeps poorly constrained directions (along the
        // ridge) from taking large steps.
        final damp = 1e-3 * (ata[0] + ata[3] + ata[5]) / 3 + 1e-9;
        ata[0] += damp;
        ata[3] += damp;
        ata[5] += damp;
        final sol = _solve3Sym(ata, atb);
        if (sol == null) {
          aborted = true;
          break;
        }
        final dyaw = sol[0].clamp(-2.0, 2.0);
        final dpitch = sol[1].clamp(-2.0, 2.0);
        final droll = sol[2].clamp(-2.0, 2.0);
        curYaw += dyaw;
        curPitch += dpitch;
        curRoll += droll;
        if (stitchDebugRefine) {
          // ignore: avoid_print
          print('  gn$iter raw=(${sol[0].toStringAsFixed(2)},${sol[1].toStringAsFixed(2)},'
              '${sol[2].toStringAsFixed(2)}) cur=(${curYaw.toStringAsFixed(2)},'
              '${curPitch.toStringAsFixed(2)},${curRoll.toStringAsFixed(2)})');
        }
        if (dyaw.abs() < 0.01 && dpitch.abs() < 0.01 && droll.abs() < 0.01) {
          break;
        }
      }
      if (stitchDebugRefine) {
        // ignore: avoid_print
        print('${trace ?? ''} final gn=(${curYaw.toStringAsFixed(2)},'
            '${curPitch.toStringAsFixed(2)},${curRoll.toStringAsFixed(2)}) aborted=$aborted');
      }

      // Keep the best of the measured attitude, the coarse optimum and the
      // Gauss-Newton result.
      if (coarseYaw != 0 || coarsePitch != 0 || coarseRoll != 0) {
        final cc = evaluate(
          startYaw + coarseYaw,
          pitchDeg + coarsePitch,
          rollDeg + coarseRoll,
          coarseMode: false,
        );
        if (cc != null && cc.used >= minUsed && cc.varS >= 6) {
          final sc2 = penalized(cc.corr, coarseYaw, coarsePitch, coarseRoll);
          if (sc2 > fineScore) {
            fineScore = sc2;
            fineCorr = cc.corr;
            fineVarS = cc.varS;
            fineYaw = coarseYaw;
            finePitch = coarsePitch;
            fineRoll = coarseRoll;
          }
        }
      }
      if (!aborted) {
        final fin = evaluate(
          startYaw + curYaw,
          pitchDeg + curPitch,
          rollDeg + curRoll,
          coarseMode: false,
        );
        if (fin != null && fin.used >= minUsed && fin.varS >= 6) {
          final sc2 = penalized(fin.corr, curYaw, curPitch, curRoll);
          if (sc2 > fineScore) {
            fineScore = sc2;
            fineCorr = fin.corr;
            fineVarS = fin.varS;
            fineYaw = curYaw;
            finePitch = curPitch;
            fineRoll = curRoll;
          }
        }
      }
    }

    // Accept the refined pose only when it explains noticeably more of the
    // overlap than the measured attitude on the SAME full-res comparison.
    final acceptPose = fineScore > zeroScore + 0.0008 &&
        fineCorr > zeroCorr + 0.0005 &&
        (fineYaw != 0 || finePitch != 0 || fineRoll != 0);
    if (stitchDebugRefine) {
      // ignore: avoid_print
      print('${trace ?? ''} picked=(${fineYaw.toStringAsFixed(2)},'
          '${finePitch.toStringAsFixed(2)},${fineRoll.toStringAsFixed(2)}) '
          'corr=${fineCorr.toStringAsFixed(4)} zero=${zeroCorr.toStringAsFixed(4)} '
          'score=${fineScore.toStringAsFixed(4)}/${zeroScore.toStringAsFixed(4)} accept=$acceptPose');
    }
    if (!acceptPose) {
      final exp = _fitExposure(
        yaw: startYaw,
        pitch: pitchDeg,
        roll: rollDeg,
        tanH: tanH,
        tanV: tanV,
        rgba: rgba,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        stride: math.max(stride, 2),
        corr: zeroCorr,
      );
      return _OrientationFix(
        dYawDeg: yawShift,
        gainR: exp.gainR,
        gainG: exp.gainG,
        gainB: exp.gainB,
        offsetR: exp.offsetR,
        offsetG: exp.offsetG,
        offsetB: exp.offsetB,
        corr: zeroCorr,
        frameVarS: zeroVarS,
        used: zeroUsed,
      );
    }

    final exp = _fitExposure(
      yaw: startYaw + fineYaw,
      pitch: pitchDeg + finePitch,
      roll: rollDeg + fineRoll,
      tanH: tanH,
      tanV: tanV,
      rgba: rgba,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      stride: math.max(stride, 2),
      corr: fineCorr,
    );
    return _OrientationFix(
      dYawDeg: normalizeDeg180(startYaw + fineYaw - yawDeg),
      dPitchDeg: finePitch,
      dRollDeg: fineRoll,
      gainR: exp.gainR,
      gainG: exp.gainG,
      gainB: exp.gainB,
      offsetR: exp.offsetR,
      offsetG: exp.offsetG,
      offsetB: exp.offsetB,
      corr: fineCorr,
      frameVarS: fineVarS,
      used: zeroUsed,
    );
  }

  /// Fits a per-channel gain + offset mapping the frame onto the mosaic
  /// exposure level over the overlap.
  ///
  /// The fit is measured against the best-overlapping previously projected
  /// frame (a single clean capture) rather than the blended mosaic: blending
  /// and ghosting lower contrast and would bias variance-based estimation.
  /// Clipped highlights (sky at 255) are excluded, and a dead-band plus a
  /// residual improvement gate keep sub-pixel resampling noise from drifting
  /// colours.
  _ExposureFix _fitExposure({
    required double yaw,
    required double pitch,
    required double roll,
    required double tanH,
    required double tanV,
    required Uint8List rgba,
    required int imageWidth,
    required int imageHeight,
    required int stride,
    required double corr,
  }) {
    // Unreliable registration: do not touch exposure.
    if (corr < 0.75) return _ExposureFix.identity;
    final geo = _geometryFor(yaw, pitch, roll, tanH, tanV);
    if (geo.bw < 4 || geo.bh < 4) return _ExposureFix.identity;
    final b = _Basis(
      fx: geo.fx,
      fy: geo.fy,
      fz: geo.fz,
      r1x: geo.r1x,
      r1y: geo.r1y,
      r1z: geo.r1z,
      u1x: geo.u1x,
      u1y: geo.u1y,
      u1z: geo.u1z,
    );

    // Pick the stored frame whose viewing direction is closest (largest
    // overlap). Beyond ~72° centre separation the footprints no longer meet.
    _FrameRef? partner;
    var bestDot = 0.31;
    for (final f in _frameRefs) {
      final dot = b.fx * f.fx + b.fy * f.fy + b.fz * f.fz;
      if (dot > bestDot) {
        bestDot = dot;
        partner = f;
      }
    }
    if (partner == null) return _ExposureFix.identity;

    // Small matched-resolution copy of the incoming frame.
    final smallW = partner.w;
    final smallH = partner.h;
    final smallRgba = Uint8List(smallW * smallH * 4);
    for (var y = 0; y < smallH; y++) {
      final y0 = y * imageHeight ~/ smallH;
      final y1 = math.max(y0 + 1, (y + 1) * imageHeight ~/ smallH);
      for (var x = 0; x < smallW; x++) {
        final x0 = x * imageWidth ~/ smallW;
        final x1 = math.max(x0 + 1, (x + 1) * imageWidth ~/ smallW);
        var sr = 0.0, sg = 0.0, sb = 0.0;
        var cnt = 0;
        for (var yy = y0; yy < y1; yy++) {
          final row = yy * imageWidth;
          for (var xx = x0; xx < x1; xx++) {
            final o = (row + xx) * 4;
            sr += rgba[o];
            sg += rgba[o + 1];
            sb += rgba[o + 2];
            cnt++;
          }
        }
        final inv = 1.0 / cnt;
        final o = (y * smallW + x) * 4;
        smallRgba[o] = (sr * inv).round().clamp(0, 255);
        smallRgba[o + 1] = (sg * inv).round().clamp(0, 255);
        smallRgba[o + 2] = (sb * inv).round().clamp(0, 255);
        smallRgba[o + 3] = 255;
      }
    }
    final pxAngle = radToDeg(2 * math.atan(tanH)) / smallW;
    final radius = ((0.9 / pxAngle - 1) / 2).round().clamp(1, 6);
    final blurred = _boxBlurRgb(smallRgba, smallW, smallH, radius);
    final mine = Uint8List(smallW * smallH * 3);
    for (var i = 0; i < mine.length; i++) {
      mine[i] = blurred[i].round().clamp(0, 255);
    }

    final sx = Float64List(3);
    final sy = Float64List(3);
    final sxx = Float64List(3);
    final sxy = Float64List(3);
    final syy = Float64List(3);
    final nc = Int32List(3);
    final step = math.max(
      stride,
      math.max(2, math.sqrt(geo.bw * geo.bh / 5000.0).floor()),
    );
    final pfx = partner.fx, pfy = partner.fy, pfz = partner.fz;
    final prx = partner.r1x, pry = partner.r1y, prz = partner.r1z;
    final pux = partner.u1x, puy = partner.u1y, puz = partner.u1z;
    for (var py = 0; py < geo.bh; py += step) {
      final cy = geo.y0 + py;
      if (cy < 0 || cy >= height) continue;
      final lat = 90 - (cy + 0.5) / height * 180;
      final latR = degToRad(lat);
      final sinLat = math.sin(latR);
      final cosLat = math.cos(latR);
      for (var px = 0; px < geo.bw; px += step) {
        final cx = ((geo.x0 + px) % width + width) % width;
        final ci = cy * width + cx;
        if (_weights[ci] < 0.3) continue;
        final dx = cosLat * _sinLon[cx];
        final dz = cosLat * _cosLon[cx];
        final fwd = dx * b.fx + sinLat * b.fy + dz * b.fz;
        if (fwd <= 0.05) continue;
        final inv = 1.0 / fwd;
        final u1 = ((dx * b.r1x + sinLat * b.r1y + dz * b.r1z) * inv) / tanH;
        final v1 = ((dx * b.u1x + sinLat * b.u1y + dz * b.u1z) * inv) / tanV;
        if (u1.abs() > 0.93 || v1.abs() > 0.93) continue;
        final pf = dx * pfx + sinLat * pfy + dz * pfz;
        if (pf <= 0.05) continue;
        final pinv = 1.0 / pf;
        final u2 = ((dx * prx + sinLat * pry + dz * prz) * pinv) / partner.tanH;
        final v2 = ((dx * pux + sinLat * puy + dz * puz) * pinv) / partner.tanV;
        if (u2.abs() > 0.93 || v2.abs() > 0.93) continue;
        final mx = ((u1 + 1) * 0.5 * smallW - 0.5).clamp(0.0, smallW - 1.0);
        final my = ((1 - v1) * 0.5 * smallH - 0.5).clamp(0.0, smallH - 1.0);
        final px2 = ((u2 + 1) * 0.5 * smallW - 0.5).clamp(0.0, smallW - 1.0);
        final py2 = ((1 - v2) * 0.5 * smallH - 0.5).clamp(0.0, smallH - 1.0);
        for (var c = 0; c < 3; c++) {
          final s = _sampleRgbSmall(mine, smallW, smallH, c, mx, my);
          final cv = _sampleRgbSmall(partner.rgb, smallW, smallH, c, px2, py2);
          // Clipped highlights / crushed shadows break the linear relation
          // (sky saturates at 255), so they must not vote.
          if (s <= 4 || s >= 248 || cv <= 4 || cv >= 248) continue;
          sx[c] += s;
          sy[c] += cv;
          sxx[c] += s * s;
          sxy[c] += s * cv;
          syy[c] += cv * cv;
          nc[c]++;
        }
      }
    }

    final gains = Float64List(3)..fillRange(0, 3, 1);
    final offsets = Float64List(3);
    var changed = 0;
    for (var c = 0; c < 3; c++) {
      final cn = nc[c];
      if (cn < 150) continue;
      final meanX = sx[c] / cn;
      final meanY = sy[c] / cn;
      final varX = sxx[c] / cn - meanX * meanX;
      final varY = syy[c] / cn - meanY * meanY;
      final cov = sxy[c] / cn - meanX * meanY;
      final corrC =
          (varX < 1e-6 || varY < 1e-6) ? 0.0 : cov / math.sqrt(varX * varY);
      if (varX < 25 || varY < 25 || corrC < 0.6) continue;
      var g = (math.sqrt(varY) / math.sqrt(varX)).clamp(0.78, 1.28);
      if (!g.isFinite) continue;
      var off = (meanY - g * meanX).clamp(-22.0, 22.0);
      if ((g - 1).abs() < 0.025 && off.abs() < 2.5) continue;
      // Residual mean square of the fitted line vs the identity mapping.
      final ex2 = sxx[c] / cn;
      final exy = sxy[c] / cn;
      final ey2 = syy[c] / cn;
      final mseId = ey2 - 2 * exy + ex2;
      final res = ey2 -
          2 * g * exy -
          2 * off * meanY +
          g * g * ex2 +
          2 * g * off * meanX +
          off * off;
      if (mseId <= 1e-6 || res > mseId * 0.8) continue;
      gains[c] = g;
      offsets[c] = off;
      changed++;
    }
    if (changed == 0) return _ExposureFix.identity;
    if (stitchDebugRefine) {
      // ignore: avoid_print
      print('  expo nc=(${nc[0]},${nc[1]},${nc[2]}) '
          'g=(${gains[0].toStringAsFixed(3)},${gains[1].toStringAsFixed(3)},'
          '${gains[2].toStringAsFixed(3)}) '
          'off=(${offsets[0].toStringAsFixed(1)},${offsets[1].toStringAsFixed(1)},'
          '${offsets[2].toStringAsFixed(1)})');
    }
    return _ExposureFix(
      gainR: gains[0],
      gainG: gains[1],
      gainB: gains[2],
      offsetR: offsets[0],
      offsetG: offsets[1],
      offsetB: offsets[2],
    );
  }

  // ---------------------------------------------------------------------------
  // Helpers
  // ---------------------------------------------------------------------------

  /// Luma at a mosaic pixel, averaged over a (2·[stride]+1)² neighbourhood so
  /// the correlation landscape is tolerant to sub-pixel resampling phase.
  double _sampleRgbSmall(
    Uint8List rgb,
    int w,
    int h,
    int c,
    double fx,
    double fy,
  ) {
    final ix = fx.floor();
    final iy = fy.floor();
    final x0 = ix < 0 ? 0 : (ix > w - 1 ? w - 1 : ix);
    final y0 = iy < 0 ? 0 : (iy > h - 1 ? h - 1 : iy);
    final x1 = x0 + 1 < w ? x0 + 1 : x0;
    final y1 = y0 + 1 < h ? y0 + 1 : y0;
    final tx = (fx - ix).clamp(0.0, 1.0);
    final ty = (fy - iy).clamp(0.0, 1.0);
    final top = rgb[(y0 * w + x0) * 3 + c] * (1 - tx) +
        rgb[(y0 * w + x1) * 3 + c] * tx;
    final bot = rgb[(y1 * w + x0) * 3 + c] * (1 - tx) +
        rgb[(y1 * w + x1) * 3 + c] * tx;
    return top * (1 - ty) + bot * ty;
  }

  double _blurredLumaAt(int ci, int stride) {
    final y = ci ~/ width;
    final x = ci - y * width;
    var sum = 0.0;
    var n = 0;
    for (var dy = -stride; dy <= stride; dy++) {
      var yy = y + dy;
      if (yy < 0) yy = 0;
      if (yy > height - 1) yy = height - 1;
      final row = yy * width;
      for (var dx = -stride; dx <= stride; dx++) {
        final xx = (x + dx + width) % width;
        sum += _lumaAt(row + xx);
        n++;
      }
    }
    return sum / n;
  }

  /// Bilinear sample of a Float32 luma buffer using pixel-centre coordinates
  /// ([fx] / [fy] are in pixel units, -0.5 is the centre of pixel 0).
  double _sampleGrid(
    Float32List buf,
    int w,
    int h,
    double fx,
    double fy, {
    required bool wrapX,
  }) {
    var x0 = fx.floor();
    var y0 = fy.floor();
    if (wrapX) {
      x0 = ((x0 % w) + w) % w;
    } else {
      if (x0 < 0) x0 = 0;
      if (x0 > w - 1) x0 = w - 1;
    }
    if (y0 < 0) y0 = 0;
    if (y0 > h - 1) y0 = h - 1;
    final x1 = wrapX ? (x0 + 1) % w : (x0 + 1 < w ? x0 + 1 : x0);
    final y1 = y0 + 1 < h ? y0 + 1 : y0;
    final tx = (fx - fx.floor()).clamp(0.0, 1.0);
    final ty = (fy - fy.floor()).clamp(0.0, 1.0);
    final top = buf[y0 * w + x0] * (1 - tx) + buf[y0 * w + x1] * tx;
    final bot = buf[y1 * w + x0] * (1 - tx) + buf[y1 * w + x1] * tx;
    return top * (1 - ty) + bot * ty;
  }

  /// Separable box blur of frame luma (radius [radius]), used by the fine
  /// pose search so frame and mosaic luma share the same effective
  /// angular resolution.
  Float32List _boxBlurLuma(Uint8List rgba, int w, int h, int radius) {
    final n = w * h;
    final luma = _lumaScratchA.length == n
        ? _lumaScratchA
        : (_lumaScratchA = Float32List(n));
    final tmp = _lumaScratchB.length == n
        ? _lumaScratchB
        : (_lumaScratchB = Float32List(n));
    for (var i = 0, o = 0; i < n; i++, o += 4) {
      luma[i] = rgba[o] * 0.299 + rgba[o + 1] * 0.587 + rgba[o + 2] * 0.114;
    }
    final inv = 1.0 / (2 * radius + 1);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var sum = 0.0;
      for (var k = -radius; k <= radius; k++) {
        final xx = k < 0 ? 0 : (k >= w ? w - 1 : k);
        sum += luma[row + xx];
      }
      for (var x = 0; x < w; x++) {
        tmp[row + x] = sum * inv;
        final addX = x + radius + 1 < w ? x + radius + 1 : w - 1;
        final subX = x - radius >= 0 ? x - radius : 0;
        sum += luma[row + addX] - luma[row + subX];
      }
    }
    final out = Float32List(n);
    for (var x = 0; x < w; x++) {
      var sum = 0.0;
      for (var k = -radius; k <= radius; k++) {
        final yy = k < 0 ? 0 : (k >= h ? h - 1 : k);
        sum += tmp[yy * w + x];
      }
      for (var y = 0; y < h; y++) {
        out[y * w + x] = sum * inv;
        final addY = y + radius + 1 < h ? y + radius + 1 : h - 1;
        final subY = y - radius >= 0 ? y - radius : 0;
        sum += tmp[addY * w + x] - tmp[subY * w + x];
      }
    }
    return out;
  }

  /// Separable box blur of the frame RGB channels (edge-clamped), used by
  /// the exposure fit.
  Float32List _boxBlurRgb(Uint8List rgba, int w, int h, int radius) {
    final n = w * h * 3;
    final tmp = Float32List(n);
    final out = Float32List(n);
    final inv = 1.0 / (2 * radius + 1);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var sr = 0.0, sg = 0.0, sb = 0.0;
      for (var k = -radius; k <= radius; k++) {
        final xx = k < 0 ? 0 : (k >= w ? w - 1 : k);
        final o = (row + xx) * 4;
        sr += rgba[o];
        sg += rgba[o + 1];
        sb += rgba[o + 2];
      }
      for (var x = 0; x < w; x++) {
        final o = (row + x) * 3;
        tmp[o] = sr * inv;
        tmp[o + 1] = sg * inv;
        tmp[o + 2] = sb * inv;
        final addX = x + radius + 1 < w ? x + radius + 1 : w - 1;
        final subX = x - radius >= 0 ? x - radius : 0;
        final ao = (row + addX) * 4;
        final so = (row + subX) * 4;
        sr += rgba[ao] - rgba[so];
        sg += rgba[ao + 1] - rgba[so + 1];
        sb += rgba[ao + 2] - rgba[so + 2];
      }
    }
    for (var x = 0; x < w; x++) {
      var sr = 0.0, sg = 0.0, sb = 0.0;
      for (var k = -radius; k <= radius; k++) {
        final yy = k < 0 ? 0 : (k >= h ? h - 1 : k);
        final o = (yy * w + x) * 3;
        sr += tmp[o];
        sg += tmp[o + 1];
        sb += tmp[o + 2];
      }
      for (var y = 0; y < h; y++) {
        final o = (y * w + x) * 3;
        out[o] = sr * inv;
        out[o + 1] = sg * inv;
        out[o + 2] = sb * inv;
        final addY = y + radius + 1 < h ? y + radius + 1 : h - 1;
        final subY = y - radius >= 0 ? y - radius : 0;
        final ao = (addY * w + x) * 3;
        final so = (subY * w + x) * 3;
        sr += tmp[ao] - tmp[so];
        sg += tmp[ao + 1] - tmp[so + 1];
        sb += tmp[ao + 2] - tmp[so + 2];
      }
    }
    return out;
  }

  /// Separable 5×5 box blur for the 0–255 disagreement map.
  Uint8List _blurBox5(Uint8List src, int w, int h) {
    const radius = 2;
    final tmp = Uint8List(w * h);
    final out = Uint8List(w * h);
    for (var y = 0; y < h; y++) {
      final row = y * w;
      var sum = 0;
      var count = 0;
      for (var x = -radius; x <= radius; x++) {
        if (x < 0 || x >= w) continue;
        sum += src[row + x];
        count++;
      }
      for (var x = 0; x < w; x++) {
        tmp[row + x] = sum ~/ count;
        final add = x + radius + 1;
        final sub = x - radius;
        if (add < w) {
          sum += src[row + add];
          count++;
        }
        if (sub >= 0) {
          sum -= src[row + sub];
          count--;
        }
      }
    }
    for (var x = 0; x < w; x++) {
      var sum = 0;
      var count = 0;
      for (var y = -radius; y <= radius; y++) {
        if (y < 0 || y >= h) continue;
        sum += tmp[y * w + x];
        count++;
      }
      for (var y = 0; y < h; y++) {
        out[y * w + x] = sum ~/ count;
        final add = y + radius + 1;
        final sub = y - radius;
        if (add < h) {
          sum += tmp[add * w + x];
          count++;
        }
        if (sub >= 0) {
          sum -= tmp[sub * w + x];
          count--;
        }
      }
    }
    return out;
  }

  /// Solves a symmetric 3×3 system (packed as 00,01,02,11,12,22) by
  /// Cramer's rule; returns null when singular.
  List<double>? _solve3Sym(Float64List a, Float64List b) {
    final a00 = a[0], a01 = a[1], a02 = a[2];
    final a11 = a[3], a12 = a[4], a22 = a[5];
    final det = a00 * (a11 * a22 - a12 * a12) -
        a01 * (a01 * a22 - a12 * a02) +
        a02 * (a01 * a12 - a11 * a02);
    if (det.abs() < 1e-12 || !det.isFinite) return null;
    final x0 = (b[0] * (a11 * a22 - a12 * a12) -
            a01 * (b[1] * a22 - a12 * b[2]) +
            a02 * (b[1] * a12 - a11 * b[2])) /
        det;
    final x1 = (a00 * (b[1] * a22 - a12 * b[2]) -
            b[0] * (a01 * a22 - a12 * a02) +
            a02 * (a01 * b[2] - b[1] * a02)) /
        det;
    final x2 = (a00 * (a11 * b[2] - b[1] * a12) -
            a01 * (a01 * b[2] - b[1] * a02) +
            b[0] * (a01 * a12 - a11 * a02)) /
        det;
    if (!x0.isFinite || !x1.isFinite || !x2.isFinite) return null;
    return [x0, x1, x2];
  }

  double _frameGain(Uint8List rgba, int w, int h) {
    final step = math.max(2, math.sqrt(w * h / 50000).ceil());
    var sum = 0.0;
    var count = 0;
    for (var y = 0; y < h; y += step) {
      var i = y * w * 4;
      for (var x = 0; x < w; x += step) {
        sum += rgba[i] * 0.299 + rgba[i + 1] * 0.587 + rgba[i + 2] * 0.114;
        count++;
        i += step * 4;
      }
    }
    if (count == 0) return 1;
    final mean = sum / count;
    _referenceLuma ??= mean;
    return 1;
  }

  /// Weight feathering: full weight in the middle of the frame, smoothly
  /// falling to ~10% just outside the nominal rectangle.
  double _axisWeight(double a) {
    if (a <= 0.7) return 1;
    final k = ((a - 0.7) / 0.36).clamp(0.0, 1.0);
    final s = k * k * (3 - 2 * k);
    return 1 - 0.9 * s;
  }
}

/// Encodes raw RGBA equirect pixels to a JPEG. Top-level so it can run inside
/// a background isolate via `compute`.
Uint8List encodeEquirectJpeg(
  (Uint8List rgba, int width, int height, int quality) args,
) {
  final (rgba, width, height, quality) = args;
  final image = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgba.buffer,
    bytesOffset: rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return Uint8List.fromList(img.encodeJpg(image, quality: quality));
}

class _Basis {
  const _Basis({
    required this.fx,
    required this.fy,
    required this.fz,
    required this.r1x,
    required this.r1y,
    required this.r1z,
    required this.u1x,
    required this.u1y,
    required this.u1z,
  });

  final double fx, fy, fz;
  final double r1x, r1y, r1z;
  final double u1x, u1y, u1z;
}

class _PoseGeometry {
  _PoseGeometry.fromBasis(
    _Basis b, {
    required this.y0,
    required this.x0,
    required this.bw,
    required this.bh,
  })  : fx = b.fx,
        fy = b.fy,
        fz = b.fz,
        r1x = b.r1x,
        r1y = b.r1y,
        r1z = b.r1z,
        u1x = b.u1x,
        u1y = b.u1y,
        u1z = b.u1z;

  final double fx, fy, fz;
  final double r1x, r1y, r1z;
  final double u1x, u1y, u1z;
  final int y0;
  final int x0;
  final int bw;
  final int bh;
}

class _OrientationFix {
  const _OrientationFix({
    this.dYawDeg = 0,
    this.dPitchDeg = 0,
    this.dRollDeg = 0,
    required this.gainR,
    required this.gainG,
    required this.gainB,
    this.offsetR = 0,
    this.offsetG = 0,
    this.offsetB = 0,
    this.corr = 0,
    this.frameVarS = 0,
    this.used = 0,
  });

  final double dYawDeg;
  final double dPitchDeg;
  final double dRollDeg;
  final double gainR;
  final double gainG;
  final double gainB;
  final double offsetR;
  final double offsetG;
  final double offsetB;
  final double corr;
  final double frameVarS;
  final int used;
}

class _ExposureFix {
  const _ExposureFix({
    required this.gainR,
    required this.gainG,
    required this.gainB,
    required this.offsetR,
    required this.offsetG,
    required this.offsetB,
  });

  static const identity = _ExposureFix(
    gainR: 1,
    gainG: 1,
    gainB: 1,
    offsetR: 0,
    offsetG: 0,
    offsetB: 0,
  );

  final double gainR, gainG, gainB;
  final double offsetR, offsetG, offsetB;
}

class _FrameRef {
  const _FrameRef({
    required this.rgb,
    required this.w,
    required this.h,
    required this.fx,
    required this.fy,
    required this.fz,
    required this.r1x,
    required this.r1y,
    required this.r1z,
    required this.u1x,
    required this.u1y,
    required this.u1z,
    required this.tanH,
    required this.tanV,
  });

  final Uint8List rgb;
  final int w;
  final int h;
  final double fx;
  final double fy;
  final double fz;
  final double r1x;
  final double r1y;
  final double r1z;
  final double u1x;
  final double u1y;
  final double u1z;
  final double tanH;
  final double tanV;
}
