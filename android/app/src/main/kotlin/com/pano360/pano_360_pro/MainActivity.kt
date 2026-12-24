package com.pano360.pano_360_pro

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.math.atan
import kotlin.math.hypot

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "pano360/camera_fov",
        ).setMethodCallHandler { call, result ->
            if (call.method != "diagonalFovDeg") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val cameraId = call.argument<String>("cameraId")
            if (cameraId.isNullOrBlank()) {
                result.success(null)
                return@setMethodCallHandler
            }
            result.success(readDiagonalFovDeg(cameraId))
        }
    }

    private fun readDiagonalFovDeg(cameraId: String): Double? {
        return try {
            val manager = getSystemService(Context.CAMERA_SERVICE) as CameraManager
            val chars = manager.getCameraCharacteristics(cameraId)
            val focals = chars.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)
            val sensor = chars.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
            val focal = focals?.firstOrNull() ?: return null
            if (sensor == null || focal <= 0f) return null
            val diagonalMm = hypot(sensor.width.toDouble(), sensor.height.toDouble())
            Math.toDegrees(2.0 * atan(diagonalMm / (2.0 * focal.toDouble())))
        } catch (_: Exception) {
            null
        }
    }
}
