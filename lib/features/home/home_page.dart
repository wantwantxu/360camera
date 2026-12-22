import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/theme/pano_colors.dart';
import '../../core/utils/angle_utils.dart';
import '../../domain/app_enums.dart';
import '../capture/widgets/camera_preview_cover.dart';
import '../capture/widgets/capture_hud.dart';
import '../export/export_sheet.dart';
import '../gallery/gallery_sheet.dart';
import '../inspection/inspection_controller.dart';
import '../inspection/inspection_state.dart';
import '../inspection/widgets/guidance_dock.dart';
import '../inspection/widgets/guidance_hud.dart';
import '../inspection/widgets/inspection_capture_banner.dart';
import '../inspection/widgets/inspection_task_sheet.dart';
import '../inspection/widgets/reference_overlay.dart';
import '../inspection/widgets/review_dock.dart';
import '../inspection/widgets/waypoint_brief_sheet.dart';
import '../preview/color_filters.dart';
import '../preview/pano_sphere_view.dart';
import '../session/pano_session.dart';
import '../tour/widgets/tour_dollhouse_view.dart';
import '../tour/widgets/tour_sheets.dart';
import '../tour/widgets/vr_hotspots_overlay.dart';
import '../../widgets/glass.dart';

class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(panoSessionProvider);
    final inspection = ref.watch(inspectionProvider);
    final notifier = ref.read(panoSessionProvider.notifier);
    final point = inspection.activePoint;
    final showGuidance = state.mode == AppMode.capture &&
        inspection.stage.isGuidance &&
        point != null;
    final showReference = showGuidance &&
        inspection.referenceVisible &&
        point.referenceImagePath != null;

    ref.listen<PanoSessionState>(panoSessionProvider, (previous, next) {
      if (previous == null || !previous.isStitching || next.isStitching) return;
      if (next.mode != AppMode.preview || next.activeWorkId == null) return;
      final current = ref.read(inspectionProvider);
      if (current.stage != InspectionStage.panorama) return;
      ref
          .read(inspectionProvider.notifier)
          .onPanoramaStitched(next.activeWorkId);
    });

    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          _Viewport(state: state, notifier: notifier),
          if (state.mode == AppMode.preview &&
              state.tour != null &&
              state.activeRoom != null)
            VrHotspotsOverlay(
              hotspots: state.activeRoom!.hotspots,
              tour: state.tour!,
              yaw: state.yaw,
              pitch: state.pitch,
              fov: state.fov,
              projectionView: state.projectionView,
              editMode: state.hotspotEditMode,
              onTapHotspot: (hs) {
                final target = state.tour?.findRoom(hs.targetRoomId);
                if (target != null) {
                  notifier.openRoom(target, viaHotspot: hs);
                }
              },
              onDeleteHotspot: (hs) => notifier.deleteHotspot(hs.id),
            ),
          if (state.mode == AppMode.capture)
            if (showGuidance)
              if (showReference)
                ReferenceCompareOverlay(
                  point: point,
                  mode: inspection.referenceMode,
                  opacity: inspection.referenceOpacity,
                )
              else
                WaypointGuidanceOverlay(
                  inspection: inspection,
                  onOpenDetails: () => openWaypointBriefSheet(context, ref),
                  onExit: () => _exitGuidance(context, ref),
                )
            else
              _CaptureOverlays(
                state: state,
                notifier: notifier,
                inspection: inspection,
              ),
          if (state.mode == AppMode.preview &&
              inspection.stage != InspectionStage.review)
            _PreviewOverlays(state: state, notifier: notifier),
          _TopHeader(state: state, notifier: notifier),
          const InspectionCompletionCard(),
          _BottomDock(state: state, notifier: notifier),
          if (state.mode == AppMode.preview &&
              state.dollhouseOpen &&
              state.tour != null)
            TourDollhouseView(
              tour: state.tour!,
              activeRoomId: state.activeRoomId,
              cameraYaw: state.yaw,
              cameraFov: state.fov,
              onSelectRoom: (room) => notifier.openRoom(room),
              onAddRoom: () => openAddRoomSheet(context, ref),
              onClose: notifier.closeDollhouse,
            ),
          if (state.flash)
            const IgnorePointer(
              child: ColoredBox(color: Color(0xCCFFFFFF)),
            ),
          if (state.isStitching) const _StitchingOverlay(),
          if (state.toast != null) _Toast(message: state.toast!),
        ],
      ),
    );
  }

  Future<void> _exitGuidance(BuildContext context, WidgetRef ref) async {
    final inspection = ref.read(inspectionProvider);
    final point = inspection.activePoint;
    if (point == null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: PanoColors.bgCard,
        title: const Text('退出当前点位'),
        content: Text(
          '退出 ${point.code} ${point.name} 的拍摄引导？已保存的全景作品与历史记录不会删除。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('继续引导'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('退出', style: TextStyle(color: PanoColors.rose)),
          ),
        ],
      ),
    );
    if (ok == true) {
      ref.read(inspectionProvider.notifier).exitPoint();
    }
  }
}

