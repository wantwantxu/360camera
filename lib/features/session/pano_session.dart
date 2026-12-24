import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:camera/camera.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:uuid/uuid.dart';

import '../../core/constants.dart';
import '../../core/utils/angle_utils.dart';
import '../../data/gallery_repository.dart';
import '../../data/tour_repository.dart';
import '../../domain/app_enums.dart';
import '../../domain/capture_matrix.dart';
import '../../domain/capture_point.dart';
import '../../domain/export_options.dart';
import '../../domain/pano_work.dart';
import '../../domain/vr_tour.dart';
import '../capture/camera_fov.dart';
import '../capture/camera_frame_decoder.dart';
import '../capture/demo_scene_assets.dart';
import '../capture/pano_frame_renderer.dart';
import '../capture/stitch_projector.dart';
import '../capture/stitch_worker.dart';
import '../preview/color_filters.dart';

final panoSessionProvider =
    StateNotifierProvider<PanoSessionNotifier, PanoSessionState>((ref) {
  return PanoSessionNotifier(
    ref.watch(galleryRepositoryProvider),
    ref.watch(tourRepositoryProvider),
  );
});

class PanoSessionState {
  const PanoSessionState({
    this.mode = AppMode.capture,
    this.source = CaptureSource.camera,
    this.points = const [],
    this.yaw = 0,
    this.pitch = 0,
    this.roll = 0,
    this.fov = PanoConstants.defaultFov,
    this.gyroEnabled = true,
    this.autoLockEnabled = true,
    this.lockedTargetId,
    this.lockProgress = 0,
    this.projectionView = ProjectionView.normal,
    this.autoRotate = false,
    this.previewGyroEnabled = false,
    this.previewHudVisible = true,
    this.dollhouseOpen = false,
    this.hotspotEditMode = false,
    this.tour,
    this.activeRoomId,
    this.activeDemoSource = CaptureSource.sunset,
    this.activePreviewWidth = 2048,
    this.activePreviewHeight = 1024,
    this.filter = ColorFilterId.none,
    this.gallery = const [],
    this.activeWorkId,
    this.previewBytes,
    this.isStitching = false,
    this.isExporting = false,
    this.flash = false,
    this.cameraReady = false,
    this.cameraError,
    this.toast,
    this.exportOptions = const ExportOptions(),
    this.nearestGuideText,
  });

  final AppMode mode;
  final CaptureSource source;
  final List<CapturePoint> points;
  final double yaw;
  final double pitch;
  final double roll;
  final double fov;
  final bool gyroEnabled;
  final bool autoLockEnabled;
  final String? lockedTargetId;
  final double lockProgress;
  final ProjectionView projectionView;
  final bool autoRotate;
  final bool previewGyroEnabled;
  final bool previewHudVisible;
  final bool dollhouseOpen;
  final bool hotspotEditMode;
  final VrTour? tour;
  final String? activeRoomId;
  final CaptureSource activeDemoSource;
  final int activePreviewWidth;
  final int activePreviewHeight;
  final ColorFilterId filter;
  final List<PanoWork> gallery;
  final String? activeWorkId;
  final Uint8List? previewBytes;
  final bool isStitching;
  final bool isExporting;
  final bool flash;
  final bool cameraReady;
  final String? cameraError;
  final String? toast;
  final ExportOptions exportOptions;
  final String? nearestGuideText;

  VrRoom? get activeRoom => tour?.findRoom(activeRoomId);

  String get activeSceneTitle {
    final room = activeRoom;
    if (room != null) return room.name;
    return activeWork?.title ?? '${activeDemoSource.label} · 演示';
  }

  int get capturedCount => points.where((e) => e.captured).length;
  int get upperCount => points
      .where(
        (e) =>
            (e.ring == CaptureRing.upper || e.ring == CaptureRing.zenith) &&
            e.captured,
      )
      .length;
  int get midCount =>
      points.where((e) => e.ring == CaptureRing.mid && e.captured).length;
  int get lowerCount => points
      .where(
        (e) =>
            (e.ring == CaptureRing.lower || e.ring == CaptureRing.nadir) &&
            e.captured,
      )
      .length;
  int ringTotal(CaptureRing ring) =>
      points.where((e) => e.ring == ring).length;
  int get upperTotal =>
      ringTotal(CaptureRing.upper) + ringTotal(CaptureRing.zenith);
  int get midTotal => ringTotal(CaptureRing.mid);
  int get lowerTotal =>
      ringTotal(CaptureRing.lower) + ringTotal(CaptureRing.nadir);

  CapturePoint? get nearestUncaptured {
    CapturePoint? best;
    var bestAng = 1e9;
    for (final p in points) {
      if (p.captured) continue;
      final ang = sphericalAngleDeg(yaw, pitch, p.yaw, p.pitch);
      if (ang < bestAng) {
        bestAng = ang;
        best = p;
      }
    }
    return best;
  }

  /// Pole shots tilt the phone past the usual roll gate, so level warnings
  /// are skipped while aiming at zenith/nadir or already looking near a pole.
  bool get polarAimActive {
    if (pitch.abs() >= 65) return true;
    final lockedId = lockedTargetId;
    if (lockedId != null) {
      for (final p in points) {
        if (p.id == lockedId) {
          return p.ring == CaptureRing.zenith || p.ring == CaptureRing.nadir;
        }
      }
    }
    final nearest = nearestUncaptured;
    return nearest != null &&
        (nearest.ring == CaptureRing.zenith || nearest.ring == CaptureRing.nadir);
  }

  bool get rollLevelOk =>
      polarAimActive || roll.abs() <= PanoConstants.rollWarnDeg;

  PanoWork? get activeWork {
    if (activeWorkId == null) return null;
    try {
      return gallery.firstWhere((e) => e.id == activeWorkId);
    } catch (_) {
      return null;
    }
  }

  PanoSessionState copyWith({
    AppMode? mode,
    CaptureSource? source,
    List<CapturePoint>? points,
    double? yaw,
    double? pitch,
    double? roll,
    double? fov,
    bool? gyroEnabled,
    bool? autoLockEnabled,
    Object? lockedTargetId = _sentinel,
    double? lockProgress,
    ProjectionView? projectionView,
    bool? autoRotate,
    bool? previewGyroEnabled,
    bool? previewHudVisible,
    bool? dollhouseOpen,
    bool? hotspotEditMode,
    Object? tour = _sentinel,
    Object? activeRoomId = _sentinel,
    CaptureSource? activeDemoSource,
    int? activePreviewWidth,
    int? activePreviewHeight,
    ColorFilterId? filter,
    List<PanoWork>? gallery,
    Object? activeWorkId = _sentinel,
    Object? previewBytes = _sentinel,
    bool? isStitching,
    bool? isExporting,
    bool? flash,
    bool? cameraReady,
    Object? cameraError = _sentinel,
    Object? toast = _sentinel,
    ExportOptions? exportOptions,
    Object? nearestGuideText = _sentinel,
  }) {
    return PanoSessionState(
      mode: mode ?? this.mode,
      source: source ?? this.source,
      points: points ?? this.points,
      yaw: yaw ?? this.yaw,
      pitch: pitch ?? this.pitch,
      roll: roll ?? this.roll,
      fov: fov ?? this.fov,
      gyroEnabled: gyroEnabled ?? this.gyroEnabled,
      autoLockEnabled: autoLockEnabled ?? this.autoLockEnabled,
      lockedTargetId: identical(lockedTargetId, _sentinel)
          ? this.lockedTargetId
          : lockedTargetId as String?,
      lockProgress: lockProgress ?? this.lockProgress,
      projectionView: projectionView ?? this.projectionView,
      autoRotate: autoRotate ?? this.autoRotate,
      previewGyroEnabled: previewGyroEnabled ?? this.previewGyroEnabled,
      previewHudVisible: previewHudVisible ?? this.previewHudVisible,
      dollhouseOpen: dollhouseOpen ?? this.dollhouseOpen,
      hotspotEditMode: hotspotEditMode ?? this.hotspotEditMode,
      tour: identical(tour, _sentinel) ? this.tour : tour as VrTour?,
      activeRoomId: identical(activeRoomId, _sentinel)
          ? this.activeRoomId
          : activeRoomId as String?,
      activeDemoSource: activeDemoSource ?? this.activeDemoSource,
      activePreviewWidth: activePreviewWidth ?? this.activePreviewWidth,
      activePreviewHeight: activePreviewHeight ?? this.activePreviewHeight,
      filter: filter ?? this.filter,
      gallery: gallery ?? this.gallery,
      activeWorkId: identical(activeWorkId, _sentinel)
          ? this.activeWorkId
          : activeWorkId as String?,
      previewBytes: identical(previewBytes, _sentinel)
          ? this.previewBytes
          : previewBytes as Uint8List?,
      isStitching: isStitching ?? this.isStitching,
      isExporting: isExporting ?? this.isExporting,
      flash: flash ?? this.flash,
      cameraReady: cameraReady ?? this.cameraReady,
      cameraError: identical(cameraError, _sentinel)
          ? this.cameraError
          : cameraError as String?,
      toast: identical(toast, _sentinel) ? this.toast : toast as String?,
      exportOptions: exportOptions ?? this.exportOptions,
      nearestGuideText: identical(nearestGuideText, _sentinel)
          ? this.nearestGuideText
          : nearestGuideText as String?,
    );
  }
}

