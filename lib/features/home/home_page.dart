import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants.dart';
import '../../core/theme/pano_colors.dart';
import '../../core/utils/angle_utils.dart';
import '../../domain/app_enums.dart';
import '../../domain/vr_tour.dart';
import '../capture/widgets/camera_preview_cover.dart';
import '../capture/widgets/capture_hud.dart';
import '../export/export_sheet.dart';
import '../gallery/gallery_sheet.dart';
import '../session/pano_session.dart';
import '../tour/widgets/tour_sheets.dart';
import '../viewer/pano_tour_manifest.dart';
import '../viewer/pano_tour_view.dart';
import '../../widgets/glass.dart';

class HomePage extends ConsumerStatefulWidget {
  const HomePage({super.key});

  @override
  ConsumerState<HomePage> createState() => _HomePageState();
}

class _HomePageState extends ConsumerState<HomePage> {
  final PanoTourController _tourController = PanoTourController();

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(panoSessionProvider);
    final notifier = ref.read(panoSessionProvider.notifier);
    final topInset = MediaQuery.paddingOf(context).top;

    return Scaffold(
      backgroundColor: const Color(0xFF07090D),
      body: Stack(
        fit: StackFit.expand,
        children: [
          if (state.mode == AppMode.preview)
            Positioned.fill(
              child: PanoTourView(
                spec: buildHomePreviewSpec(state),
                controller: _tourController,
                onEvent: (e) => _onViewerEvent(e, state, notifier),
              ),
            )
          else
            _Viewport(state: state, notifier: notifier),
          if (state.mode == AppMode.preview)
            _PreviewChrome(topInset: topInset, notifier: notifier),
          if (state.mode == AppMode.capture)
            _CaptureOverlays(state: state, notifier: notifier),
          if (state.mode == AppMode.capture)
            _TopHeader(state: state, notifier: notifier),
          if (state.mode == AppMode.capture)
            _BottomDock(state: state, notifier: notifier),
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

  Future<void> _onViewerEvent(
    PanoViewerEvent e,
    PanoSessionState state,
    PanoSessionNotifier notifier,
  ) async {
    if (!mounted) return;
    switch (e.type) {
      case 'sceneChanged':
        final id = e.sceneId;
        if (id != null) {
          notifier.syncViewerScene(id, yaw: e.yaw, pitch: e.pitch);
        }
      case 'hotspotDelete':
        final id = e.id;
        if (id == null) return;
        final room = state.tour?.findRoom(e.sceneId);
        if (room != null && room.hotspots.any((h) => h.id == id)) {
          await notifier.deleteHotspot(id, fromRoomId: room.id);
        }
      case 'hotspotAdd':
        await _pickHotspotTarget(e, state, notifier);
      case 'gallery':
        await openGallerySheet(context, ref);
      case 'export':
        await openExportSheet(context, ref);
      case 'addScene':
        await openAddRoomSheet(context, ref);
      case 'filterChanged':
        final f = e.filter;
        if (f != null && state.filter.name != f) {
          for (final id in ColorFilterId.values) {
            if (id.name == f) notifier.setFilter(id);
          }
        }
      case 'exit':
        if (Navigator.of(context).canPop()) Navigator.of(context).pop();
      default:
        break;
    }
  }

  Future<void> _pickHotspotTarget(
    PanoViewerEvent e,
    PanoSessionState state,
    PanoSessionNotifier notifier,
  ) async {
    final tour = state.tour;
    if (tour == null) return;
    final fromId = e.sceneId ?? state.activeRoomId;
    final others = tour.rooms.where((r) => r.id != fromId).toList();
    if (others.isEmpty) {
      notifier.showToast('请先添加另一个房间作为跳转目标');
      return;
    }
    final chosen = await showModalBottomSheet<VrRoom>(
      context: context,
      backgroundColor: PanoColors.bgCard,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
              child: Text(
                '选择跳转到的房间',
                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
              ),
            ),
            for (final r in others)
              ListTile(
                leading: const Icon(Icons.meeting_room_outlined,
                    color: PanoColors.amber),
                title: Text(r.name, style: const TextStyle(color: PanoColors.textPrimary)),
                onTap: () => Navigator.of(ctx).pop(r),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (chosen == null || !mounted) return;
    await notifier.addHotspotAtCurrentView(
      targetRoomId: chosen.id,
      yaw: e.yaw,
      pitch: e.pitch,
      fromRoomId: fromId,
    );
  }
}

/// Minimal floating actions layered over the embedded three.js viewer in
/// preview mode: jump to shooting mode and import a local panorama.
class _PreviewChrome extends StatelessWidget {
  const _PreviewChrome({required this.topInset, required this.notifier});

  final double topInset;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      top: topInset + 56,
      left: 10,
      child: Column(
        children: [
          _MiniGlassBtn(
            icon: Icons.photo_camera_outlined,
            tooltip: '拍摄拼接',
            onTap: () => notifier.setMode(AppMode.capture),
          ),
          const SizedBox(height: 8),
          _MiniGlassBtn(
            icon: Icons.upload_file,
            tooltip: '导入全景',
            onTap: notifier.importLocalImage,
          ),
        ],
      ),
    );
  }
}

class _MiniGlassBtn extends StatelessWidget {
  const _MiniGlassBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          width: 38,
          height: 38,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: const Color(0xB314161C),
            border: Border.all(color: Colors.white24),
          ),
          child: Icon(icon, size: 19, color: Colors.white),
        ),
      ),
    );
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
        child: preview,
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

    return const ColoredBox(color: Color(0xFF07090D));
  }
}

class _TopHeader extends ConsumerWidget {
  const _TopHeader({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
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
              if (state.mode == AppMode.capture)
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
  const _CaptureOverlays({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context) {
    final rollWarn = !state.rollLevelOk;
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
              CaptureProgressCard(
                upper: state.upperCount,
                mid: state.midCount,
                lower: state.lowerCount,
                total: state.capturedCount,
                pointCount: state.points.length,
                upperTotal: state.upperTotal,
                midTotal: state.midTotal,
                lowerTotal: state.lowerTotal,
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
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final src in CaptureSource.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: GlassPill(
                      onTap: () => notifier.setSource(src),
                      color: state.source == src ? PanoColors.amberDim : PanoColors.bgPill,
                      borderColor: state.source == src ? PanoColors.amber : PanoColors.borderSubtle,
                      child: Text(
                        src.label,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: state.source == src ? PanoColors.amber : PanoColors.textSecondary,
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
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: PanoColors.cyan),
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

class _BottomDock extends ConsumerWidget {
  const _BottomDock({required this.state, required this.notifier});
  final PanoSessionState state;
  final PanoSessionNotifier notifier;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final thumb = state.gallery.isNotEmpty ? state.gallery.first.thumbPath : null;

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
                        ? '捕捉点位 (${state.capturedCount}/${state.points.length})'
                        : '返回拍摄',
                    style: const TextStyle(fontSize: 11, color: PanoColors.textSecondary),
                  ),
                ],
              ),
              const Spacer(),
              GestureDetector(
                onTap: () {
                  if (state.mode == AppMode.capture) {
                    notifier.completeStitching();
                  } else {
                    openExportSheet(context, ref);
                  }
                },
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
                    state.mode == AppMode.capture ? '合成预览' : '导出分享',
                    style: const TextStyle(
                      color: PanoColors.bgBase,
                      fontWeight: FontWeight.w800,
                      fontSize: 13,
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