class _Viewport extends StatelessWidget {
  const _Viewport({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context) {
    if (state.mode == AppMode.capture &&
        state.source == CaptureSource.camera &&
        state.cameraReady &&
        notifier.cameraController != null) {
      final preview = Stack(
        fit: StackFit.expand,
        children: [
          CameraPreview(notifier.cameraController!),
          // Dim edges for HUD readability
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x9909090B), Colors.transparent, Color(0x9909090B)],
                stops: [0, 0.35, 1],
              ),
            ),
          ),
        ],
      );
      // Gyro on: points stay world-fixed — move the phone, do not drag markers.
      if (state.gyroEnabled) return preview;
      return GestureDetector(
        onPanStart: (_) => notifier.beginDrag(),
        onPanUpdate: (d) {
          notifier.nudgeAttitude(
            dYaw: -d.delta.dx * 0.18,
            dPitch: d.delta.dy * 0.14,
          );
        },
        onPanEnd: (_) => notifier.endDrag(),
        child: Stack(
          fit: StackFit.expand,
          children: [
            CameraPreviewCover(notifier.cameraController!),
            // Dim edges for HUD readability
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0x9909090B), Colors.transparent, Color(0x9909090B)],
                  stops: [0, 0.35, 1],
                ),
              ),
            ),
          ],
        ),
      );
    }

    if (state.mode == AppMode.capture) {
      final stage = Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF0B1220), Color(0xFF09090B), Color(0xFF101820)],
          ),
        ),
        child: Center(
          child: Text(
            state.cameraError ??
                (state.gyroEnabled
                    ? '演示源 · ${state.source.label}\n移动手机对准固定点位'
                    : '演示源 · ${state.source.label}\n拖拽虚拟云台对准点位'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: PanoColors.textSecondary, height: 1.5),
          ),
        ),
      );
      if (state.gyroEnabled) return stage;
      return GestureDetector(
        onPanStart: (_) => notifier.beginDrag(),
        onPanUpdate: (d) {
          notifier.nudgeAttitude(
            dYaw: -d.delta.dx * 0.18,
            dPitch: d.delta.dy * 0.14,
          );
        },
        onPanEnd: (_) => notifier.endDrag(),
        child: stage,
      );
    }

    return PanoSphereView(
      imageBytes: state.previewBytes,
      lon: state.yaw,
      lat: state.pitch,
      fov: state.fov,
      view: state.projectionView,
      filterId: state.filter,
      colorFilter: flutterColorFilter(state.filter),
      interactive: true,
      onTap: notifier.togglePreviewHud,
      onDragStart: notifier.beginDrag,
      onDragEnd: notifier.endDrag,
      onAttitudeChanged: (delta) => notifier.nudgeAttitude(
        dYaw: delta.dx,
        dPitch: delta.dy,
      ),
      onFovChanged: notifier.setFov,
    );
  }
}