const _sentinel = Object();

class PanoSessionNotifier extends StateNotifier<PanoSessionState> {
  PanoSessionNotifier(this._galleryRepo, this._tourRepo)
      : super(PanoSessionState(points: createVrCapturePoints())) {
    _init();
  }

  final GalleryRepository _galleryRepo;
  final TourRepository _tourRepo;
  final _uuid = const Uuid();
  final stitcher = StitchProjector();
  StitchWorker? _worker;
  double _cameraDiagonalFovDeg = PanoConstants.cameraDiagonalFovDeg;
  bool _capturing = false;
  bool _cameraAeAfLocked = false;
  double _attitudeRateDps = 0;
  double? _rateYaw;
  double? _ratePitch;
  DateTime? _rateTs;

  CameraController? cameraController;
  StreamSubscription<GyroscopeEvent>? _gyroSub;
  StreamSubscription<AccelerometerEvent>? _accSub;
  Timer? _tick;
  Timer? _toastTimer;
  Timer? _flashTimer;
  DateTime? _lockStart;
  String? _aligningId;
  DateTime? _lastGyroTs;
  AccelerometerEvent? _lastAcc;
  bool _userDragging = false;
  final Map<CaptureSource, _DemoEquirect> _demoEquirect = {};
  int _demoFrameCounter = 0;

  Future<void> _init() async {
    try {
      _worker = await StitchWorker.spawn();
    } catch (_) {
      _worker = null;
    }
    final works = await _galleryRepo.loadAll();
    final tour = await _tourRepo.loadActiveTour();
    final firstRoom = tour.rooms.isNotEmpty ? tour.rooms.first : null;
    Uint8List? preview;
    String? activeId;
    var pW = 2048;
    var pH = 1024;
    if (works.isNotEmpty) {
      activeId = works.first.id;
      pW = works.first.width;
      pH = works.first.height;
      final f = File(works.first.imagePath);
      if (await f.exists()) preview = await f.readAsBytes();
    } else {
      final preset = firstRoom?.demoSource ?? CaptureSource.sunset;
      final generated = await _loadDemoJpeg(preset);
      preview = generated;
    }
    state = state.copyWith(
      gallery: works,
      tour: tour,
      activeRoomId: firstRoom?.id,
      activeWorkId: activeId,
      previewBytes: preview,
      activePreviewWidth: pW,
      activePreviewHeight: pH,
      yaw: firstRoom?.defaultYaw ?? 180.0,
      pitch: firstRoom?.defaultPitch ?? 0.0,
      fov: PanoConstants.defaultFov,
    );
    _tick = Timer.periodic(const Duration(milliseconds: 33), (_) => _onTick());
    // Capture points are world-fixed; phone attitude drives the reticle.
    _startSensors();
    _prewarmDemo(state.activeDemoSource);
    await initCamera();
  }

  Future<bool> requestPermissions() async {
    final cam = await Permission.camera.request();
    final photos = await Permission.photos.request();
    if (cam.isDenied || cam.isPermanentlyDenied) {
      showToast('需要相机权限才能拍摄全景');
      return false;
    }
    if (photos.isDenied) {
      // Soft fail — export may still use share sheet.
    }
    return cam.isGranted;
  }

