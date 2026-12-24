import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../core/constants.dart';

const _channel = MethodChannel('pano360/camera_fov');

/// Diagonal field of view of [camera], in degrees.
///
/// Android reads Camera2 physical sensor size and focal length. Other
/// platforms fall back to the typical phone main-camera estimate.
Future<double> resolveCameraDiagonalFovDeg(CameraDescription camera) async {
  if (!kIsWeb && Platform.isAndroid) {
    try {
      final value = await _channel.invokeMethod<dynamic>(
        'diagonalFovDeg',
        {'cameraId': camera.name},
      );
      final fov = (value as num?)?.toDouble();
      if (fov != null && fov >= 40 && fov <= 140) return fov;
    } catch (_) {
      // Fall through to the default estimate.
    }
  }
  return PanoConstants.cameraDiagonalFovDeg;
}