class _TopHeader extends ConsumerWidget {
  const _TopHeader({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inspection = ref.watch(inspectionProvider);
    final task = inspection.activeTask;
    final width = MediaQuery.sizeOf(context).width;
    final showBrand = width >= 600;
    final showTelemetry = width >= 520;
    final inspectionActive = inspection.stage != InspectionStage.idle ||
        inspection.activePoint != null;

    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
          child: Row(
            children: [
              if (showBrand) ...[
                GlassPill(
                  child: Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: BoxDecoration(
                          color: PanoColors.amber,
                          shape: BoxShape.circle,
                          boxShadow: [
                            BoxShadow(
                              color: PanoColors.amber.withValues(alpha: 0.8),
                              blurRadius: 8,
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 7),
                      const Text(
                        PanoConstants.brandName,
                        style: TextStyle(fontWeight: FontWeight.w800, letterSpacing: 0.6),
                      ),
                      const Text(
                        ' ${PanoConstants.brandAccent}',
                        style: TextStyle(
                          color: PanoColors.amber,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.6,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
              ],
              GlassPill(
                padding: const EdgeInsets.all(3),
                child: Row(
                  children: [
                    _ModeTab(
                      label: '拍摄拼接',
                      active: state.mode == AppMode.capture,
                      onTap: () => notifier.setMode(AppMode.capture),
                    ),
                    _ModeTab(
                      label: '全景预览',
                      active: state.mode == AppMode.preview,
                      onTap: () => notifier.setMode(AppMode.preview),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              if (showTelemetry) ...[
                Flexible(
                  child: GlassPill(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        children: [
                          _telem('Y', formatYawDeg(state.yaw), PanoColors.amber),
                          _sep(),
                          _telem('P', formatSignedDeg(state.pitch), PanoColors.cyan),
                          _sep(),
                          _telem('R', formatSignedDeg(state.roll), PanoColors.emerald),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              GlassPill(
                onTap: () => openInspectionTaskSheet(context, ref),
                color: inspectionActive ? PanoColors.amberDim : null,
                borderColor: inspectionActive
                    ? PanoColors.amber.withValues(alpha: 0.5)
                    : null,
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      Icons.fact_check_outlined,
                      size: 15,
                      color: inspectionActive ? PanoColors.amber : PanoColors.textSecondary,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '巡检',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: inspectionActive
                            ? PanoColors.amber
                            : PanoColors.textSecondary,
                      ),
                    ),
                    if (width >= 400 && task != null)
                      Text(
                        ' ${task.completedCount}/${task.points.length}',
                        style: TextStyle(
                          fontSize: 9,
                          fontFamily: 'monospace',
                          color: inspectionActive
                              ? PanoColors.amber
                              : PanoColors.textMuted,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              GlassPill(
                onTap: () => notifier.importLocalImage(),
                child: const Icon(Icons.upload_file, size: 16),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: () => openExportSheet(context, ref),
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: PanoColors.amber,
                    borderRadius: BorderRadius.circular(999),
                    boxShadow: [
                      BoxShadow(
                        color: PanoColors.amber.withValues(alpha: 0.35),
                        blurRadius: 12,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: const Text(
                    '导出',
                    style: TextStyle(
                      color: PanoColors.bgBase,
                      fontWeight: FontWeight.w800,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _telem(String k, String v, Color c) {
    return Row(
      children: [
        Text(k, style: const TextStyle(color: PanoColors.textMuted, fontSize: 10, fontFamily: 'monospace')),
        const SizedBox(width: 3),
        Text(v, style: TextStyle(color: c, fontWeight: FontWeight.w700, fontSize: 10, fontFamily: 'monospace')),
      ],
    );
  }

  Widget _sep() => const Padding(
        padding: EdgeInsets.symmetric(horizontal: 6),
        child: Text('|', style: TextStyle(color: Colors.white24, fontSize: 10)),
      );
}

class _ModeTab extends StatelessWidget {
  const _ModeTab({required this.label, required this.active, required this.onTap});
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
        decoration: BoxDecoration(
          color: active ? PanoColors.amber : Colors.transparent,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w700,
            color: active ? PanoColors.bgBase : PanoColors.textSecondary,
          ),
        ),
      ),
    );
  }
}

class _CaptureOverlays extends StatelessWidget {
  const _CaptureOverlays({
    required this.state,
    required this.notifier,
    required this.inspection,
  });
  final PanoSessionState state;
  final PanoSessionNotifier notifier;
  final InspectionState inspection;

  @override
  Widget build(BuildContext context) {
    final rollWarn = state.roll.abs() > PanoConstants.rollWarnDeg;
    final inspectionCapture = inspection.stage == InspectionStage.panorama;
    final status = rollWarn
        ? '请保持水平'
        : state.lockedTargetId != null
            ? '锁定 ${state.lockedTargetId}'
            : state.gyroEnabled
                ? '移动手机对准点位'
                : '拖拽对准点位';

    return Stack(
      children: [
        Positioned(
          top: MediaQuery.paddingOf(context).top + 64,
          left: 12,
          right: 12,
          child: Column(
            children: [
              if (inspectionCapture) ...[
                const InspectionCaptureBanner(),
                const SizedBox(height: 8),
              ],
              CaptureProgressCard(
                upper: state.upperCount,
                mid: state.midCount,
                lower: state.lowerCount,
                total: state.capturedCount,
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  GlassPill(
                    onTap: notifier.toggleGyro,
                    borderColor: PanoColors.cyan.withValues(alpha: 0.38),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: state.gyroEnabled ? PanoColors.emerald : PanoColors.textMuted,
                            boxShadow: state.gyroEnabled
                                ? [BoxShadow(color: PanoColors.emerald.withValues(alpha: 0.8), blurRadius: 8)]
                                : null,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Text(
                          state.gyroEnabled ? '移动手机对准' : '拖拽虚拟云台',
                          style: const TextStyle(color: Color(0xFF67E8F9), fontSize: 11, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ),
                  ),
                  GlassPill(
                    onTap: notifier.toggleAutoLock,
                    color: state.autoLockEnabled ? PanoColors.amberDim : PanoColors.bgPill,
                    borderColor: state.autoLockEnabled
                        ? PanoColors.amber.withValues(alpha: 0.42)
                        : PanoColors.borderSubtle,
                    child: Text(
                      state.autoLockEnabled ? '自动对准连拍: 开' : '自动对准连拍: 关',
                      style: TextStyle(
                        color: state.autoLockEnabled ? const Color(0xFFFCD34D) : PanoColors.textSecondary,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Positioned.fill(
          child: ArTargetsOverlay(
            points: state.points,
            yaw: state.yaw,
            pitch: state.pitch,
            fov: state.fov,
            lockedId: state.lockedTargetId,
          ),
        ),
        CenterReticle(
          roll: state.roll,
          lockProgress: state.lockProgress,
          statusText: status,
          warn: rollWarn,
        ),
        if (state.nearestGuideText != null)
          Positioned(
            top: MediaQuery.sizeOf(context).height * 0.28,
            left: 0,
            right: 0,
            child: Center(
              child: GlassPill(
                borderColor: PanoColors.amber.withValues(alpha: 0.55),
                color: const Color(0xDB09090B),
                child: Text(
                  state.nearestGuideText!,
                  style: const TextStyle(
                    color: Color(0xFFFCD34D),
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          right: 12,
          bottom: 150,
          child: MiniRadar(
            points: state.points,
            yaw: state.yaw,
            onTap: notifier.slewToNearest,
            onReset: notifier.resetCapture,
          ),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 118,
          child: inspectionCapture
              ? Center(
                  child: GlassPill(
                    color: const Color(0xCC09090B),
                    borderColor: PanoColors.amber.withValues(alpha: 0.4),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    child: Text(
                      '巡检拍摄中 · ${state.capturedCount}/14，演示源已禁用',
                      style: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: PanoColors.amber,
                      ),
                    ),
                  ),
                )
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      for (final src in CaptureSource.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: GlassPill(
                            onTap: () => notifier.setSource(src),
                            color: state.source == src ? PanoColors.amberDim : PanoColors.bgPill,
                            borderColor: state.source == src
                                ? PanoColors.amber
                                : PanoColors.borderSubtle,
                            child: Text(
                              src.label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: state.source == src
                                    ? PanoColors.amber
                                    : PanoColors.textSecondary,
                              ),
                            ),
                          ),
                        ),
                      GlassPill(
                        onTap: () => notifier.instantFullStitch(),
                        color: PanoColors.cyanDim,
                        borderColor: PanoColors.cyan.withValues(alpha: 0.4),
                        child: const Text(
                          '一键完成全部点位',
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: PanoColors.cyan,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}

class _PreviewOverlays extends ConsumerStatefulWidget {
  const _PreviewOverlays({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  ConsumerState<_PreviewOverlays> createState() => _PreviewOverlaysState();
}

class _PreviewOverlaysState extends ConsumerState<_PreviewOverlays> {
  final ScrollController _sceneScrollCtrl = ScrollController();

  @override
  void dispose() {
    _sceneScrollCtrl.dispose();
    super.dispose();
  }

  void _scrollScenes(double delta) {
    if (!_sceneScrollCtrl.hasClients) return;
    final next = (_sceneScrollCtrl.offset + delta)
        .clamp(0.0, _sceneScrollCtrl.position.maxScrollExtent);
    _sceneScrollCtrl.animateTo(
      next,
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final notifier = widget.notifier;
    const demoScenes = [
      CaptureSource.sunset,
      CaptureSource.cyberpunk,
      CaptureSource.starry,
    ];

    return Stack(
      children: [
        // Subtle bottom gradient scrim (inspired by vr.fang.com .info_bottom)
        const Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 220,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.transparent,
                    Color(0x9909090B),
                    Color(0xD909090B),
                  ],
                  stops: [0.0, 0.52, 1.0],
                ),
              ),
            ),
          ),
        ),
        // Top-left floating scene title + view controls + top-right 3D minimap
        Positioned(
          top: MediaQuery.paddingOf(context).top + 56,
          left: 12,
          right: 12,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: GlassPill(
                                color: const Color(0xCC121216),
                                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Container(
                                      width: 6,
                                      height: 6,
                                      decoration: const BoxDecoration(
                                        color: PanoColors.emerald,
                                        shape: BoxShape.circle,
                                      ),
                                    ),
                                    const SizedBox(width: 7),
                                    Flexible(
                                      child: Text(
                                        state.activeSceneTitle,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                          fontSize: 12,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Text(
                                      '${state.activePreviewWidth}×${state.activePreviewHeight}',
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 10,
                                        color: PanoColors.textSecondary,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            GlassPill(
                              onTap: notifier.resetPreviewView,
                              color: const Color(0xCC121216),
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                              child: const Icon(
                                Icons.center_focus_strong,
                                size: 14,
                                color: PanoColors.textPrimary,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        GlassPill(
                          color: const Color(0xB8121216),
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                          child: SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            child: Row(
                              children: [
                                _tool(
                                  '标准视角',
                                  state.projectionView == ProjectionView.normal,
                                  () => notifier.setProjectionView(ProjectionView.normal),
                                ),
                                _tool(
                                  '小行星',
                                  state.projectionView == ProjectionView.planet,
                                  () => notifier.setProjectionView(ProjectionView.planet),
                                ),
                                _tool(
                                  '3D户型',
                                  state.dollhouseOpen,
                                  notifier.toggleDollhouse,
                                ),
                                _tool('自动巡航', state.autoRotate, notifier.toggleAutoRotate),
                                _tool('体感', state.previewGyroEnabled, notifier.togglePreviewGyro),
                                _tool(
                                  state.hotspotEditMode ? '退出编辑' : '编辑热点',
                                  state.hotspotEditMode,
                                  notifier.toggleHotspotEditMode,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '${state.fov.toStringAsFixed(0)}°',
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 10,
                                    color: PanoColors.textSecondary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (state.tour != null) ...[
                    const SizedBox(width: 8),
                    TourMiniFloorplan(
                      tour: state.tour!,
                      activeRoomId: state.activeRoomId,
                      cameraYaw: state.yaw,
                      cameraFov: state.fov,
                      onTap: notifier.toggleDollhouse,
                    ),
                  ],
                ],
              ),
              if (state.hotspotEditMode) ...[
                const SizedBox(height: 8),
                GlassPill(
                  onTap: () => openAddHotspotSheet(context, ref),
                  color: PanoColors.amber,
                  borderColor: PanoColors.amber,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.add_location_alt, size: 15, color: PanoColors.bgBase),
                      SizedBox(width: 5),
                      Text(
                        '在此视角放置跳转热点',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          color: PanoColors.bgBase,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        // Bottom scene switcher (inspired by vr.fang.com .img_listinfo with thumbnails & white border)
        Positioned(
          left: 12,
          right: 12,
          bottom: 112 + MediaQuery.paddingOf(context).bottom,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Filter pills
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: GlassPill(
                  color: const Color(0xB8121216),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      for (final f in ColorFilterId.values)
                        Padding(
                          padding: const EdgeInsets.only(right: 4),
                          child: _tool(f.label, state.filter == f, () => notifier.setFilter(f)),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              // Scene switcher bar with < > arrows and crisp active white border
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                decoration: BoxDecoration(
                  color: const Color(0xC8141418),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                ),
                child: Row(
                  children: [
                    _arrowBtn(Icons.chevron_left, () => _scrollScenes(-180)),
                    Expanded(
                      child: SizedBox(
                        height: 46,
                        child: ListView(
                          controller: _sceneScrollCtrl,
                          scrollDirection: Axis.horizontal,
                          children: [
                            if (state.tour != null)
                              for (final room in state.tour!.rooms)
                                _SceneThumbCard(
                                  label: room.name,
                                  active: state.activeRoomId == room.id,
                                  thumbPath: room.workId == null
                                      ? null
                                      : state.gallery
                                          .where((w) => w.id == room.workId)
                                          .map((w) => w.thumbPath)
                                          .firstOrNull,
                                  accentColors: room.workId == null
                                      ? _demoGradient(room.demoSource)
                                      : null,
                                  onTap: () => notifier.openRoom(room),
                                ),
                            if (state.tour == null) ...[
                              for (final work in state.gallery)
                                _SceneThumbCard(
                                  label: work.title,
                                  active: state.activeWorkId == work.id,
                                  thumbPath: work.thumbPath,
                                  accentColors: null,
                                  onTap: () => notifier.loadWork(work.id),
                                ),
                              for (final preset in demoScenes)
                                _SceneThumbCard(
                                  label: preset.label,
                                  active: state.activeWorkId == null &&
                                      state.activeDemoSource == preset,
                                  thumbPath: null,
                                  accentColors: _demoGradient(preset),
                                  onTap: () => notifier.loadDemoScene(preset),
                                ),
                            ],
                            GestureDetector(
                              onTap: () => openAddRoomSheet(context, ref),
                              child: Container(
                                width: 64,
                                margin: const EdgeInsets.symmetric(horizontal: 4),
                                decoration: BoxDecoration(
                                  borderRadius: BorderRadius.circular(9),
                                  border: Border.all(
                                    color: PanoColors.amber.withValues(alpha: 0.6),
                                  ),
                                  color: PanoColors.amber.withValues(alpha: 0.14),
                                ),
                                child: const Column(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(Icons.add, size: 16, color: PanoColors.amber),
                                    Text(
                                      '房间',
                                      style: TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.w700,
                                        color: PanoColors.amber,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                    _arrowBtn(Icons.chevron_right, () => _scrollScenes(180)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _arrowBtn(IconData icon, VoidCallback onTap) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: Icon(icon, size: 20, color: Colors.white70),
      ),
    );
  }

  List<Color> _demoGradient(CaptureSource preset) {
    return switch (preset) {
      CaptureSource.cyberpunk => const [Color(0xFF2E1065), Color(0xFFEC4899), Color(0xFF06B6D4)],
      CaptureSource.starry => const [Color(0xFF020617), Color(0xFF1E3A8A), Color(0xFF93C5FD)],
      _ => const [Color(0xFF1E1B4B), Color(0xFFF97316), Color(0xFF0C4A6E)],
    };
  }

  Widget _tool(String label, bool active, VoidCallback onTap) {
    return Padding(
      padding: const EdgeInsets.only(right: 5),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 140),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active ? PanoColors.amber : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: active ? PanoColors.bgBase : PanoColors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _SceneThumbCard extends StatelessWidget {
  const _SceneThumbCard({
    required this.label,
    required this.active,
    required this.thumbPath,
    required this.accentColors,
    required this.onTap,
  });

  final String label;
  final bool active;
  final String? thumbPath;
  final List<Color>? accentColors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        width: 82,
        margin: const EdgeInsets.symmetric(horizontal: 4),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: active ? Colors.white : Colors.white.withValues(alpha: 0.16),
            width: active ? 2.0 : 1.0,
          ),
          gradient: accentColors != null
              ? LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: accentColors!,
                )
              : null,
          image: thumbPath != null
              ? DecorationImage(
                  image: FileImage(File(thumbPath!)),
                  fit: BoxFit.cover,
                )
              : null,
        ),
        clipBehavior: Clip.antiAlias,
        child: Container(
          alignment: Alignment.bottomCenter,
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Colors.transparent, Color(0xCC000000)],
            ),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 10,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
              color: Colors.white,
            ),
          ),
        ),
      ),
    );
  }
}

class _BottomDock extends ConsumerWidget {
  const _BottomDock({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inspection = ref.watch(inspectionProvider);
    if (inspection.stage == InspectionStage.review) {
      return const PanoramaReviewDock();
    }
    if (state.mode == AppMode.capture &&
        inspection.stage.isGuidance &&
        inspection.hasActivePoint &&
        !inspection.referenceVisible) {
      return const GuidanceDock();
    }

    final thumb = state.gallery.isNotEmpty ? state.gallery.first.thumbPath : null;
    final inspectionCapture = inspection.stage == InspectionStage.panorama;
    final rightLabel = state.mode == AppMode.capture
        ? (inspectionCapture ? '完成拍摄' : '合成预览')
        : '导出分享';

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Row(
            children: [
              GestureDetector(
                onTap: () => openGallerySheet(context, ref),
                child: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: PanoColors.borderStrong),
                        color: PanoColors.bgCard,
                        image: thumb != null
                            ? DecorationImage(
                                image: FileImage(File(thumb)),
                                fit: BoxFit.cover,
                              )
                            : null,
                      ),
                      child: thumb == null
                          ? const Icon(Icons.photo_library_outlined, color: PanoColors.textSecondary)
                          : null,
                    ),
                    Positioned(
                      right: -4,
                      top: -4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                        decoration: BoxDecoration(
                          color: PanoColors.amber,
                          borderRadius: BorderRadius.circular(99),
                        ),
                        child: Text(
                          '${state.gallery.length}',
                          style: const TextStyle(
                            color: PanoColors.bgBase,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  GestureDetector(
                    onTap: () => notifier.handleShutter(),
                    child: Container(
                      width: 76,
                      height: 76,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white70, width: 3),
                      ),
                      padding: const EdgeInsets.all(5),
                      child: Container(
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: state.mode == AppMode.capture ? Colors.white : PanoColors.amber,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    state.mode == AppMode.capture
                        ? '捕捉点位 (${state.capturedCount}/14)'
                        : '返回拍摄',
                    style: const TextStyle(fontSize: 11, color: PanoColors.textSecondary),
                  ),
                ],
              ),
              const Spacer(),
              GestureDetector(
                onTap: state.isStitching
                    ? null
                    : () {
                        if (state.mode == AppMode.capture) {
                          if (inspectionCapture) {
                            _finishInspection(context, ref);
                          } else {
                            notifier.completeStitching();
                          }
                        } else {
                          openExportSheet(context, ref);
                        }
                      },
                child: Opacity(
                  opacity: state.isStitching ? 0.5 : 1,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: PanoColors.amber,
                      borderRadius: BorderRadius.circular(14),
                      boxShadow: [
                        BoxShadow(
                          color: PanoColors.amber.withValues(alpha: 0.35),
                          blurRadius: 14,
                          offset: const Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Text(
                      rightLabel,
                      style: const TextStyle(
                        color: PanoColors.bgBase,
                        fontWeight: FontWeight.w800,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _finishInspection(BuildContext context, WidgetRef ref) async {
    final pano = ref.read(panoSessionProvider);
    if (pano.capturedCount == 0) {
      ref.read(panoSessionProvider.notifier).showToast('请先捕捉至少一个点位');
      return;
    }
    if (pano.capturedCount < PanoConstants.maxCapturePoints) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: PanoColors.bgCard,
          title: const Text('完成当前点位拍摄'),
          content: Text(
            '已捕捉 ${pano.capturedCount}/14 个方向，未覆盖全部方向可能造成全景缺失。\n\n是否仍要合成本次全景？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('继续拍摄'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text(
                '仍要合成',
                style: TextStyle(color: PanoColors.amber),
              ),
            ),
          ],
        ),
      );
      if (ok != true || !context.mounted) return;
    }
    await ref.read(inspectionProvider.notifier).finishPanoramaCapture();
  }
}

class _StitchingOverlay extends StatelessWidget {
  const _StitchingOverlay();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xCC09090B),
      child: Center(
        child: GlassPanel(
          padding: EdgeInsets.symmetric(horizontal: 28, vertical: 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: 36,
                height: 36,
                child: CircularProgressIndicator(color: PanoColors.amber, strokeWidth: 3),
              ),
              SizedBox(height: 14),
              Text(
                '正在合成 360° 全景…',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Toast extends StatelessWidget {
  const _Toast({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: MediaQuery.paddingOf(context).top + 120,
      left: 24,
      right: 24,
      child: IgnorePointer(
        child: Center(
          child: GlassPill(
            color: const Color(0xE009090B),
            borderColor: PanoColors.amber.withValues(alpha: 0.35),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
        ),
      ),
    );
  }
}
