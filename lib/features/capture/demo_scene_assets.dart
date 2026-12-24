import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;

import '../../domain/app_enums.dart';

/// Bundled real-photograph 360° panorama used for demo capture / preview.
const String demoPanoAssetPath = 'assets/demo/showroom.jpg';

final Map<String, Uint8List> _demoJpegCache = {};

/// JPEG bytes of the bundled real-photo demo panorama for [preset].
///
/// `sunset` is the untouched source photograph; `cyberpunk` / `starry` are
/// colour-graded variants generated once on a background isolate.
Future<Uint8List> loadDemoPanoJpeg(CaptureSource preset) async {
  final normalized =
      preset == CaptureSource.camera ? CaptureSource.sunset : preset;
  final cached = _demoJpegCache[normalized.name];
  if (cached != null) return cached;
  final data = await rootBundle.load(demoPanoAssetPath);
  final raw = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  final Uint8List bytes;
  if (normalized == CaptureSource.sunset) {
    bytes = Uint8List.fromList(raw);
  } else {
    bytes = await compute(
      gradeDemoJpeg,
      (Uint8List.fromList(raw), normalized.name),
    );
  }
  _demoJpegCache[normalized.name] = bytes;
  return bytes;
}

/// Top-level (isolate friendly) colour grading for demo presets.
Uint8List gradeDemoJpeg((Uint8List, String) args) {
  final (jpeg, preset) = args;
  final decoded = img.decodeJpg(jpeg);
  if (decoded == null) return jpeg;
  final bytes = Uint8List.fromList(decoded.getBytes(order: img.ChannelOrder.rgba));
  final count = bytes.length ~/ 4;
  for (var i = 0; i < count; i++) {
    final o = i * 4;
    final r = bytes[o].toDouble();
    final g = bytes[o + 1].toDouble();
    final b = bytes[o + 2].toDouble();
    double nr, ng, nb;
    if (preset == 'cyberpunk') {
      nr = 0.98 * r + 0.10 * b + 4;
      ng = 0.72 * g + 0.16 * b + 2;
      nb = 0.62 * b + 0.34 * r + 34;
    } else if (preset == 'starry') {
      nr = 0.42 * r + 0.20 * g + 6;
      ng = 0.48 * g + 0.18 * r + 10;
      nb = 0.72 * b + 0.22 * r + 30;
    } else {
      continue;
    }
    bytes[o] = nr.round().clamp(0, 255);
    bytes[o + 1] = ng.round().clamp(0, 255);
    bytes[o + 2] = nb.round().clamp(0, 255);
  }
  final graded = img.Image.fromBytes(
    width: decoded.width,
    height: decoded.height,
    bytes: bytes.buffer,
    bytesOffset: bytes.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  return Uint8List.fromList(img.encodeJpg(graded, quality: 92));
}
