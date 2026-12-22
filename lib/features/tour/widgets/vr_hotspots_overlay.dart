import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/pano_colors.dart';
import '../../../core/utils/angle_utils.dart';
import '../../../domain/app_enums.dart';
import '../../../domain/vr_tour.dart';

/// Projects room doorway hotspots into screen space using the EXACT inverse
/// rectilinear pinhole camera math of `shaders/pano_viewer.frag`, so markers
/// stay glued to 3D doorways and floors as the user drags or zooms.
class VrHotspotsOverlay extends StatefulWidget {
  const VrHotspotsOverlay({
    super.key,
    required this.hotspots,
    required this.tour,
    required this.yaw,
    required this.pitch,
    required this.fov,
    required this.projectionView,
    required this.editMode,
    required this.onTapHotspot,
    required this.onDeleteHotspot,
  });

  final List<VrHotspot> hotspots;
  final VrTour tour;
  final double yaw;
  final double pitch;
  final double fov;
  final ProjectionView projectionView;
  final bool editMode;
  final ValueChanged<VrHotspot> onTapHotspot;
  final ValueChanged<VrHotspot> onDeleteHotspot;

  @override
  State<VrHotspotsOverlay> createState() => _VrHotspotsOverlayState();
}

class _VrHotspotsOverlayState extends State<VrHotspotsOverlay>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulseCtrl;

  @override
  void initState() {
    super.initState();
    _pulseCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1800),
    )..repeat();
  }

  @override
  void dispose() {
    _pulseCtrl.dispose();
    super.dispose();
  }

  Offset? _projectHotspot(VrHotspot hs, Size size) {
    if (size.isEmpty || widget.projectionView == ProjectionView.planet) {
      return null;
    }

    final hsYaw = degToRad(hs.yaw);
    final hsPitch = degToRad(hs.pitch);
    final cosPhi = math.cos(hsPitch);
    final wx = cosPhi * math.sin(hsYaw);
    final wy = math.sin(hsPitch);
    final wz = cosPhi * math.cos(hsYaw);

    final camYaw = degToRad(widget.yaw);
    final camPitch = degToRad(widget.pitch);
    final cy = math.cos(camYaw);
    final sy = math.sin(camYaw);
    final cp = math.cos(camPitch);
    final sp = math.sin(camPitch);

    // Exact inverse of shader yaw then pitch rotations.
    final px = wx * cy - wz * sy;
    final py = wy;
    final pz = wx * sy + wz * cy;

    final cx = px;
    final cyCam = py * cp - pz * sp;
    final cz = py * sp + pz * cp;

    if (cz <= 0.08) return null;

    final aspect = size.width / math.max(size.height, 1.0);
    final halfH = math.tan(degToRad(widget.fov.clamp(25.0, 125.0)) * 0.5);
    final halfW = halfH * aspect;

    final nx = (cx / cz) / halfW;
    final ny = -(cyCam / cz) / halfH;

    if (nx.abs() > 1.15 || ny.abs() > 1.15) return null;

    return Offset(
      (nx * 0.5 + 0.5) * size.width,
      (ny * 0.5 + 0.5) * size.height,
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = Size(constraints.maxWidth, constraints.maxHeight);
        return AnimatedBuilder(
          animation: _pulseCtrl,
          builder: (context, _) {
            final pulse = _pulseCtrl.value;
            final children = <Widget>[];

            for (final hs in widget.hotspots) {
              final pos = _projectHotspot(hs, size);
              if (pos == null) continue;
              final target = widget.tour.findRoom(hs.targetRoomId);
              final label = hs.label.isNotEmpty
                  ? hs.label
                  : (target?.name ?? '房间');
              final accent = target != null
                  ? Color(target.category.colorValue)
                  : PanoColors.amber;

              children.add(
                Positioned(
                  left: pos.dx - 44,
                  top: pos.dy - 48,
                  width: 88,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => widget.editMode
                        ? widget.onDeleteHotspot(hs)
                        : widget.onTapHotspot(hs),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Floating label pill
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xD9101014),
                            borderRadius: BorderRadius.circular(999),
                            border: Border.all(
                              color: widget.editMode
                                  ? PanoColors.rose
                                  : Colors.white.withValues(alpha: 0.55),
                              width: 1,
                            ),
                            boxShadow: const [
                              BoxShadow(
                                color: Color(0x66000000),
                                blurRadius: 8,
                                offset: Offset(0, 2),
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (widget.editMode)
                                const Padding(
                                  padding: EdgeInsets.only(right: 3),
                                  child: Icon(
                                    Icons.close,
                                    size: 11,
                                    color: PanoColors.rose,
                                  ),
                                ),
                              Flexible(
                                child: Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 4),
                        // Pulsing floor/door chevron ring (like krpano / Matterport)
                        SizedBox(
                          width: 44,
                          height: 44,
                          child: Stack(
                            alignment: Alignment.center,
                            children: [
                              Container(
                                width: 28 + pulse * 16,
                                height: 28 + pulse * 16,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  border: Border.all(
                                    color: (widget.editMode
                                            ? PanoColors.rose
                                            : Colors.white)
                                        .withValues(alpha: (1 - pulse) * 0.65),
                                    width: 1.5,
                                  ),
                                ),
                              ),
                              Container(
                                width: 32,
                                height: 32,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  color: const Color(0xAA09090B),
                                  border: Border.all(
                                    color: widget.editMode
                                        ? PanoColors.rose
                                        : accent,
                                    width: 2,
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: (widget.editMode
                                              ? PanoColors.rose
                                              : accent)
                                          .withValues(alpha: 0.45),
                                      blurRadius: 10,
                                    ),
                                  ],
                                ),
                                child: Icon(
                                  widget.editMode
                                      ? Icons.delete_outline
                                      : Icons.keyboard_double_arrow_up_rounded,
                                  size: 18,
                                  color: Colors.white,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            }

            // Center placement reticle when in Hotspot Edit Mode
            if (widget.editMode && widget.projectionView == ProjectionView.normal) {
              children.add(
                IgnorePointer(
                  child: Center(
                    child: Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: PanoColors.amber.withValues(alpha: 0.9),
                          width: 2,
                        ),
                        color: PanoColors.amber.withValues(alpha: 0.12),
                      ),
                      child: const Icon(
                        Icons.add_location_alt_outlined,
                        color: PanoColors.amber,
                        size: 24,
                      ),
                    ),
                  ),
                ),
              );
            }

            return Stack(children: children);
          },
        );
      },
    );
  }
}
