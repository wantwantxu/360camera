import 'dart:math' as math;

import 'package:image/image.dart' as img;

import '../../domain/app_enums.dart';

/// Generates crisp, distortion-verifiable 2:1 equirectangular demo scenes
/// with architectural straight lines, layered horizons, reflections, and rich detail.
img.Image generateProceduralEquirectangular(
  CaptureSource preset, {
  int width = 2048,
  int height = 1024,
}) {
  final out = img.Image(width: width, height: height, numChannels: 4);
  final rnd = math.Random(preset.index + 42);

  // Precompute deterministic starfield for starry preset.
  final stars = preset == CaptureSource.starry
      ? List.generate(
          2600,
          (_) => (
            rnd.nextDouble(),
            rnd.nextDouble() * 0.62,
            0.35 + rnd.nextDouble() * 0.65,
            rnd.nextInt(3),
          ),
        )
      : const <(double, double, double, int)>[];

  for (var y = 0; y < height; y++) {
    final v = y / (height - 1);
    final phi = (0.5 - v) * math.pi; // +pi/2 zenith -> -pi/2 nadir

    for (var x = 0; x < width; x++) {
      final u = x / width;
      final theta = u * 2.0 * math.pi;
      late int r, g, b;

      switch (preset) {
        case CaptureSource.sunset:
        case CaptureSource.camera:
          // Architectural sunset coastal terrace with sharp deck lines, distant cliffs,
          // layered warm clouds, sun disk, and shimmering ocean reflection.
          final horizon = 0.50;
          final sunU = 0.50; // straight ahead at yaw=180°
          final sunV = 0.43;
          final du = _wrapDist(u, sunU);
          final dv = v - sunV;
          final sunDist = math.sqrt(du * du * 4.0 + dv * dv);
          final sunGlow = math.exp(-sunDist * 7.5);
          final sunCore = math.exp(-math.pow(sunDist / 0.032, 2));

          // Distant mountain ridge profile along horizon
          final ridge = horizon -
              (0.025 +
                  0.022 * math.sin(theta * 2.0 + 0.5) +
                  0.015 * math.sin(theta * 5.0 - 0.8) +
                  0.008 * math.cos(theta * 11.0));
          final farRidge = horizon -
              (0.045 +
                  0.028 * math.sin(theta * 3.0 + 2.1) +
                  0.012 * math.cos(theta * 7.0 + 0.3));

          if (v < horizon) {
            // Sky gradient: deep twilight blue zenith -> peach -> fiery gold horizon
            final tSky = (v / horizon).clamp(0.0, 1.0);
            final sky = _lerp3(
              const [16, 28, 72],
              _lerp3(const [88, 92, 148], const [248, 152, 88], math.pow(tSky, 1.8).toDouble()),
              math.pow(tSky, 0.82).toDouble(),
            );
            // Layered soft clouds
            final cloudWave = math.sin(theta * 4.0 + v * 14.0) * 0.5 +
                math.sin(theta * 9.0 - v * 22.0) * 0.3 +
                math.cos(theta * 16.0 + v * 9.0) * 0.2;
            final cloudBand = ((v - 0.16) / 0.30).clamp(0.0, 1.0);
            final cloudMask = (cloudWave > 0.15 ? (cloudWave - 0.15) * 1.4 : 0.0) *
                math.sin(cloudBand * math.pi) *
                0.55;
            final cloudCol = _lerp3(const [255, 200, 158], const [255, 130, 96], 1.0 - tSky);

            var cr = sky[0] * (1 - cloudMask) + cloudCol[0] * cloudMask + sunGlow * 135 + sunCore * 140;
            var cg = sky[1] * (1 - cloudMask) + cloudCol[1] * cloudMask + sunGlow * 86 + sunCore * 120;
            var cb = sky[2] * (1 - cloudMask) + cloudCol[2] * cloudMask + sunGlow * 28 + sunCore * 70;

            if (v > farRidge) {
              // Atmospheric distant mountain layer
              cr = 58 + sunGlow * 88;
              cg = 52 + sunGlow * 46;
              cb = 76 + sunGlow * 18;
            }
            if (v > ridge) {
              // Closer dark ridge silhouette
              cr = 26 + sunGlow * 40;
              cg = 28 + sunGlow * 24;
              cb = 42 + sunGlow * 10;
            }

            r = cr.round().clamp(0, 255);
            g = cg.round().clamp(0, 255);
            b = cb.round().clamp(0, 255);
          } else {
            // Ocean water + shimmering sun path + crisp tiled observation deck near nadir
            final tSea = ((v - horizon) / 0.50).clamp(0.0, 1.0);
            final seaBase = _lerp3(const [36, 78, 118], const [8, 22, 42], math.pow(tSea, 0.7).toDouble());
            final ripple = math.sin(v * 260.0 + math.sin(theta * 18.0) * 1.5) * 0.5 + 0.5;
            final specBand = math.exp(-math.pow(du / (0.04 + tSea * 0.14), 2)) *
                (0.35 + 0.65 * ripple) *
                (1.0 - tSea * 0.45);
            var sr = seaBase[0] + specBand * 220;
            var sg = seaBase[1] + specBand * 145;
            var sb = seaBase[2] + specBand * 72;

            // Crisp architectural wooden/stone deck ring below -28° pitch for straight-line check
            if (phi < -0.49) {
              // Project onto horizontal plane at y = -1
              final pDist = math.cos(phi) / math.max(-math.sin(phi), 0.001);
              final gx = pDist * math.sin(theta);
              final gz = pDist * math.cos(theta);
              final tileX = (gx * 1.25).floor();
              final tileZ = (gz * 1.25).floor();
              final fx = (gx * 1.25) - tileX;
              final fz = (gz * 1.25) - tileZ;
              final grout = (fx < 0.045 || fx > 0.955 || fz < 0.045 || fz > 0.955);
              final checker = ((tileX + tileZ) & 1) == 0;
              if (grout) {
                sr = 28;
                sg = 30;
                sb = 36;
              } else {
                final shade = checker ? 1.0 : 0.88;
                sr = (74 + sunGlow * 28) * shade;
                sg = (62 + sunGlow * 18) * shade;
                sb = (56 + sunGlow * 8) * shade;
              }
              // Thin metallic handrail at edge
              if (phi > -0.52) {
                sr = 205;
                sg = 192;
                sb = 178;
              }
            }
            r = sr.round().clamp(0, 255);
            g = sg.round().clamp(0, 255);
            b = sb.round().clamp(0, 255);
          }
          break;

        case CaptureSource.cyberpunk:
          // Crisp nocturnal architectural skyline with illuminated window grids & reflective floor.
          final horizon = 0.52;
          if (v < horizon) {
            final tSky = (v / horizon).clamp(0.0, 1.0);
            final sky = _lerp3(const [8, 6, 26], const [42, 16, 68], tSky);
            var cr = sky[0].toDouble();
            var cg = sky[1].toDouble();
            var cb = sky[2].toDouble();

            // Procedural skyscraper silhouettes with crisp lit window grids
            final sector = (u * 24).floor();
            final localU = (u * 24) - sector;
            final bh = 0.14 + ((sector * 37) % 19) * 0.014;
            final topV = horizon - bh;
            if (v >= topV && localU > 0.08 && localU < 0.92) {
              cr = 12;
              cg = 14;
              cb = 28;
              final wx = ((localU - 0.08) / 0.84 * 6).floor();
              final wfx = ((localU - 0.08) / 0.84 * 6) - wx;
              final wy = ((v - topV) / bh * 14).floor();
              final wfy = ((v - topV) / bh * 14) - wy;
              final winHash = ((sector * 73 + wx * 31 + wy * 17) & 255);
              if (wfx > 0.22 && wfx < 0.78 && wfy > 0.25 && wfy < 0.75 && winHash > 140) {
                if (winHash > 215) {
                  cr = 255;
                  cg = 90;
                  cb = 185;
                } else {
                  cr = 40;
                  cg = 225;
                  cb = 248;
                }
              }
              // Roofline neon trim
              if (v < topV + 0.008) {
                cr = (sector & 1) == 0 ? 0 : 255;
                cg = (sector & 1) == 0 ? 240 : 60;
                cb = 255;
              }
            }
            r = cr.round().clamp(0, 255);
            g = cg.round().clamp(0, 255);
            b = cb.round().clamp(0, 255);
          } else {
            // Wet perspective street grid floor
            final pDist = math.cos(phi) / math.max(-math.sin(phi), 0.02);
            final gx = pDist * math.sin(theta);
            final gz = pDist * math.cos(theta);
            final lineX = (gx * 0.9 - (gx * 0.9).round()).abs();
            final lineZ = (gz * 0.9 - (gz * 0.9).round()).abs();
            final grid = (lineX < 0.035 || lineZ < 0.035) && pDist < 18.0;
            final tFloor = ((v - horizon) / 0.48).clamp(0.0, 1.0);
            final neonGlow = math.sin(theta * 6.0) * 0.5 + 0.5;
            if (grid) {
              r = (40 + neonGlow * 180).round();
              g = (190 - neonGlow * 110).round();
              b = 255;
            } else {
              r = (14 + (1 - tFloor) * 28 + neonGlow * 18).round().clamp(0, 255);
              g = (12 + (1 - tFloor) * 18).round().clamp(0, 255);
              b = (30 + (1 - tFloor) * 44).round().clamp(0, 255);
            }
          }
          break;

        case CaptureSource.starry:
          // Deep alpine night sky with Milky Way band and crisp snow-capped peaks.
          final milky = math.exp(-math.pow((v - (0.28 + 0.14 * math.sin(theta + 0.6))) * 6.5, 2));
          final ridge = 0.54 -
              (0.045 +
                  0.048 * math.sin(theta * 2.0 + 0.2).abs() +
                  0.025 * math.cos(theta * 5.0 - 1.1).abs() +
                  0.012 * math.sin(theta * 11.0));
          if (v < ridge) {
            final night = _lerp3(const [5, 10, 28], const [18, 34, 66], (v / 0.55).clamp(0.0, 1.0));
            r = (night[0] + milky * 48).round().clamp(0, 255);
            g = (night[1] + milky * 62).round().clamp(0, 255);
            b = (night[2] + milky * 96).round().clamp(0, 255);
          } else if (v < 0.62) {
            // Snow-dusted mountain slopes
            final slope = ((v - ridge) / math.max(0.62 - ridge, 0.01)).clamp(0.0, 1.0);
            final snowShade = math.sin(theta * 9.0 + v * 40.0) * 0.5 + 0.5;
            final snowAmt = ((1.0 - slope * 0.65) * (0.45 + snowShade * 0.55)).clamp(0.0, 1.0);
            final col = _lerp3(const [18, 28, 48], const [158, 186, 224], snowAmt);
            r = col[0];
            g = col[1];
            b = col[2];
          } else {
            // Frozen lake / snow ground with subtle radial contour
            final tG = ((v - 0.62) / 0.38).clamp(0.0, 1.0);
            final col = _lerp3(const [28, 44, 72], const [12, 20, 38], tG);
            r = col[0];
            g = col[1];
            b = col[2];
          }
          break;
      }

      out.setPixelRgba(x, y, r, g, b, 255);
    }
  }

  // Paint crisp starfield dots on top for starry preset.
  for (final s in stars) {
    final sx = (s.$1 * width).round().clamp(0, width - 1);
    final sy = (s.$2 * height).round().clamp(0, height - 1);
    final brightness = (180 + s.$3 * 75).round().clamp(0, 255);
    final tintR = s.$4 == 0 ? brightness : (brightness * 0.88).round();
    final tintG = (brightness * 0.94).round();
    final tintB = s.$4 == 2 ? brightness : (brightness * 0.92).round();
    out.setPixelRgba(sx, sy, tintR, tintG, tintB, 255);
    if (s.$3 > 0.82 && sx + 1 < width && sy + 1 < height) {
      out.setPixelRgba(sx + 1, sy, tintR, tintG, tintB, 200);
      out.setPixelRgba(sx, sy + 1, tintR, tintG, tintB, 200);
    }
  }

  return out;
}

double _wrapDist(double a, double b) {
  var d = (a - b).abs();
  if (d > 0.5) d = 1.0 - d;
  return d;
}

List<int> _lerp3(List<int> a, List<int> b, double t) {
  final tt = t.clamp(0.0, 1.0);
  return [
    (a[0] + (b[0] - a[0]) * tt).round(),
    (a[1] + (b[1] - a[1]) * tt).round(),
    (a[2] + (b[2] - a[2]) * tt).round(),
  ];
}