  Future<void> initCamera() async {
    try {
      final ok = await requestPermissions();
      if (!ok) {
        state = state.copyWith(
          cameraReady: false,
          cameraError: '相机权限未授予',
          source: CaptureSource.sunset,
        );
        return;
      }
      final cameras = await availableCameras();
      if (cameras.isEmpty) {
        state = state.copyWith(
          cameraReady: false,
          cameraError: '未检测到摄像头',
          source: CaptureSource.sunset,
        );
        return;
      }
      final back = cameras.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cameras.first,
      );
      await cameraController?.dispose();
      final controller = CameraController(
        back,
        ResolutionPreset.max,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.jpeg,
      );
      await controller.initialize();
      cameraController = controller;
      _cameraDiagonalFovDeg = await resolveCameraDiagonalFovDeg(back);
      await _unlockCameraAeAf();
      state = state.copyWith(
        cameraReady: true,
        cameraError: null,
        source: CaptureSource.camera,
      );
    } catch (e) {
      state = state.copyWith(
        cameraReady: false,
        cameraError: '相机初始化失败: $e',
        source: CaptureSource.sunset,
      );
    }
  }

  void setMode(AppMode mode) {
    if (mode == AppMode.preview) {
      state = state.copyWith(
        mode: mode,
        autoRotate: false,
        previewHudVisible: true,
        pitch: clampPitch(state.pitch.clamp(-35.0, 35.0)),
      );
      if (!state.previewGyroEnabled) {
        _lastGyroTs = null;
      }
    } else {
      state = state.copyWith(mode: mode);
      if (state.gyroEnabled) {
        _startSensors();
        _recalibrateAttitude(keepYaw: true);
      }
    }
  }

  void setSource(CaptureSource source) {
    state = state.copyWith(source: source);
    if (source == CaptureSource.camera && !(cameraController?.value.isInitialized ?? false)) {
      initCamera();
    } else if (source != CaptureSource.camera) {
      _prewarmDemo(source);
    }
  }

  void toggleGyro() {
    final next = !state.gyroEnabled;
    state = state.copyWith(gyroEnabled: next);
    if (next) {
      _startSensors();
      _recalibrateAttitude(keepYaw: true);
      showToast('点位已锚定，请移动手机对准');
    } else {
      if (!state.previewGyroEnabled) _stopSensors();
      showToast('已切换为虚拟云台（拖拽对准）');
    }
  }

  void toggleAutoLock() {
    state = state.copyWith(
      autoLockEnabled: !state.autoLockEnabled,
      lockProgress: 0,
      lockedTargetId: null,
    );
    _lockStart = null;
    _aligningId = null;
  }

  // Only read sensors when the ACTIVE mode explicitly wants gyro tracking!
  // Previously capture's default gyroEnabled=true kept overwriting preview yaw/pitch.
  bool get _sensorsWanted =>
      (state.mode == AppMode.capture && state.gyroEnabled) ||
      (state.mode == AppMode.preview && state.previewGyroEnabled);

  void _startSensors() {
    _gyroSub?.cancel();
    _accSub?.cancel();
    _lastGyroTs = null;
    _accSub = accelerometerEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen((e) {
      _lastAcc = e;
      // Seed pitch/roll before first gyro sample.
      if (_lastGyroTs == null && _sensorsWanted) {
        _applyGravityAttitude(blend: 1);
      }
    });
    _gyroSub = gyroscopeEventStream(
      samplingPeriod: SensorInterval.gameInterval,
    ).listen(_onGyro);
  }

  void _stopSensors() {
    _gyroSub?.cancel();
    _accSub?.cancel();
    _gyroSub = null;
    _accSub = null;
    _lastGyroTs = null;
  }

  /// World-frame capture points stay fixed; only phone attitude updates.
  void _onGyro(GyroscopeEvent e) {
    if (!_sensorsWanted) return;

    final prev = _lastGyroTs;
    _lastGyroTs = e.timestamp;
    if (prev == null) return;
    final dt = e.timestamp.difference(prev).inMicroseconds / 1e6;
    if (dt <= 0 || dt > 0.25) return;

    // Portrait + rear camera: pan ≈ −Y, tilt ≈ +X (device coords).
    final yaw = normalizeDeg360(state.yaw + (-radToDeg(e.y) * dt));
    final pitch = clampPitch(state.pitch + (radToDeg(e.x) * dt));
    final roll = state.roll + (radToDeg(e.z) * dt);

    state = state.copyWith(yaw: yaw, pitch: pitch, roll: roll);
    _applyGravityAttitude(blend: 0.12);
    _updateAttitudeRate();
  }

  void _updateAttitudeRate() {
    final now = DateTime.now();
    final prevTs = _rateTs;
    final prevYaw = _rateYaw;
    final prevPitch = _ratePitch;
    _rateTs = now;
    _rateYaw = state.yaw;
    _ratePitch = state.pitch;
    if (prevTs == null || prevYaw == null || prevPitch == null) {
      _attitudeRateDps = 0;
      return;
    }
    final dt = now.difference(prevTs).inMicroseconds / 1e6;
    if (dt <= 0 || dt > 0.25) return;
    final dy = normalizeDeg180(state.yaw - prevYaw);
    final dp = state.pitch - prevPitch;
    _attitudeRateDps = math.sqrt(dy * dy + dp * dp) / dt;
  }

  void _applyGravityAttitude({required double blend}) {
    final acc = _lastAcc;
    if (acc == null) return;
    final accPitch =
        radToDeg(math.atan2(-acc.y, math.sqrt(acc.x * acc.x + acc.z * acc.z)));
    final accRoll = radToDeg(math.atan2(acc.x, acc.z));
    final t = blend.clamp(0.0, 1.0);
    state = state.copyWith(
      pitch: clampPitch(state.pitch * (1 - t) + accPitch * t),
      roll: state.roll * (1 - t) + accRoll * t,
    );
  }

  void _recalibrateAttitude({bool keepYaw = false}) {
    _lastGyroTs = null;
    if (!keepYaw) {
      state = state.copyWith(yaw: 0);
    }
    _applyGravityAttitude(blend: 1);
  }

  void beginDrag() {
    // Only block drag during world-locked capture gyro; preview drag always works.
    if (state.mode == AppMode.capture && state.gyroEnabled) return;
    _userDragging = true;
  }

  void endDrag() => _userDragging = false;

  void resetPreviewView() {
    state = state.copyWith(
      yaw: 180.0,
      pitch: 0.0,
      fov: PanoConstants.defaultFov,
      projectionView: ProjectionView.normal,
    );
  }

  void togglePreviewHud() {
    state = state.copyWith(previewHudVisible: !state.previewHudVisible);
  }

  void toggleDollhouse() {
    state = state.copyWith(dollhouseOpen: !state.dollhouseOpen);
  }

  void closeDollhouse() {
    if (state.dollhouseOpen) {
      state = state.copyWith(dollhouseOpen: false);
    }
  }

  void toggleHotspotEditMode() {
    final next = !state.hotspotEditMode;
    state = state.copyWith(hotspotEditMode: next);
    showToast(next ? '热点编辑：对准门口点「+」放置，点击现有热点删除' : '已退出热点编辑');
  }

  /// Opens a room inside the multi-room tour. When triggered via a doorway
  /// hotspot, runs a quick zoom-in fly-through before crossfading smoothly.
  Future<void> openRoom(VrRoom room, {VrHotspot? viaHotspot}) async {
    if (viaHotspot != null) {
      // Subtle fly-through look & zoom-in toward the doorway.
      final targetYaw = viaHotspot.yaw;
      final targetPitch = viaHotspot.pitch;
      final startYaw = state.yaw;
      final startPitch = state.pitch;
      final startFov = state.fov;
      final dYaw = normalizeDeg180(targetYaw - startYaw);
      const steps = 6;
      for (var i = 1; i <= steps; i++) {
        final t = i / steps;
        state = state.copyWith(
          yaw: normalizeDeg360(startYaw + dYaw * t),
          pitch: clampPitch(startPitch + (targetPitch - startPitch) * t),
          fov: (startFov + (42.0 - startFov) * t).clamp(35.0, 105.0),
        );
        await Future<void>.delayed(const Duration(milliseconds: 24));
      }
    }

    Uint8List? bytes;
    String? workId;
    var pW = 2048;
    var pH = 1024;
    if (room.workId != null) {
      for (final w in state.gallery) {
        if (w.id == room.workId) {
          final f = File(w.imagePath);
          if (await f.exists()) {
            bytes = await f.readAsBytes();
            workId = w.id;
            pW = w.width;
            pH = w.height;
          }
          break;
        }
      }
    }

    if (bytes == null) {
      final preset = room.demoSource == CaptureSource.camera
          ? CaptureSource.sunset
          : room.demoSource;
      bytes = await _loadDemoJpeg(preset);
    }

    state = state.copyWith(
      mode: AppMode.preview,
      dollhouseOpen: false,
      activeRoomId: room.id,
      activeWorkId: workId,
      activeDemoSource: room.demoSource,
      previewBytes: bytes,
      activePreviewWidth: pW,
      activePreviewHeight: pH,
      yaw: room.defaultYaw,
      pitch: room.defaultPitch,
      fov: PanoConstants.defaultFov,
      projectionView: ProjectionView.normal,
    );
  }

  Future<void> addHotspotAtCurrentView({
    required String targetRoomId,
    String? label,
    double? yaw,
    double? pitch,
    String? fromRoomId,
  }) async {
    final tour = state.tour;
    final current = fromRoomId != null
        ? tour?.findRoom(fromRoomId)
        : state.activeRoom;
    if (tour == null || current == null) return;
    final target = tour.findRoom(targetRoomId);
    if (target == null) return;

    final hs = VrHotspot(
      id: _uuid.v4(),
      targetRoomId: targetRoomId,
      yaw: yaw ?? state.yaw,
      pitch: pitch ?? state.pitch,
      label: label ?? target.name,
    );
    final updatedRooms = tour.rooms.map((r) {
      if (r.id != current.id) return r;
      return r.copyWith(hotspots: [...r.hotspots, hs]);
    }).toList();
    final updatedTour = tour.copyWith(rooms: updatedRooms);
    state = state.copyWith(tour: updatedTour);
    await _tourRepo.saveTour(updatedTour);
    showToast('已添加前往「${target.name}」的跳转热点');
  }

  Future<void> deleteHotspot(String hotspotId, {String? fromRoomId}) async {
    final tour = state.tour;
    final current = fromRoomId != null
        ? tour?.findRoom(fromRoomId)
        : state.activeRoom;
    if (tour == null || current == null) return;
    final updatedRooms = tour.rooms.map((r) {
      if (r.id != current.id) return r;
      return r.copyWith(
        hotspots: r.hotspots.where((h) => h.id != hotspotId).toList(),
      );
    }).toList();
    final updatedTour = tour.copyWith(rooms: updatedRooms);
    state = state.copyWith(tour: updatedTour);
    await _tourRepo.saveTour(updatedTour);
    showToast('已删除热点');
  }

  Future<void> addRoomToTour({
    required String name,
    required RoomCategory category,
    String? workId,
    CaptureSource demoSource = CaptureSource.sunset,
    bool autoLinkToCurrent = true,
  }) async {
    final tour = state.tour ?? createDefaultDemoTour();
    final anchor = state.activeRoom ?? (tour.rooms.isNotEmpty ? tour.rooms.last : null);
    final newId = _uuid.v4();
    final nx = (anchor?.x ?? 0) + (anchor?.width ?? 4.0) * 0.96 + 0.4;
    final nz = (anchor?.z ?? 0) + (tour.rooms.length.isEven ? 3.8 : -3.8);

    final newRoom = VrRoom(
      id: newId,
      name: name,
      category: category,
      workId: workId,
      demoSource: demoSource,
      x: nx,
      z: nz,
      width: 4.0,
      depth: 3.6,
      height: 2.8,
      defaultYaw: 180,
      hotspots: (autoLinkToCurrent && anchor != null)
          ? [
              VrHotspot(
                id: _uuid.v4(),
                targetRoomId: anchor.id,
                yaw: 0,
                pitch: -12,
                label: anchor.name,
              ),
            ]
          : const [],
    );

    final updatedRooms = <VrRoom>[
      for (final r in tour.rooms)
        (autoLinkToCurrent && anchor != null && r.id == anchor.id)
            ? r.copyWith(
                hotspots: [
                  ...r.hotspots,
                  VrHotspot(
                    id: _uuid.v4(),
                    targetRoomId: newId,
                    yaw: state.yaw,
                    pitch: -12,
                    label: name,
                  ),
                ],
              )
            : r,
      newRoom,
    ];
    final updatedTour = tour.copyWith(rooms: updatedRooms);
    state = state.copyWith(tour: updatedTour);
    await _tourRepo.saveTour(updatedTour);
    await openRoom(newRoom);
    showToast('已新增「$name」并加入 3D 户型');
  }

  /// Lightweight sync from the embedded three.js viewer when the user switches
  /// scenes inside the viewer itself. Never reloads bytes or resets the camera.
  void syncViewerScene(String sceneId, {double? yaw, double? pitch}) {
    final newYaw = yaw ?? state.yaw;
    final newPitch = pitch ?? state.pitch;
    final tour = state.tour;
    if (tour != null) {
      for (final room in tour.rooms) {
        if (room.id == sceneId) {
          if (state.activeRoomId == room.id) return;
          String? workId;
          for (final w in state.gallery) {
            if (w.id == room.workId) workId = w.id;
          }
          state = state.copyWith(
            activeRoomId: room.id,
            activeWorkId: workId,
            activeDemoSource: room.demoSource,
            yaw: newYaw,
            pitch: newPitch,
          );
          return;
        }
      }
    }
    if (sceneId.startsWith('work:')) {
      final id = sceneId.substring(5);
      for (final w in state.gallery) {
        if (w.id == id) {
          if (state.activeWorkId == id) return;
          state = state.copyWith(
            activeWorkId: id,
            activeDemoSource: CaptureSource.camera,
            yaw: newYaw,
            pitch: newPitch,
          );
          return;
        }
      }
    } else if (sceneId.startsWith('demo:')) {
      final name = sceneId.substring(5);
      for (final src in CaptureSource.values) {
        if (src.name == name) {
          if (state.activeWorkId == null && state.activeDemoSource == src) return;
          state = state.copyWith(
            activeWorkId: null,
            activeDemoSource: src,
            yaw: newYaw,
            pitch: newPitch,
          );
          return;
        }
      }
    }
  }

  Future<void> loadDemoScene(CaptureSource preset) async {
    final normalized = preset == CaptureSource.camera ? CaptureSource.sunset : preset;
    final bytes = await _loadDemoJpeg(normalized);
    state = state.copyWith(
      mode: AppMode.preview,
      activeWorkId: null,
      activeDemoSource: normalized,
      previewBytes: bytes,
      activePreviewWidth: 2048,
      activePreviewHeight: 1024,
      yaw: 180.0,
      pitch: 0.0,
      fov: PanoConstants.defaultFov,
    );
  }

  /// JPEG bytes of the bundled real-photo demo panorama for [preset].
  Future<Uint8List> _loadDemoJpeg(CaptureSource preset) =>
      loadDemoPanoJpeg(preset);

  /// Decoded RGBA equirect used to render demo capture frames.
  Future<_DemoEquirect?> _loadDemoEquirect(CaptureSource preset) async {
    final normalized =
        preset == CaptureSource.camera ? CaptureSource.sunset : preset;
    final cached = _demoEquirect[normalized];
    if (cached != null) return cached;
    final jpeg = await _loadDemoJpeg(normalized);
    final decoded = await compute(_decodeDemoEquirect, jpeg);
    if (decoded == null) return null;
    _demoEquirect[normalized] = decoded;
    return decoded;
  }

  void _prewarmDemo(CaptureSource preset) {
    final normalized =
        preset == CaptureSource.camera ? CaptureSource.sunset : preset;
    if (_demoEquirect.containsKey(normalized)) return;
    unawaited(_loadDemoEquirect(normalized).catchError((_) => null));
  }

  void nudgeAttitude({double dYaw = 0, double dPitch = 0}) {
    state = state.copyWith(
      yaw: normalizeDeg360(state.yaw + dYaw),
      pitch: clampPitch(state.pitch + dPitch),
    );
  }

  void setFov(double fov) {
    state = state.copyWith(
      fov: fov.clamp(PanoConstants.minFov, PanoConstants.maxFov),
    );
  }

  void resetCapture() {
    unawaited(_resetStitcher());
    unawaited(_unlockCameraAeAf());
    state = state.copyWith(
      points: createVrCapturePoints(),
      lockProgress: 0,
      lockedTargetId: null,
      nearestGuideText: null,
    );
    _lockStart = null;
    _aligningId = null;
    // Re-anchor world so H-01 is straight ahead of the phone.
    _recalibrateAttitude(keepYaw: false);
    showToast(state.gyroEnabled ? '已重置 · 移动手机寻找点位' : '已重置全部点位');
  }

  /// Reset the capture matrix for the next inspection point while keeping the
  /// current gyro calibration, so the world-fixed points stay anchored.
  void prepareNextInspectionPoint() {
    _resetCaptureMatrix();
    state = state.copyWith(
      mode: AppMode.capture,
      roll: state.gyroEnabled ? state.roll : 0,
    );
  }

  /// Start an inspection capture anchored at the current view.
  void startInspectionCapture({double yawOffsetDeg = 0}) {
    _resetCaptureMatrix(yawOffsetDeg: yawOffsetDeg);
    state = state.copyWith(
      mode: AppMode.capture,
      roll: state.gyroEnabled ? state.roll : 0,
    );
  }

  /// Start a VR space capture (24 directions + zenith/nadir) from the current view.
  ///
  /// When [compassHeadingDeg] is supplied the panorama longitude 0° is anchored
  /// to that measured world heading, so H-01 matches the direction the phone
  /// was facing when capture started. Returns `false` when no camera is ready.
  bool startVrCapture({
    double yawOffsetDeg = 0,
    double? compassHeadingDeg,
  }) {
    if (state.source != CaptureSource.camera ||
        !state.cameraReady ||
        !(cameraController?.value.isInitialized ?? false)) {
      showToast('需要可用的后置相机才能开始空间采集');
      return false;
    }
    _resetCaptureMatrix(yawOffsetDeg: yawOffsetDeg, vrLayout: true);
    final hasCompass =
        compassHeadingDeg != null && compassHeadingDeg.isFinite;
    state = state.copyWith(
      mode: AppMode.capture,
      gyroEnabled: true,
      yaw: hasCompass ? normalizeDeg360(yawOffsetDeg) : state.yaw,
      pitch: 0,
      roll: 0,
      points: state.points,
    );
    _recalibrateAttitude(keepYaw: true);
    showToast('开始采集 · 保持机位不动并缓慢转动');
    return true;
  }

  void _resetCaptureMatrix({double yawOffsetDeg = 0, bool vrLayout = false}) {
    unawaited(_resetStitcher());
    unawaited(_unlockCameraAeAf());
    _lockStart = null;
    _aligningId = null;
    _capturing = false;
    state = state.copyWith(
      points: createVrCapturePoints(yawOffsetDeg: yawOffsetDeg),
      lockProgress: 0,
      lockedTargetId: null,
      nearestGuideText: null,
    );
    _recalibrateAttitude(keepYaw: true);
  }

  /// Delete a finished panorama and fall back to a neighbouring work.
  Future<void> discardWork(String id) async {
    await _galleryRepo.delete(id);
    final remaining = state.gallery.where((e) => e.id != id).toList();
    var activeId = state.activeWorkId;
    var preview = state.previewBytes;
    if (activeId == id) {
      if (remaining.isEmpty) {
        activeId = null;
        preview = null;
      } else {
        activeId = remaining.first.id;
        try {
          preview = await File(remaining.first.imagePath).readAsBytes();
        } catch (_) {
          preview = null;
        }
      }
    }
    state = state.copyWith(
      gallery: remaining,
      activeWorkId: activeId,
      previewBytes: preview,
    );
  }

  /// Release the camera and stop sensors (used when leaving a capture page).
  Future<void> releaseCamera() async {
    _stopSensors();
    final controller = cameraController;
    cameraController = null;
    try {
      await controller?.dispose();
    } catch (_) {
      // The OS may already have released the camera.
    }
    if (mounted) {
      state = state.copyWith(
        cameraReady: false,
        cameraError: null,
        lockedTargetId: null,
        lockProgress: 0,
      );
    }
  }

  CapturePoint? findNearestUncaptured() => state.nearestUncaptured;

  void _onTick() {
    if (state.mode == AppMode.preview && state.autoRotate && !_userDragging) {
      state = state.copyWith(yaw: normalizeDeg360(state.yaw + 0.35));
    }

    if (state.mode != AppMode.capture) return;
    if (_capturing) return;

    final nearest = state.nearestUncaptured;
    String? guide;
    if (nearest != null) {
      final ang = sphericalAngleDeg(state.yaw, state.pitch, nearest.yaw, nearest.pitch);
      if (ang > PanoConstants.alignThresholdDeg) {
        final dy = normalizeDeg180(nearest.yaw - state.yaw);
        final dp = nearest.pitch - state.pitch;
        final dir = dy.abs() > dp.abs()
            ? (dy > 0 ? '向右转动手机' : '向左转动手机')
            : (dp > 0 ? '向上抬起手机' : '向下压低手机');
        guide = '$dir ${ang.toStringAsFixed(0)}° · ${nearest.id}';
      }
    }
    if (guide != state.nearestGuideText) {
      state = state.copyWith(nearestGuideText: guide);
    }

    if (!state.autoLockEnabled || nearest == null) {
      if (state.lockProgress != 0 || state.lockedTargetId != null) {
        state = state.copyWith(lockProgress: 0, lockedTargetId: null);
      }
      return;
    }

    final ang = sphericalAngleDeg(state.yaw, state.pitch, nearest.yaw, nearest.pitch);
    final levelOk = state.rollLevelOk;
    final stable = _attitudeRateDps <= PanoConstants.autoLockStableRateDps;
    if (ang <= PanoConstants.alignThresholdDeg && levelOk && stable) {
      if (_aligningId != nearest.id) {
        _aligningId = nearest.id;
        _lockStart = DateTime.now();
        state = state.copyWith(lockedTargetId: nearest.id, lockProgress: 0);
      } else {
        final elapsed =
            DateTime.now().difference(_lockStart ?? DateTime.now()).inMilliseconds;
        final progress = (elapsed / PanoConstants.autoLockHoldMs).clamp(0.0, 1.0);
        state = state.copyWith(
          lockedTargetId: nearest.id,
          lockProgress: progress,
        );
        if (progress >= 1) {
          unawaited(capturePoint(nearest));
          _aligningId = null;
          _lockStart = null;
          state = state.copyWith(lockProgress: 0, lockedTargetId: null);
        }
      }
    } else {
      _aligningId = null;
      _lockStart = null;
      if (state.lockProgress != 0 || state.lockedTargetId != null) {
        state = state.copyWith(lockProgress: 0, lockedTargetId: null);
      }
    }
  }

  Future<void> handleShutter() async {
    if (state.mode == AppMode.preview) {
      setMode(AppMode.capture);
      return;
    }
    final nearest = state.nearestUncaptured;
    if (nearest == null) {
      showToast('全部点位已捕捉，可点击合成预览');
      return;
    }
    final ang = sphericalAngleDeg(state.yaw, state.pitch, nearest.yaw, nearest.pitch);
    if (ang > PanoConstants.shutterAlignDeg) {
      showToast('请先对准 ${nearest.id}');
      return;
    }
    await capturePoint(nearest);
  }

  Future<void> capturePoint(CapturePoint point) async {
    if (point.captured || _capturing) return;
    _capturing = true;
    _triggerFlash();
    final useCamera = state.source == CaptureSource.camera &&
        (cameraController?.value.isInitialized ?? false);
    // Attitude at the instant the shutter fires; the gyro keeps moving while
    // the JPEG is written, so the shutter-time reading is the best seed.
    final shutterYaw = state.yaw;
    final shutterPitch = state.pitch;
    final shutterRoll = state.roll;
    final isFirstFrame = _frameCount == 0;

    var capturedOk = false;
    try {
      if (useCamera) {
        final file = await cameraController!.takePicture();
        final bytes = await File(file.path).readAsBytes();
        try {
          await File(file.path).delete();
        } catch (_) {}
        final decoded = await decodeCameraFrame(bytes, targetWidth: 1600);
        if (decoded == null) {
          showToast('无法解码图像帧');
          return;
        }
        await _projectRgba(
          rgba: decoded.rgba,
          imageWidth: decoded.width,
          imageHeight: decoded.height,
          yawDeg: shutterYaw,
          pitchDeg: shutterPitch,
          rollDeg: shutterRoll,
          altYawDeg: isFirstFrame ? null : point.yaw,
        );
        if (isFirstFrame) {
          await _lockCameraAeAf();
        }
        capturedOk = true;
      } else {
        capturedOk = await _projectDemoPoint(point, anchor: isFirstFrame);
      }
    } catch (e) {
      showToast('捕捉失败: $e');
    } finally {
      _capturing = false;
    }
    if (!capturedOk) return;

    final updated = state.points
        .map((e) => e.id == point.id ? e.copyWith(captured: true) : e)
        .toList();
    state = state.copyWith(points: updated);
    showToast('已捕捉 ${point.id}（${state.capturedCount}/${state.points.length}）');
  }

  /// Demo capture: renders a rectilinear photo frame of the bundled real
  /// panorama toward [point], with hand-held jitter / auto-exposure drift on
  /// every frame after the anchor, then feeds it to the real stitcher.
  Future<bool> _projectDemoPoint(CapturePoint point, {required bool anchor}) {
    return _projectDemoFrame(
      yawDeg: point.yaw,
      pitchDeg: point.pitch,
      seed: point.id.hashCode,
      anchor: anchor,
    );
  }

  Future<bool> _projectDemoFrame({
    required double yawDeg,
    required double pitchDeg,
    required int seed,
    bool anchor = false,
  }) async {
    final preset = state.source == CaptureSource.camera
        ? CaptureSource.sunset
        : state.source;
    final equirect = await _loadDemoEquirect(preset);
    if (equirect == null) {
      showToast('演示素材加载失败');
      return false;
    }
    _demoFrameCounter++;
    final rnd = math.Random(seed ^ (_demoFrameCounter * 7919));
    final jitterYaw = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 1.6;
    final jitterPitch = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 1.2;
    final roll = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 2.0;
    final gain = anchor ? 1.0 : 0.92 + rnd.nextDouble() * 0.14;
    final offset = anchor ? 0.0 : (rnd.nextDouble() * 2 - 1) * 4.0;
    // Portrait 3:4 frame, like a phone held upright (vertical FOV ≈ 67.8°).
    const fw = 960;
    const fh = 1280;
    final rgba = await compute(
      _renderDemoFrameRgba,
      _DemoFrameJob(
        equirect: equirect,
        yawDeg: yawDeg + jitterYaw,
        pitchDeg: pitchDeg + jitterPitch,
        rollDeg: roll,
        width: fw,
        height: fh,
        exposureGain: gain,
        exposureOffset: offset,
        noiseSeed: 500 + _demoFrameCounter,
        noiseAmount: anchor ? 0 : 3,
      ),
    );
    await _projectRgba(
      rgba: rgba,
      imageWidth: fw,
      imageHeight: fh,
      yawDeg: yawDeg,
      pitchDeg: pitchDeg,
      rollDeg: 0,
      diagonalFovDeg: PanoConstants.cameraDiagonalFovDeg,
    );
    return true;
  }

  /// Closes leftover polar caps of a demo capture when coverage is still
  /// short of a full sphere after the 26 guided frames.
  Future<void> _fillDemoPoles(CaptureSource source) async {
    if (await _coverageRatio() >= 0.995) return;
    await _projectDemoFrame(yawDeg: 0, pitchDeg: 90, seed: 9001);
    await _projectDemoFrame(yawDeg: 0, pitchDeg: -90, seed: 9002);
  }

  Future<void> instantFullStitch() async {
    if (state.isStitching) return;
    _triggerFlash();
    final isCamera = state.source == CaptureSource.camera;
    if (isCamera && _frameCount == 0) {
      showToast('一键全景仅支持演示场景，请用相机逐个点位拍摄');
      return;
    }
    state = state.copyWith(isStitching: true);
    try {
      if (!isCamera) {
        final pending = state.points.where((e) => !e.captured).toList();
        for (final p in pending) {
          final ok =
              await _projectDemoPoint(p, anchor: _frameCount == 0);
          if (!ok) {
            state = state.copyWith(isStitching: false);
            return;
          }
          final updated = state.points
              .map((e) => e.id == p.id ? e.copyWith(captured: true) : e)
              .toList();
          state = state.copyWith(points: updated);
        }
      }
      final preset = isCamera ? CaptureSource.sunset : state.source;
      final result = await _stitchAndPersist(
        title: '${preset.label} · 一键全景',
        source: isCamera ? CaptureSource.sunset.name : state.source.name,
      );
      state = state.copyWith(
        isStitching: false,
        mode: AppMode.preview,
        previewBytes: result.bytes,
        activeWorkId: result.work.id,
        activeDemoSource: preset,
        activePreviewWidth: _stitchWidth,
        activePreviewHeight: _stitchHeight,
        yaw: 180.0,
        pitch: 0.0,
        fov: PanoConstants.defaultFov,
        gallery: [
          result.work,
          ...state.gallery.where((e) => e.id != result.work.id),
        ],
      );
      showToast('全景合成完成！支持惯性拖拽、双指缩放与小行星视角');
    } catch (e) {
      state = state.copyWith(isStitching: false);
      showToast('全景合成失败：$e');
    }
  }

  Future<PanoWork?> completeStitching({
    String? titlePrefix,
    bool allowPartial = false,
  }) async {
    if (state.isStitching) return null;
    if (_frameCount == 0) {
      showToast('请先捕捉至少一个点位');
      return null;
    }
    if (!allowPartial && state.capturedCount < state.points.length) {
      showToast('请拍完全部 ${state.points.length} 个方向后再合成');
      return null;
    }
    final coverage = await _coverageRatio();
    if (!allowPartial && coverage < PanoConstants.minStitchCoverage) {
      showToast('球面覆盖不足，请补拍天顶、地面或缺失方向');
      return null;
    }
    state = state.copyWith(isStitching: true);
    try {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      final count = _frameCount;
      final result = await _stitchAndPersist(
        title: titlePrefix ??
            '$count点实景全景 (${DateTime.now().toString().substring(11, 16)})',
        source: state.source.name,
      );
      state = state.copyWith(
        isStitching: false,
        mode: AppMode.preview,
        previewBytes: result.bytes,
        activeWorkId: result.work.id,
        activePreviewWidth: _stitchWidth,
        activePreviewHeight: _stitchHeight,
        yaw: 180.0,
        pitch: 0.0,
        fov: PanoConstants.defaultFov,
        gallery: [
          result.work,
          ...state.gallery.where((e) => e.id != result.work.id),
        ],
      );
      showToast('全景合成完成！支持惯性拖拽、双指缩放与小行星视角');
      return result.work;
    } catch (e) {
      state = state.copyWith(isStitching: false);
      showToast('全景合成失败：$e');
      return null;
    }
  }

  /// Fills uncovered pixels, encodes the equirect on a background isolate and
  /// saves the work into the gallery.
  Future<({PanoWork work, Uint8List bytes})> _stitchAndPersist({
    required String title,
    required String source,
    int quality = 90,
  }) async {
    if (source != CaptureSource.camera.name && source != 'import') {
      await _fillDemoPoles(state.source);
    }
    final width = _stitchWidth;
    final height = _stitchHeight;
    final bytes = await _fillAndEncodeJpeg(quality: quality);
    final work = await _persistWork(
      bytes: bytes,
      title: title,
      source: source,
      width: width,
      height: height,
    );
    return (work: work, bytes: bytes);
  }

  Future<Uint8List?> _makeThumbnail(Uint8List jpeg, {int width = 320}) async {
    try {
      final codec = await ui.instantiateImageCodec(jpeg, targetWidth: width);
      final frame = await codec.getNextFrame();
      final image = frame.image;
      final w = image.width;
      final h = image.height;
      final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      codec.dispose();
      if (data == null) return null;
      final rgba = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      final thumb = img.Image.fromBytes(
        width: w,
        height: h,
        bytes: rgba.buffer,
        bytesOffset: rgba.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      );
      return Uint8List.fromList(img.encodeJpg(thumb, quality: 82));
    } catch (_) {
      return null;
    }
  }

  Future<PanoWork> _persistWork({
    required Uint8List bytes,
    required String title,
    required String source,
    required int width,
    required int height,
  }) async {
    final id = _uuid.v4();
    final imagesDir = await _galleryRepo.imagesDir();
    final thumbsDir = await _galleryRepo.thumbsDir();
    final imagePath = p.join(imagesDir, '$id.jpg');
    final thumbPath = p.join(thumbsDir, '$id.jpg');
    await File(imagePath).writeAsBytes(bytes);

    final thumb = await _makeThumbnail(bytes);
    await File(thumbPath).writeAsBytes(thumb ?? bytes);

    final work = PanoWork(
      id: id,
      title: title,
      createdAt: DateTime.now(),
      imagePath: imagePath,
      thumbPath: thumbPath,
      source: source,
      width: width,
      height: height,
    );
    await _galleryRepo.upsert(work);
    return work;
  }

  Future<void> importLocalImage() async {
    final files = await FilePicker.pickFiles(type: FileType.image);
    if (files.isEmpty) return;
    final file = files.first;
    late final Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } catch (_) {
      showToast('无法读取所选图片');
      return;
    }
    final decoded = img.decodeImage(bytes);
    if (decoded == null) {
      showToast('不支持的图片格式');
      return;
    }
    final jpg = Uint8List.fromList(img.encodeJpg(decoded, quality: 90));
    final work = await _persistWork(
      bytes: jpg,
      title: '导入 · ${file.name}',
      source: 'import',
      width: decoded.width,
      height: decoded.height,
    );
    state = state.copyWith(
      mode: AppMode.preview,
      previewBytes: jpg,
      activeWorkId: work.id,
      activePreviewWidth: decoded.width,
      activePreviewHeight: decoded.height,
      yaw: 180.0,
      pitch: 0.0,
      fov: PanoConstants.defaultFov,
      gallery: [work, ...state.gallery.where((e) => e.id != work.id)],
    );
    showToast('已导入全景图');
  }

  Future<void> loadWork(String id) async {
    PanoWork? work;
    for (final item in state.gallery) {
      if (item.id == id) {
        work = item;
        break;
      }
    }
    if (work == null) return;
    final bytes = await File(work.imagePath).readAsBytes();
    state = state.copyWith(
      activeWorkId: id,
      previewBytes: bytes,
      activePreviewWidth: work.width,
      activePreviewHeight: work.height,
      mode: AppMode.preview,
      yaw: 180.0,
      pitch: 0.0,
    );
  }

  void setProjectionView(ProjectionView view) {
    state = state.copyWith(projectionView: view);
  }

  void toggleAutoRotate() {
    state = state.copyWith(autoRotate: !state.autoRotate);
  }

  void togglePreviewGyro() {
    final next = !state.previewGyroEnabled;
    state = state.copyWith(previewGyroEnabled: next);
    if (next) {
      _startSensors();
      showToast('体感环顾已开启');
    } else if (!state.gyroEnabled) {
      _stopSensors();
    }
  }

  void setFilter(ColorFilterId id) {
    state = state.copyWith(filter: id);
  }

  void updateExportOptions(ExportOptions options) {
    state = state.copyWith(exportOptions: options);
  }

  Future<void> exportCurrent({
    required double snapshotLon,
    required double snapshotLat,
    required double snapshotFov,
  }) async {
    final base = state.previewBytes;
    if (base == null) {
      showToast('没有可导出的全景');
      return;
    }
    state = state.copyWith(isExporting: true);
    try {
      final opts = state.exportOptions;
      final decoded = img.decodeImage(base);
      if (decoded == null) throw Exception('解码失败');

      img.Image output;
      if (opts.type == ExportType.equirectangular) {
        final (w, h) = opts.pixelSize;
        output = img.copyResize(decoded, width: w, height: h);
        output = applyImageFilter(output, state.filter);
      } else {
        output = _renderFlatSnapshot(
          decoded,
          lon: snapshotLon,
          lat: snapshotLat,
          fov: snapshotFov,
          width: 1920,
          height: 1080,
        );
        output = applyImageFilter(output, state.filter);
      }

      if (opts.includeWatermark) {
        _drawWatermark(output);
      }

      final bytes = opts.format == ExportFormat.png
          ? Uint8List.fromList(img.encodePng(output))
          : Uint8List.fromList(img.encodeJpg(output, quality: 92));

      final ext = opts.format == ExportFormat.png ? 'png' : 'jpg';
      final tmpDir = await _galleryRepo.imagesDir();
      final outPath = p.join(
        tmpDir,
        'export_${DateTime.now().millisecondsSinceEpoch}.$ext',
      );
      await File(outPath).writeAsBytes(bytes);

      try {
        await Gal.putImage(outPath, album: 'PANO 360 Pro');
      } catch (_) {
        // Fall through to share.
      }

      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(outPath)],
          text: 'PANO 360 Pro 导出',
        ),
      );
      showToast('导出完成');
    } catch (e) {
      showToast('导出失败: $e');
    } finally {
      state = state.copyWith(isExporting: false);
    }
  }

  img.Image _renderFlatSnapshot(
    img.Image pano, {
    required double lon,
    required double lat,
    required double fov,
    required int width,
    required int height,
  }) {
    final out = img.Image(width: width, height: height, numChannels: 4);
    final aspect = width / math.max(height, 1);
    final fovY = degToRad(fov.clamp(25.0, 125.0));
    final halfH = math.tan(fovY * 0.5);
    final halfW = halfH * aspect;
    final yaw0 = degToRad(lon);
    final pitch0 = degToRad(lat);
    final cp = math.cos(pitch0);
    final sp = math.sin(pitch0);
    final cy = math.cos(yaw0);
    final sy = math.sin(yaw0);
    final srcW = pano.width;
    final srcH = pano.height;

    for (var y = 0; y < height; y++) {
      final ny = (y + 0.5) / height * 2 - 1;
      for (var x = 0; x < width; x++) {
        final nx = (x + 0.5) / width * 2 - 1;
        // Exact rectilinear pinhole perspective projection (matches GPU shader).
        final rx = nx * halfW;
        final ry = -ny * halfH;
        const rz = 1.0;
        final len = math.sqrt(rx * rx + ry * ry + rz * rz);
        final ndx = rx / len;
        final ndy = ry / len;
        final ndz = rz / len;

        // Positive pitch looks UP toward zenith.
        final py1 = ndy * cp + ndz * sp;
        final pz1 = -ndy * sp + ndz * cp;
        final wx = ndx * cy + pz1 * sy;
        final wz = -ndx * sy + pz1 * cy;

        final theta = math.atan2(wx, wz);
        final phi = math.asin(py1.clamp(-1.0, 1.0));
        var u = (theta / (2 * math.pi)) % 1.0;
        if (u < 0) u += 1.0;
        final v = (0.5 - phi / math.pi).clamp(0.0, 1.0);

        // Seam-free bilinear sample
        final fx = u * srcW - 0.5;
        final fy = v * srcH - 0.5;
        final ix0 = ((fx.floor() % srcW) + srcW) % srcW;
        final ix1 = (ix0 + 1) % srcW;
        final iy0 = fy.floor().clamp(0, srcH - 1);
        final iy1 = (iy0 + 1).clamp(0, srcH - 1);
        final tx = fx - fx.floor();
        final ty = fy - fy.floor();

        final p00 = pano.getPixel(ix0, iy0);
        final p10 = pano.getPixel(ix1, iy0);
        final p01 = pano.getPixel(ix0, iy1);
        final p11 = pano.getPixel(ix1, iy1);

        final rTop = p00.r + (p10.r - p00.r) * tx;
        final gTop = p00.g + (p10.g - p00.g) * tx;
        final bTop = p00.b + (p10.b - p00.b) * tx;
        final rBot = p01.r + (p11.r - p01.r) * tx;
        final gBot = p01.g + (p11.g - p01.g) * tx;
        final bBot = p01.b + (p11.b - p01.b) * tx;

        out.setPixelRgba(
          x,
          y,
          (rTop + (rBot - rTop) * ty).round().clamp(0, 255),
          (gTop + (gBot - gTop) * ty).round().clamp(0, 255),
          (bTop + (bBot - bTop) * ty).round().clamp(0, 255),
          255,
        );
      }
    }
    return out;
  }

  void _drawWatermark(img.Image image) {
    final text = 'PANO 360 Pro';
    img.drawString(
      image,
      text,
      font: img.arial24,
      x: image.width - 220,
      y: image.height - 40,
      color: img.ColorRgba8(245, 158, 11, 200),
    );
  }

  void _triggerFlash() {
    state = state.copyWith(flash: true);
    _flashTimer?.cancel();
    _flashTimer = Timer(const Duration(milliseconds: 180), () {
      state = state.copyWith(flash: false);
    });
  }

  void showToast(String msg) {
    state = state.copyWith(toast: msg);
    _toastTimer?.cancel();
    _toastTimer = Timer(const Duration(milliseconds: 2200), () {
      state = state.copyWith(toast: null);
    });
  }

  void clearToast() => state = state.copyWith(toast: null);

  void slewToNearest() {
    final n = findNearestUncaptured();
    if (n == null) {
      showToast('没有未捕捉点位');
      return;
    }
    // Gyro mode: points stay world-fixed — guide the user to move the phone.
    if (state.gyroEnabled) {
      final ang = sphericalAngleDeg(state.yaw, state.pitch, n.yaw, n.pitch);
      final dy = normalizeDeg180(n.yaw - state.yaw);
      final dp = n.pitch - state.pitch;
      final dir = dy.abs() > dp.abs()
          ? (dy > 0 ? '向右转动手机' : '向左转动手机')
          : (dp > 0 ? '向上抬起手机' : '向下压低手机');
      showToast('$dir约 ${ang.toStringAsFixed(0)}° · ${n.id}');
      return;
    }
    state = state.copyWith(yaw: n.yaw, pitch: n.pitch);
    showToast('已转向 ${n.id}');
  }

  @override
  void dispose() {
    _tick?.cancel();
    _toastTimer?.cancel();
    _flashTimer?.cancel();
    _stopSensors();
    cameraController?.dispose();
    unawaited(_worker?.dispose() ?? Future<void>.value());
    super.dispose();
  }

  int get _frameCount => _worker?.frameCount ?? stitcher.frameCount;
  int get _stitchWidth => _worker?.width ?? stitcher.width;
  int get _stitchHeight => _worker?.height ?? stitcher.height;

  Future<void> _resetStitcher() async {
    stitcher.reset();
    final worker = _worker;
    if (worker != null) {
      await worker.reset();
    }
  }

  Future<double> _coverageRatio() async {
    final worker = _worker;
    if (worker != null) return worker.refreshCoverage();
    return stitcher.coverageRatio;
  }

  Future<void> _projectRgba({
    required Uint8List rgba,
    required int imageWidth,
    required int imageHeight,
    required double yawDeg,
    required double pitchDeg,
    double rollDeg = 0,
    double? altYawDeg,
    double? diagonalFovDeg,
  }) async {
    final fov = diagonalFovDeg ?? _cameraDiagonalFovDeg;
    final worker = _worker;
    if (worker != null) {
      await worker.projectRgba(
        rgba: rgba,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        yawDeg: yawDeg,
        pitchDeg: pitchDeg,
        rollDeg: rollDeg,
        altYawDeg: altYawDeg,
        diagonalFovDeg: fov,
      );
      return;
    }
    stitcher.projectRgba(
      rgba: rgba,
      imageWidth: imageWidth,
      imageHeight: imageHeight,
      yawDeg: yawDeg,
      pitchDeg: pitchDeg,
      rollDeg: rollDeg,
      altYawDeg: altYawDeg,
      diagonalFovDeg: fov,
    );
  }

  Future<Uint8List> _fillAndEncodeJpeg({int quality = 90}) async {
    final worker = _worker;
    if (worker != null) {
      return worker.fillAndEncodeJpeg(quality: quality);
    }
    stitcher.fillHoles();
    final rgba = stitcher.snapshotRgba();
    return compute(
      encodeEquirectJpeg,
      (rgba, stitcher.width, stitcher.height, quality),
    );
  }

  Future<void> _lockCameraAeAf() async {
    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized) return;
    try {
      await controller.setExposureMode(ExposureMode.locked);
      await controller.setFocusMode(FocusMode.locked);
      _cameraAeAfLocked = true;
    } catch (_) {
      _cameraAeAfLocked = false;
    }
  }

  Future<void> _unlockCameraAeAf() async {
    final controller = cameraController;
    if (controller == null || !controller.value.isInitialized) {
      _cameraAeAfLocked = false;
      return;
    }
    if (!_cameraAeAfLocked) return;
    try {
      await controller.setExposureMode(ExposureMode.auto);
      await controller.setFocusMode(FocusMode.auto);
    } catch (_) {}
    _cameraAeAfLocked = false;
  }
}

