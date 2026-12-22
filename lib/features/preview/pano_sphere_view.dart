import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/foundation.dart';

import '../../core/constants.dart';
import '../../core/utils/angle_utils.dart';
import '../../domain/app_enums.dart';

/// GPU-accelerated 360° VR panorama viewer powered by a custom GLSL
/// [ui.FragmentShader] (`shaders/pano_viewer.frag`).
///
/// Key quality guarantees:
/// - Full native physical pixel resolution (DPR-aware), 60/120fps on GPU.
/// - Exact rectilinear pinhole perspective (straight architectural lines).
/// - Seamless horizontal wrap-around bilinear sampling (no 360° seam).
/// - 4-tap RGSS anti-aliasing when zoomed out to avoid sawtooth edges.
/// - Stereographic Little Planet mode with full-screen seamless bleed.
/// - Smooth crossfade transitions when switching scenes (never flashes black).
/// - Inertial drag momentum, pinch zoom, mouse-wheel zoom, and double-tap zoom.
class PanoSphereView extends StatefulWidget {
  const PanoSphereView({
    super.key,
    required this.imageBytes,
    required this.lon,
    required this.lat,
    required this.fov,
    required this.view,
    required this.onAttitudeChanged,
    required this.onFovChanged,
    required this.onDragStart,
    required this.onDragEnd,
    this.filterId = ColorFilterId.none,
    this.colorFilter,
    this.interactive = true,
    this.onTap,
  });

  final Uint8List? imageBytes;
  final double lon;
  final double lat;
  final double fov;
  final ProjectionView view;
  final ValueChanged<Offset> onAttitudeChanged;
  final ValueChanged<double> onFovChanged;
  final VoidCallback onDragStart;
  final VoidCallback onDragEnd;
  final ColorFilterId filterId;
  final ColorFilter? colorFilter;
  final bool interactive;
  final VoidCallback? onTap;

  @override
  State<PanoSphereView> createState() => _PanoSphereViewState();
}

