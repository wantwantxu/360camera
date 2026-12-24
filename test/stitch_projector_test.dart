import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pano_360_pro/features/capture/pano_frame_renderer.dart';
import 'package:pano_360_pro/features/capture/stitch_projector.dart';

/// Rich synthetic equirectangular scene with high-frequency texture across
/// the whole sphere (so ZNCC pose refinement and seam quality can be judged).
img.Image _groundTruth(int w, int h) {
  final out = Uint8List(w * h * 4);
  final rnd = math.Random(7);
  // Tileable random texture blocks.
  final blocks = List<int>.generate(64 * 32, (_) => rnd.nextInt(256));
  for (var y = 0; y < h; y++) {
    final v = (y + 0.5) / h;
    final phi = (0.5 - v) * math.pi;
    final lat = 90 - v * 180;
    for (var x = 0; x < w; x++) {
      final u = (x + 0.5) / w;
      final theta = u * 2 * math.pi;
      // Room: floor (lat < -25), ceiling (lat > 35), walls in between.
      double r, g, b;
      if (lat < -25) {
        // checker floor with perspective grid
        final t = (-lat - 25) / 65;
        final scale = 1.0 / math.max(0.08, t);
        final gx = math.cos(phi) * math.sin(theta) * scale * 4;
        final gz = math.cos(phi) * math.cos(theta) * scale * 4;
        final cx = gx.floor(), cz = gz.floor();
        final fx = gx - cx, fz = gz - cz;
        final line = fx < 0.06 || fz < 0.06;
        final chk = ((cx + cz) & 1) == 0;
        r = line ? 40 : (chk ? 150 : 105);
        g = line ? 38 : (chk ? 128 : 88);
        b = line ? 36 : (chk ? 108 : 74);
      } else if (lat > 35) {
        // ceiling with panels
        final gx = (theta / (2 * math.pi) * 24).floor();
        final gy = ((lat - 35) / 55 * 8).floor();
        final panel = ((gx + gy) & 1) == 0;
        r = panel ? 225 : 205;
        g = panel ? 222 : 202;
        b = panel ? 215 : 195;
      } else {
        // walls: vertical stripes + window grid + artwork blocks
        final wall = ((theta / (2 * math.pi) * 36).floor());
        final stripe = wall.isEven;
        r = stripe ? 196 : 172;
        g = stripe ? 180 : 158;
        b = stripe ? 160 : 140;
        final wx = (theta / (2 * math.pi) * 12).floor();
        final wy = ((lat + 25) / 60 * 5).floor();
        if (wx % 3 == 0 && wy == 2) {
          // bright window with frame
          final fx = theta / (2 * math.pi) * 12 - wx;
          final fy = (lat + 25) / 60 * 5 - wy;
          final frame = fx < 0.08 || fx > 0.92 || fy < 0.1 || fy > 0.9;
          r = frame ? 70 : 235;
          g = frame ? 66 : 240;
          b = frame ? 62 : 250;
        } else if (wx % 3 == 1 && wy == 3) {
          // dark artwork with colored blocks
          final fx = (theta / (2 * math.pi) * 12 - wx);
          final fy = ((lat + 25) / 60 * 5 - wy);
          final bi = ((fx * 4).floor() + (fy * 3).floor() * 4 + wall) & 63;
          r = (40 + blocks[bi]).toDouble();
          g = (40 + blocks[(bi * 7 + 11) & 63]).toDouble();
          b = (50 + blocks[(bi * 13 + 5) & 63]).toDouble();
        }
      }
      // Fine noise detail everywhere for robust correlation.
      final n = (blocks[((x * 7 + y * 13) ~/ 5) & 2047] - 128) * 0.10;
      final o = (y * w + x) * 4;
      out[o] = (r + n).round().clamp(0, 255);
      out[o + 1] = (g + n).round().clamp(0, 255);
      out[o + 2] = (b + n).round().clamp(0, 255);
      out[o + 3] = 255;
    }
  }
  return img.Image.fromBytes(
    width: w,
    height: h,
    bytes: out.buffer,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
}

List<({double yaw, double pitch})> _vr26() {
  final pts = <({double yaw, double pitch})>[];
  for (var i = 0; i < 8; i++) {
    pts.add((yaw: i * 45.0, pitch: 0.0));
  }
  for (var i = 0; i < 8; i++) {
    pts.add((yaw: i * 45.0, pitch: 45.0));
  }
  for (var i = 0; i < 8; i++) {
    pts.add((yaw: i * 45.0 + 22.5, pitch: -45.0));
  }
  pts.add((yaw: 0.0, pitch: 90.0));
  pts.add((yaw: 0.0, pitch: -90.0));
  return pts;
}

double _psnr(Uint8List a, Uint8List b) {
  var mse = 0.0;
  final n = a.length ~/ 4;
  for (var i = 0; i < n; i++) {
    for (var c = 0; c < 3; c++) {
      final d = a[i * 4 + c] - b[i * 4 + c];
      mse += d * d;
    }
  }
  mse /= n * 3;
  if (mse <= 1e-9) return 99;
  return 10 * math.log(1.0 / mse) / math.ln10 + 10 * math.log(255 * 255) / math.ln10;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stitches a jittered 26-frame capture into a clean 2K panorama', () {
    const w = 2048, h = 1024;
    final truth = _groundTruth(w, h);
    final truthRgba = truth.getBytes(order: img.ChannelOrder.rgba);
    final rnd = math.Random(42);

    // Pre-render frames (simulating the camera) outside the stitch timer.
    final frames = <({int yaw, int pitch, Uint8List rgba, int w, int h})>[];
    final pts = _vr26();
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      // The first frame anchors the mosaic (its measured attitude defines
      // the reference frame and its exposure the global level), so only the
      // following frames carry hand-held / auto-exposure error.
      final anchor = i == 0;
      final jitterYaw = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 1.8;
      final jitterPitch = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 1.4;
      final roll = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 2.0;
      final gain = anchor ? 1.0 : 0.88 + rnd.nextDouble() * 0.24;
      final offset = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 6;
      final frame = renderPerspectiveFrame(
        truth,
        yawDeg: p.yaw + jitterYaw,
        pitchDeg: p.pitch + jitterPitch,
        rollDeg: roll,
        diagonalFovDeg: 80.0,
        width: 960,
        height: 720,
        exposureGain: gain,
        exposureOffset: offset,
        noiseSeed: 100 + i,
        noiseAmount: 3,
      );
      frames.add((
        yaw: p.yaw.round(),
        pitch: p.pitch.round(),
        rgba: frame.getBytes(order: img.ChannelOrder.rgba),
        w: frame.width,
        h: frame.height,
      ));
    }

    final projector = StitchProjector(width: w, height: h);
    final sw = Stopwatch()..start();
    for (final f in frames) {
      projector.projectRgba(
        rgba: f.rgba,
        imageWidth: f.w,
        imageHeight: f.h,
        yawDeg: f.yaw.toDouble(),
        pitchDeg: f.pitch.toDouble(),
        rollDeg: 0,
      );
    }
    final projectMs = sw.elapsedMilliseconds;
    final coverage = projector.coverageRatio;
    projector.fillHoles();
    sw.stop();

    final outRgba = projector.snapshotRgba();
    final psnr = _psnr(outRgba, truthRgba);
    // ignore: avoid_print
    print('26 frames @2K: stitch ${sw.elapsedMilliseconds} ms '
        '(project $projectMs ms), coverage=${(coverage * 100).toStringAsFixed(1)}%, '
        'PSNR=${psnr.toStringAsFixed(2)} dB');
    final outImg = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: outRgba.buffer,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    img.Image? truthImg;
    try {
      truthImg = truth;
    } catch (_) {}
    final dir = Directory('.workbuddy/ref');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File('.workbuddy/ref/stitch_test_2k.jpg')
        .writeAsBytesSync(img.encodeJpg(outImg, quality: 90));
    if (truthImg != null) {
      File('.workbuddy/ref/stitch_truth_2k.jpg')
          .writeAsBytesSync(img.encodeJpg(truthImg, quality: 90));
    }

    expect(coverage, greaterThan(0.985));
    expect(psnr, greaterThan(21.0));
    expect(sw.elapsedMilliseconds, lessThan(15000));

    // Verify no black/unfilled holes remain.
    var dark = 0;
    for (var i = 0; i < w * h; i++) {
      if (outRgba[i * 4] + outRgba[i * 4 + 1] + outRgba[i * 4 + 2] < 30) dark++;
    }
    expect(dark / (w * h), lessThan(0.002));
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('4K stitch speed and memory', () {
    const w = 4096, h = 2048;
    final truth = _groundTruth(w, h);
    final rnd = math.Random(3);
    final frames = <({double yaw, double pitch, Uint8List rgba, int w, int h})>[];
    for (final p in _vr26()) {
      final frame = renderPerspectiveFrame(
        truth,
        yawDeg: p.yaw + (rnd.nextDouble() * 2 - 1) * 1.2,
        pitchDeg: p.pitch + (rnd.nextDouble() * 2 - 1) * 1.0,
        rollDeg: (rnd.nextDouble() * 2 - 1) * 1.5,
        width: 1200,
        height: 900,
        exposureGain: 0.9 + rnd.nextDouble() * 0.2,
        exposureOffset: (rnd.nextDouble() * 2 - 1) * 5,
      );
      frames.add((
        yaw: p.yaw,
        pitch: p.pitch,
        rgba: frame.getBytes(order: img.ChannelOrder.rgba),
        w: frame.width,
        h: frame.height,
      ));
    }
    final projector = StitchProjector(width: w, height: h);
    final sw = Stopwatch()..start();
    for (final f in frames) {
      projector.projectRgba(
        rgba: f.rgba,
        imageWidth: f.w,
        imageHeight: f.h,
        yawDeg: f.yaw,
        pitchDeg: f.pitch,
      );
    }
    projector.fillHoles();
    sw.stop();
    // ignore: avoid_print
    print('26 frames @4K: ${sw.elapsedMilliseconds} ms, '
        'coverage=${(projector.coverageRatio * 100).toStringAsFixed(1)}%');
    expect(sw.elapsedMilliseconds, lessThan(60000));
    expect(projector.coverageRatio, greaterThan(0.985));
  }, timeout: const Timeout(Duration(minutes: 4)));
}
