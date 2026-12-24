import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

import '../../core/utils/angle_utils.dart';

/// Renders a rectilinear (pinhole) camera frame from an equirectangular
/// panorama. It is the exact inverse of [StitchProjector]'s spherical warp
/// and shares its yaw / pitch / roll convention:
///
/// - `yaw = 0°` looks at the `u = 0` seam, `yaw = 180°` at `u = 0.5`.
/// - `pitch = +90°` looks at the zenith (`v = 0`).
/// - `roll > 0` rotates the image clockwise (same as camera roll).
///
/// Used by the demo capture source (which photographs a bundled panorama
/// instead of a real camera) and by the stitching tests as ground-truth
/// frame generator.
img.Image renderPerspectiveFrame(
  img.Image equirect, {
  required double yawDeg,
  required double pitchDeg,
  double rollDeg = 0,
  double diagonalFovDeg = 80.0,
  int width = 1600,
  int height = 1200,
  double exposureGain = 1.0,
  double exposureOffset = 0.0,
  int noiseSeed = 0,
  int noiseAmount = 0,
}) {
  final srcW = equirect.width;
  final srcH = equirect.height;
  final src = equirect.getBytes(order: img.ChannelOrder.rgba);

  final aspect = width / height;
  final tanDiag = math.tan(degToRad(diagonalFovDeg) * 0.5);
  final hypot = math.sqrt(width * width + height * height);
  final tanH = tanDiag * width / hypot;
  final tanV = tanDiag * height / hypot;
  // Keep the vertical FOV implied by the output aspect ratio.
  final effTanH = tanV * aspect > 0 ? math.min(tanH, tanV * aspect) : tanH;

  final yaw = degToRad(normalizeDeg360(yawDeg));
  final pitch = degToRad(clampPitch(pitchDeg));
  final roll = degToRad(rollDeg);
  final sy = math.sin(yaw), cy = math.cos(yaw);
  final sp = math.sin(pitch), cp = math.cos(pitch);
  final fx = sy * cp, fy = sp, fz = cy * cp;
  final rx = cy, rz = -sy;
  final ux = -sp * sy, uy = cp, uz = -sp * cy;
  final cr = math.cos(roll), sr = math.sin(roll);
  final r1x = rx * cr - ux * sr, r1y = -uy * sr, r1z = rz * cr - uz * sr;
  final u1x = ux * cr + rx * sr, u1y = uy * cr, u1z = uz * cr + rz * sr;

  final out = Uint8List(width * height * 4);
  final rnd = noiseSeed == 0 ? null : math.Random(noiseSeed);

  for (var y = 0; y < height; y++) {
    final ny = (y + 0.5) / height * 2 - 1;
    for (var x = 0; x < width; x++) {
      final nx = (x + 0.5) / width * 2 - 1;
      var dx = fx + nx * effTanH * r1x - ny * tanV * u1x;
      var dy = fy + nx * effTanH * r1y - ny * tanV * u1y;
      var dz = fz + nx * effTanH * r1z - ny * tanV * u1z;
      final len = math.sqrt(dx * dx + dy * dy + dz * dz);
      dx /= len;
      dy /= len;
      dz /= len;

      final theta = math.atan2(dx, dz);
      final phi = math.asin(dy.clamp(-1.0, 1.0));
      var u = (theta / (2 * math.pi)) % 1.0;
      if (u < 0) u += 1.0;
      final v = (0.5 - phi / math.pi).clamp(0.0, 1.0);

      final fx2 = u * srcW - 0.5;
      final fy2 = v * srcH - 0.5;
      final ix0 = ((fx2.floor() % srcW) + srcW) % srcW;
      final ix1 = (ix0 + 1) % srcW;
      final iy0 = fy2.floor().clamp(0, srcH - 1);
      final iy1 = (iy0 + 1).clamp(0, srcH - 1);
      final tx = fx2 - fx2.floor();
      final ty = fy2 - fy2.floor();

      final i00 = (iy0 * srcW + ix0) * 4;
      final i10 = (iy0 * srcW + ix1) * 4;
      final i01 = (iy1 * srcW + ix0) * 4;
      final i11 = (iy1 * srcW + ix1) * 4;
      final oi = (y * width + x) * 4;
      final n = rnd == null ? 0 : (rnd.nextInt(noiseAmount * 2 + 1) - noiseAmount);
      for (var c = 0; c < 3; c++) {
        final top = src[i00 + c] + (src[i10 + c] - src[i00 + c]) * tx;
        final bot = src[i01 + c] + (src[i11 + c] - src[i01 + c]) * tx;
        final val = top + (bot - top) * ty;
        out[oi + c] =
            ((val * exposureGain + exposureOffset + n).round()).clamp(0, 255);
      }
      out[oi + 3] = 255;
    }
  }

  return img.Image.fromBytes(
    width: width,
    height: height,
    bytes: out.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}

/// Encodes an equirectangular image as JPEG bytes (used by the demo source).
Uint8List encodeEquirectJpg(img.Image image, {int quality = 92}) =>
    Uint8List.fromList(img.encodeJpg(image, quality: quality));
