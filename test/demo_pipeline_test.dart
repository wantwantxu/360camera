import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:pano_360_pro/core/constants.dart';
import 'package:pano_360_pro/domain/capture_matrix.dart';
import 'package:pano_360_pro/features/capture/pano_frame_renderer.dart';
import 'package:pano_360_pro/features/capture/stitch_projector.dart';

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
  return 10 * math.log(1.0 / mse) / math.ln10 +
      10 * math.log(255 * 255) / math.ln10;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('demo capture: 26 jittered photo frames stitch back to the source',
      () async {
    final jpeg = File('assets/demo/showroom.jpg').readAsBytesSync();
    final truth = img.decodeJpg(jpeg)!;
    expect(truth.width, 4096);
    expect(truth.height, 2048);
    final truthRgba = truth.getBytes(order: img.ChannelOrder.rgba);

    const w = 4096, h = 2048;
    // Portrait 3:4 frames like a phone held upright (same as PanoSession).
    const fw = 960, fh = 1280;
    final pts = createVrCapturePoints();
    final projector = StitchProjector(width: w, height: h);

    void project(double yaw, double pitch, int seed, {required bool anchor}) {
      final rnd = math.Random(seed ^ ((projector.frameCount + 1) * 7919));
      final jitterYaw = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 1.6;
      final jitterPitch = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 1.2;
      final roll = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 2.0;
      final gain = anchor ? 1.0 : 0.92 + rnd.nextDouble() * 0.14;
      final offset = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 4.0;
      final frame = renderPerspectiveFrame(
        truth,
        yawDeg: yaw + jitterYaw,
        pitchDeg: pitch + jitterPitch,
        rollDeg: roll,
        diagonalFovDeg: PanoConstants.cameraDiagonalFovDeg,
        width: fw,
        height: fh,
        exposureGain: gain,
        exposureOffset: offset,
        noiseSeed: 500 + projector.frameCount + 1,
        noiseAmount: anchor ? 0 : 3,
      );
      projector.projectRgba(
        rgba: frame.getBytes(order: img.ChannelOrder.rgba),
        imageWidth: fw,
        imageHeight: fh,
        yawDeg: yaw,
        pitchDeg: pitch,
        rollDeg: 0,
      );
    }

    final sw = Stopwatch()..start();
    for (var i = 0; i < pts.length; i++) {
      final p = pts[i];
      project(p.yaw, p.pitch, p.id.hashCode, anchor: i == 0);
    }
    final coverage = projector.coverageRatio;
    final fullCoverage = projector.coverageRatio;
    projector.fillHoles();
    sw.stop();

    final outRgba = projector.snapshotRgba();
    final psnr = _psnr(outRgba, truthRgba);
    final outImg = img.Image.fromBytes(
      width: w,
      height: h,
      bytes: outRgba.buffer,
      bytesOffset: outRgba.offsetInBytes,
      numChannels: 4,
      order: img.ChannelOrder.rgba,
    );
    // Resolution-insensitive check: the frames only sample ~2.8K of real
    // detail, so compare a 512-wide downsample where resampling blur vanishes.
    final smallOut = img.copyResize(outImg, width: 512, height: 256);
    final smallTruth = img.copyResize(truth, width: 512, height: 256);
    final psnrSmall = _psnr(
      smallOut.getBytes(order: img.ChannelOrder.rgba),
      smallTruth.getBytes(order: img.ChannelOrder.rgba),
    );
    // ignore: avoid_print
    print('demo 26 frames @4K: ${sw.elapsedMilliseconds} ms, '
        'coverage=${(coverage * 100).toStringAsFixed(1)}% -> '
        '${(fullCoverage * 100).toStringAsFixed(1)}%, '
        'PSNR=${psnr.toStringAsFixed(2)} dB (512px: ${psnrSmall.toStringAsFixed(2)} dB)');

    final dir = Directory('.workbuddy/ref');
    if (!dir.existsSync()) dir.createSync(recursive: true);
    File('.workbuddy/ref/demo_stitched_4k.jpg')
        .writeAsBytesSync(img.encodeJpg(outImg, quality: 90));

    expect(coverage, greaterThan(0.93));
    expect(fullCoverage, greaterThan(0.98));
    expect(psnrSmall, greaterThan(20.0));

    var dark = 0;
    for (var i = 0; i < w * h; i++) {
      if (outRgba[i * 4] + outRgba[i * 4 + 1] + outRgba[i * 4 + 2] < 30) dark++;
    }
    expect(dark / (w * h), lessThan(0.002));
  }, timeout: const Timeout(Duration(minutes: 4)));
}