_DemoEquirect? _decodeDemoEquirect(Uint8List jpeg) {
  final decoded = img.decodeJpg(jpeg);
  if (decoded == null) return null;
  return _DemoEquirect(
    rgba: decoded.getBytes(order: img.ChannelOrder.rgba),
    width: decoded.width,
    height: decoded.height,
  );
}

Uint8List _renderDemoFrameRgba(_DemoFrameJob job) {
  final eq = job.equirect;
  final equirect = img.Image.fromBytes(
    width: eq.width,
    height: eq.height,
    bytes: eq.rgba.buffer,
    bytesOffset: eq.rgba.offsetInBytes,
    numChannels: 4,
    order: img.ChannelOrder.rgba,
  );
  final frame = renderPerspectiveFrame(
    equirect,
    yawDeg: job.yawDeg,
    pitchDeg: job.pitchDeg,
    rollDeg: job.rollDeg,
    diagonalFovDeg: PanoConstants.cameraDiagonalFovDeg,
    width: job.width,
    height: job.height,
    exposureGain: job.exposureGain,
    exposureOffset: job.exposureOffset,
    noiseSeed: job.noiseSeed,
    noiseAmount: job.noiseAmount,
  );
  return frame.getBytes(order: img.ChannelOrder.rgba);
}

class _DemoEquirect {
  const _DemoEquirect({
    required this.rgba,
    required this.width,
    required this.height,
  });

  final Uint8List rgba;
  final int width;
  final int height;
}

class _DemoFrameJob {
  const _DemoFrameJob({
    required this.equirect,
    required this.yawDeg,
    required this.pitchDeg,
    required this.rollDeg,
    required this.width,
    required this.height,
    required this.exposureGain,
    required this.exposureOffset,
    required this.noiseSeed,
    required this.noiseAmount,
  });

  final _DemoEquirect equirect;
  final double yawDeg;
  final double pitchDeg;
  final double rollDeg;
  final int width;
  final int height;
  final double exposureGain;
  final double exposureOffset;
  final int noiseSeed;
  final int noiseAmount;
}