class _PanoSphereViewState extends State<PanoSphereView>
    with TickerProviderStateMixin {
  static ui.FragmentProgram? _cachedProgram;
  static Future<ui.FragmentProgram?>? _programLoad;

  ui.FragmentShader? _shader;
  ui.FragmentShader? _prevShader;
  bool _shaderFailed = false;

  ui.Image? _currentImage;
  ui.Image? _prevImage;
  bool _isLoading = false;
  int _loadGen = 0;

  late final AnimationController _fadeCtrl;
  late final AnimationController _zoomCtrl;
  double _zoomFrom = PanoConstants.defaultFov;
  double _zoomTo = PanoConstants.defaultFov;

  // Inertial drag state
  late final Ticker _inertiaTicker;
  Duration? _lastInertiaTick;
  double _velYaw = 0; // deg / sec
  double _velPitch = 0; // deg / sec
  DateTime? _lastDragTime;
  double _lastScale = 1.0;
  int _pointerCount = 0;

  // Software fallback buffer (only used if fragment shader fails to load, e.g. in unit tests).
  ui.Image? _fallbackFrame;
  Uint8List? _fallbackSrcRgba;
  int _fallbackSrcW = 0;
  int _fallbackSrcH = 0;
  int _fallbackGen = 0;

  static Future<ui.FragmentProgram?> _ensureProgram() {
    if (_cachedProgram != null) return Future.value(_cachedProgram);
    return _programLoad ??= ui.FragmentProgram.fromAsset(
      'shaders/pano_viewer.frag',
    ).then<ui.FragmentProgram?>((p) {
      _cachedProgram = p;
      return p;
    }).catchError((Object _) {
      return null;
    });
  }

  @override
  void initState() {
    super.initState();
    _fadeCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 340),
      value: 1,
    )..addListener(() {
        if (mounted) setState(() {});
      })
      ..addStatusListener((status) {
        if (status == AnimationStatus.completed && _prevImage != null) {
          final old = _prevImage;
          _prevImage = null;
          old?.dispose();
        }
      });

    _zoomCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    )..addListener(() {
        final t = Curves.easeOutCubic.transform(_zoomCtrl.value);
        widget.onFovChanged(_zoomFrom + (_zoomTo - _zoomFrom) * t);
      });

    _inertiaTicker = createTicker(_onInertiaTick);
    _initShaderAndLoad();
  }

  Future<void> _initShaderAndLoad() async {
    final program = await _ensureProgram();
    if (!mounted) return;
    if (program != null) {
      _shader = program.fragmentShader();
      _prevShader = program.fragmentShader();
    } else {
      _shaderFailed = true;
    }
    await _loadSource();
  }

  @override
  void didUpdateWidget(covariant PanoSphereView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.imageBytes, widget.imageBytes)) {
      _loadSource();
    } else if (_shaderFailed &&
        (oldWidget.lon != widget.lon ||
            oldWidget.lat != widget.lat ||
            oldWidget.fov != widget.fov ||
            oldWidget.view != widget.view)) {
      _scheduleFallbackRender();
    }
  }

  Future<void> _loadSource() async {
    final bytes = widget.imageBytes;
    final gen = ++_loadGen;
    if (bytes == null || bytes.isEmpty) {
      setState(() {
        _currentImage?.dispose();
        _prevImage?.dispose();
        _currentImage = null;
        _prevImage = null;
        _isLoading = false;
      });
      return;
    }

    setState(() => _isLoading = _currentImage == null);

    ui.Codec? codec;
    ui.Image? decoded;
    try {
      codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      decoded = frame.image;
      // Guard against absurdly huge textures exceeding typical mobile GPU limits (8192).
      if (decoded.width > 4096) {
        decoded.dispose();
        codec.dispose();
        codec = await ui.instantiateImageCodec(bytes, targetWidth: 4096);
        final resized = await codec.getNextFrame();
        decoded = resized.image;
      }
    } catch (_) {
      decoded?.dispose();
      codec?.dispose();
      if (mounted && gen == _loadGen) {
        setState(() => _isLoading = false);
      }
      return;
    } finally {
      codec?.dispose();
    }

    if (!mounted || gen != _loadGen) {
      decoded.dispose();
      return;
    }

    if (_shaderFailed) {
      final data = await decoded.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (!mounted || gen != _loadGen) {
        decoded.dispose();
        return;
      }
      _currentImage?.dispose();
      _currentImage = decoded;
      _fallbackSrcRgba = data?.buffer.asUint8List();
      _fallbackSrcW = decoded.width;
      _fallbackSrcH = decoded.height;
      setState(() => _isLoading = false);
      _scheduleFallbackRender();
      return;
    }

    // Crossfade smoothly from previous scene instead of cutting to black.
    final oldPrev = _prevImage;
    _prevImage = _currentImage;
    _currentImage = decoded;
    if (oldPrev != null && !identical(oldPrev, _prevImage)) {
      oldPrev.dispose();
    }

    setState(() => _isLoading = false);
    if (_prevImage != null) {
      _fadeCtrl.forward(from: 0);
    } else {
      _fadeCtrl.value = 1;
    }
  }

  void _stopInertia() {
    if (_inertiaTicker.isActive) {
      _inertiaTicker.stop();
    }
    _lastInertiaTick = null;
  }

  void _onInertiaTick(Duration elapsed) {
    final prev = _lastInertiaTick;
    _lastInertiaTick = elapsed;
    if (prev == null) return;
    final dt = (elapsed - prev).inMicroseconds / 1e6;
    if (dt <= 0 || dt > 0.1) return;

    // Exponential friction decay matching natural VR panning feel.
    final decay = math.exp(-5.0 * dt);
    _velYaw *= decay;
    _velPitch *= decay;

    if (_velYaw.abs() < 0.8 && _velPitch.abs() < 0.8) {
      _velYaw = 0;
      _velPitch = 0;
      _stopInertia();
      return;
    }

    widget.onAttitudeChanged(Offset(_velYaw * dt, _velPitch * dt));
  }

  void _handleScaleStart(ScaleStartDetails details) {
    _stopInertia();
    _zoomCtrl.stop();
    _pointerCount = details.pointerCount;
    _lastScale = 1.0;
    _velYaw = 0;
    _velPitch = 0;
    _lastDragTime = DateTime.now();
    widget.onDragStart();
  }

  void _handleScaleUpdate(ScaleUpdateDetails details, Size viewport) {
    if (details.pointerCount >= 2 || _pointerCount >= 2) {
      if (_pointerCount < 2) {
        _lastScale = details.scale == 0 ? 1.0 : details.scale;
      }
      _pointerCount = math.max(_pointerCount, details.pointerCount);
      final deltaScale = _lastScale == 0 ? 1.0 : details.scale / _lastScale;
      _lastScale = details.scale == 0 ? 1.0 : details.scale;
      if ((deltaScale - 1.0).abs() > 0.0005) {
        final maxFov = widget.view == ProjectionView.planet
            ? 120.0
            : PanoConstants.maxFov;
        final minFov = widget.view == ProjectionView.planet
            ? 45.0
            : PanoConstants.minFov;
        widget.onFovChanged((widget.fov / deltaScale).clamp(minFov, maxFov));
      }
      return;
    }

    final h = math.max(viewport.height, 1.0);
    // 1:1 angular drag sensitivity locked to current vertical FOV.
    final degPerPx = widget.fov / h;
    final dYaw = -details.focalPointDelta.dx * degPerPx;
    final dPitch = details.focalPointDelta.dy * degPerPx;

    final now = DateTime.now();
    final dt = _lastDragTime == null
        ? 0.016
        : (now.difference(_lastDragTime!).inMicroseconds / 1e6).clamp(0.004, 0.08);
    _lastDragTime = now;

    // Low-pass smooth velocity for clean fling momentum.
    final instYaw = dYaw / dt;
    final instPitch = dPitch / dt;
    _velYaw = _velYaw * 0.45 + instYaw * 0.55;
    _velPitch = _velPitch * 0.45 + instPitch * 0.55;

    widget.onAttitudeChanged(Offset(dYaw, dPitch));
  }

  void _handleScaleEnd(ScaleEndDetails details) {
    final wasMulti = _pointerCount >= 2;
    _pointerCount = 0;
    widget.onDragEnd();

    if (wasMulti || widget.view == ProjectionView.planet) {
      _velYaw = 0;
      _velPitch = 0;
      return;
    }

    // Clamp peak fling velocity so panning stays controlled and smooth.
    _velYaw = _velYaw.clamp(-240.0, 240.0);
    _velPitch = _velPitch.clamp(-160.0, 160.0);

    if (_velYaw.abs() > 12.0 || _velPitch.abs() > 12.0) {
      _lastInertiaTick = null;
      _inertiaTicker.start();
    }
  }

  void _handleDoubleTap() {
    if (!widget.interactive) return;
    _stopInertia();
    _zoomFrom = widget.fov;
    if (widget.view == ProjectionView.planet) {
      _zoomTo = widget.fov < 78 ? 96.0 : 62.0;
    } else {
      _zoomTo = widget.fov < 60 ? PanoConstants.defaultFov : 46.0;
    }
    _zoomCtrl.forward(from: 0);
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (!widget.interactive || event is! PointerScrollEvent) return;
    _stopInertia();
    _zoomCtrl.stop();
    final minFov = widget.view == ProjectionView.planet
        ? 45.0
        : PanoConstants.minFov;
    final maxFov = widget.view == ProjectionView.planet
        ? 120.0
        : PanoConstants.maxFov;
    final next = (widget.fov + event.scrollDelta.dy * 0.045).clamp(minFov, maxFov);
    widget.onFovChanged(next);
  }

  void _scheduleFallbackRender() {
    if (!mounted || _fallbackSrcRgba == null) return;
    final gen = ++_fallbackGen;
    final size = MediaQuery.maybeSizeOf(context) ?? const Size(390, 844);
    final rw = math.max(240, (size.width * 0.75).round());
    final rh = math.max(160, (size.height * 0.75).round());
    final args = _FallbackRenderArgs(
      src: _fallbackSrcRgba!,
      srcW: _fallbackSrcW,
      srcH: _fallbackSrcH,
      outW: rw,
      outH: rh,
      lon: widget.lon,
      lat: widget.lat,
      fov: widget.fov,
      planet: widget.view == ProjectionView.planet,
    );
    compute(_renderFallbackEquirect, args).then((rgba) async {
      if (!mounted || gen != _fallbackGen || rgba == null) return;
      final completer = Completer<ui.Image>();
      ui.decodeImageFromPixels(
        rgba,
        args.outW,
        args.outH,
        ui.PixelFormat.rgba8888,
        completer.complete,
      );
      final image = await completer.future;
      if (!mounted || gen != _fallbackGen) {
        image.dispose();
        return;
      }
      final old = _fallbackFrame;
      setState(() => _fallbackFrame = image);
      old?.dispose();
    });
  }

  @override
  void dispose() {
    _inertiaTicker.dispose();
    _fadeCtrl.dispose();
    _zoomCtrl.dispose();
    _currentImage?.dispose();
    _prevImage?.dispose();
    _fallbackFrame?.dispose();
    _shader?.dispose();
    _prevShader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final filterIndex = widget.filterId.index.toDouble();

    return LayoutBuilder(
      builder: (context, constraints) {
        final viewport = Size(
          constraints.maxWidth.isFinite ? constraints.maxWidth : 390,
          constraints.maxHeight.isFinite ? constraints.maxHeight : 844,
        );

        Widget content;
        if (_currentImage == null) {
          content = ColoredBox(
            color: const Color(0xFF09090B),
            child: Center(
              child: _isLoading
                  ? const SizedBox(
                      width: 34,
                      height: 34,
                      child: CircularProgressIndicator(
                        color: Color(0xFFF59E0B),
                        strokeWidth: 2.5,
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
          );
        } else if (!_shaderFailed && _shader != null) {
          content = RepaintBoundary(
            child: ColoredBox(
              color: const Color(0xFF09090B),
              child: CustomPaint(
                size: viewport,
                painter: _PanoShaderPainter(
                  shader: _shader!,
                  prevShader: _prevShader,
                  image: _currentImage!,
                  prevImage: _prevImage,
                  fade: _fadeCtrl.value,
                  lon: widget.lon,
                  lat: widget.lat,
                  fov: widget.fov,
                  planet: widget.view == ProjectionView.planet,
                  filterIndex: filterIndex,
                  dpr: dpr,
                ),
              ),
            ),
          );
        } else {
          Widget fallback = ColoredBox(
            color: const Color(0xFF09090B),
            child: _fallbackFrame == null
                ? const Center(
                    child: CircularProgressIndicator(
                      color: Color(0xFFF59E0B),
                      strokeWidth: 2.5,
                    ),
                  )
                : RawImage(
                    image: _fallbackFrame,
                    fit: BoxFit.cover,
                    width: double.infinity,
                    height: double.infinity,
                    filterQuality: FilterQuality.medium,
                  ),
          );
          if (widget.colorFilter != null) {
            fallback = ColorFiltered(
              colorFilter: widget.colorFilter!,
              child: fallback,
            );
          }
          content = fallback;
        }

        if (!widget.interactive) return content;

        return Listener(
          onPointerSignal: _handlePointerSignal,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            onDoubleTap: _handleDoubleTap,
            onScaleStart: _handleScaleStart,
            onScaleUpdate: (d) => _handleScaleUpdate(d, viewport),
            onScaleEnd: _handleScaleEnd,
            child: content,
          ),
        );
      },
    );
  }
}

class _PanoShaderPainter extends CustomPainter {
  _PanoShaderPainter({
    required this.shader,
    required this.prevShader,
    required this.image,
    required this.prevImage,
    required this.fade,
    required this.lon,
    required this.lat,
    required this.fov,
    required this.planet,
    required this.filterIndex,
    required this.dpr,
  });

  final ui.FragmentShader shader;
  final ui.FragmentShader? prevShader;
  final ui.Image image;
  final ui.Image? prevImage;
  final double fade;
  final double lon;
  final double lat;
  final double fov;
  final bool planet;
  final double filterIndex;
  final double dpr;

  void _configure(ui.FragmentShader s, ui.Image img, Size size, double alpha) {
    final fovDeg = planet ? math.min(fov * 1.15, 130.0) : fov;
    final yawRad = degToRad(lon);
    final pitchRad = degToRad(lat);
    final fovYRad = degToRad(fovDeg);

    s
      ..setFloat(0, size.width)
      ..setFloat(1, size.height)
      ..setFloat(2, img.width.toDouble())
      ..setFloat(3, img.height.toDouble())
      ..setFloat(4, yawRad)
      ..setFloat(5, pitchRad)
      ..setFloat(6, fovYRad)
      ..setFloat(7, planet ? 1.0 : 0.0)
      ..setFloat(8, alpha)
      ..setFloat(9, filterIndex)
      ..setFloat(10, dpr)
      ..setImageSampler(0, img);
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final rect = Offset.zero & size;

    if (prevImage != null && prevShader != null && fade < 0.999) {
      _configure(prevShader!, prevImage!, size, 1.0);
      canvas.drawRect(rect, Paint()..shader = prevShader);

      _configure(shader, image, size, Curves.easeInOut.transform(fade));
      canvas.drawRect(rect, Paint()..shader = shader);
    } else {
      _configure(shader, image, size, 1.0);
      canvas.drawRect(rect, Paint()..shader = shader);
    }
  }

  @override
  bool shouldRepaint(covariant _PanoShaderPainter oldDelegate) {
    return oldDelegate.lon != lon ||
        oldDelegate.lat != lat ||
        oldDelegate.fov != fov ||
        oldDelegate.planet != planet ||
        oldDelegate.filterIndex != filterIndex ||
        oldDelegate.image != image ||
        oldDelegate.prevImage != prevImage ||
        oldDelegate.fade != fade ||
        oldDelegate.dpr != dpr;
  }
}

class _FallbackRenderArgs {
  const _FallbackRenderArgs({
    required this.src,
    required this.srcW,
    required this.srcH,
    required this.outW,
    required this.outH,
    required this.lon,
    required this.lat,
    required this.fov,
    required this.planet,
  });

  final Uint8List src;
  final int srcW;
  final int srcH;
  final int outW;
  final int outH;
  final double lon;
  final double lat;
  final double fov;
  final bool planet;
}

/// CPU fallback using the same fixed rectilinear / stereographic math and
/// seam-free bilinear interpolation (only used when FragmentShader is unavailable).
Uint8List? _renderFallbackEquirect(_FallbackRenderArgs a) {
  final src = a.src;
  if (a.srcW <= 0 || a.srcH <= 0) return null;

  final out = Uint8List(a.outW * a.outH * 4);
  final aspect = a.outW / math.max(a.outH, 1);
  final fovDeg = (a.planet ? math.min(a.fov * 1.15, 130.0) : a.fov).clamp(25.0, 135.0);
  final fovY = degToRad(fovDeg);
  final halfH = math.tan(fovY * 0.5);
  final halfW = halfH * aspect;
  final yaw0 = degToRad(a.lon);
  final pitch0 = degToRad(a.lat);
  final cp = math.cos(pitch0);
  final sp = math.sin(pitch0);
  final cy = math.cos(yaw0);
  final sy = math.sin(yaw0);
  final planetScale = math.tan(fovY * 0.5) * 1.15;

  for (var y = 0; y < a.outH; y++) {
    final ny = (y + 0.5) / a.outH * 2 - 1;
    for (var x = 0; x < a.outW; x++) {
      final nx = (x + 0.5) / a.outW * 2 - 1;
      double dx;
      double dy;
      double dz;

      if (a.planet) {
        final sx = nx * aspect;
        final sy2 = -ny;
        final r2 = (sx * sx + sy2 * sy2) * planetScale * planetScale;
        final denom = 1.0 + r2;
        dx = 2.0 * sx * planetScale / denom;
        dy = (r2 - 1.0) / denom;
        dz = -2.0 * sy2 * planetScale / denom;
      } else {
        final rx = nx * halfW;
        final ry = -ny * halfH;
        const rz = 1.0;
        final len = math.sqrt(rx * rx + ry * ry + rz * rz);
        final ndx = rx / len;
        final ndy = ry / len;
        final ndz = rz / len;
        // Positive pitch tilts up toward zenith.
        dx = ndx;
        dy = ndy * cp + ndz * sp;
        dz = -ndy * sp + ndz * cp;
      }

      final wx = dx * cy + dz * sy;
      final wz = -dx * sy + dz * cy;

      final theta = math.atan2(wx, wz);
      final phi = math.asin(dy.clamp(-1.0, 1.0));
      var u = (theta / (2 * math.pi)) % 1.0;
      if (u < 0) u += 1.0;
      final v = (0.5 - phi / math.pi).clamp(0.0, 1.0);

      // Seam-free bilinear sample
      final fx = u * a.srcW - 0.5;
      final fy = v * a.srcH - 0.5;
      final ix0 = ((fx.floor() % a.srcW) + a.srcW) % a.srcW;
      final ix1 = (ix0 + 1) % a.srcW;
      final iy0 = fy.floor().clamp(0, a.srcH - 1);
      final iy1 = (iy0 + 1).clamp(0, a.srcH - 1);
      final tx = fx - fx.floor();
      final ty = fy - fy.floor();

      final i00 = (iy0 * a.srcW + ix0) * 4;
      final i10 = (iy0 * a.srcW + ix1) * 4;
      final i01 = (iy1 * a.srcW + ix0) * 4;
      final i11 = (iy1 * a.srcW + ix1) * 4;

      final oi = (y * a.outW + x) * 4;
      for (var c = 0; c < 3; c++) {
        final top = src[i00 + c] + (src[i10 + c] - src[i00 + c]) * tx;
        final bot = src[i01 + c] + (src[i11 + c] - src[i01 + c]) * tx;
        out[oi + c] = (top + (bot - top) * ty).round().clamp(0, 255);
      }
      out[oi + 3] = 255;
    }
  }
  return out;
}
