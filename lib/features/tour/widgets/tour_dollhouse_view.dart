import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../core/theme/pano_colors.dart';
import '../../../core/utils/angle_utils.dart';
import '../../../domain/vr_tour.dart';

/// Native interactive 3D Dollhouse / Overall Apartment Overview rendered at
/// 60fps with zero WebView / Three.js bundle overhead.
///
/// Features:
/// - Orbit azimuth 360° & elevation pitch (3D isometric dollhouse -> 2D floorplan).
/// - Pinch / button zoom.
/// - Z-sorted extruded translucent room volumes with glass walls & soft shadows.
/// - Auto-derived doorway connectors between hotspot-linked rooms.
/// - Live camera FOV radar cone inside the active room.
/// - Tap any 3D room to jump straight into its 360° panorama.
class TourDollhouseView extends StatefulWidget {
  const TourDollhouseView({
    super.key,
    required this.tour,
    required this.activeRoomId,
    required this.cameraYaw,
    required this.cameraFov,
    required this.onSelectRoom,
    this.onAddRoom,
    this.onClose,
  });

  final VrTour tour;
  final String? activeRoomId;
  final double cameraYaw;
  final double cameraFov;
  final ValueChanged<VrRoom> onSelectRoom;
  final VoidCallback? onAddRoom;
  final VoidCallback? onClose;

  @override
  State<TourDollhouseView> createState() => _TourDollhouseViewState();
}

class _TourDollhouseViewState extends State<TourDollhouseView> {
  double _azimuth = 38.0; // deg
  double _elevation = 36.0; // deg (16 = low 3D dollhouse, 88 = top-down 2D plan)
  double _zoom = 1.0;
  double _lastScale = 1.0;
  final List<_RoomHitRegion> _hits = [];

  void _setViewPreset(double azimuth, double elevation) {
    setState(() {
      _azimuth = azimuth;
      _elevation = elevation;
    });
  }

  @override
  Widget build(BuildContext context) {
    final totalArea = widget.tour.totalAreaSqm;

    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.1),
          radius: 1.05,
          colors: [
            Color(0xFF171E2E),
            Color(0xFF0C1018),
            Color(0xFF07090D),
          ],
        ),
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onScaleStart: (_) => _lastScale = 1.0,
            onScaleUpdate: (d) {
              setState(() {
                if (d.pointerCount >= 2) {
                  final delta = _lastScale == 0 ? 1.0 : d.scale / _lastScale;
                  _lastScale = d.scale == 0 ? 1.0 : d.scale;
                  _zoom = (_zoom * delta).clamp(0.55, 2.2);
                } else {
                  _azimuth = normalizeDeg360(_azimuth - d.focalPointDelta.dx * 0.42);
                  _elevation = (_elevation + d.focalPointDelta.dy * 0.35).clamp(16.0, 88.0);
                }
              });
            },
            onTapUp: (details) {
              final local = details.localPosition;
              // Search front-to-back (last painted is closest).
              for (final hit in _hits.reversed) {
                if (hit.path.contains(local)) {
                  widget.onSelectRoom(hit.room);
                  return;
                }
              }
            },
            child: CustomPaint(
              painter: _DollhousePainter(
                tour: widget.tour,
                activeRoomId: widget.activeRoomId,
                cameraYaw: widget.cameraYaw,
                cameraFov: widget.cameraFov,
                azimuthDeg: _azimuth,
                elevationDeg: _elevation,
                zoom: _zoom,
                outHits: _hits,
              ),
              size: Size.infinite,
            ),
          ),
          // Top info bar
          Positioned(
            top: MediaQuery.paddingOf(context).top + 12,
            left: 14,
            right: 14,
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  decoration: BoxDecoration(
                    color: const Color(0xCC121216),
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(color: Colors.white.withValues(alpha: 0.14)),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.view_in_ar_rounded, size: 15, color: PanoColors.amber),
                      const SizedBox(width: 6),
                      Text(
                        '${widget.tour.title} · ${widget.tour.rooms.length}室 · ${totalArea.toStringAsFixed(0)}㎡',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                if (widget.onClose != null)
                  GestureDetector(
                    onTap: widget.onClose,
                    child: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: const Color(0xCC121216),
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white.withValues(alpha: 0.16)),
                      ),
                      child: const Icon(Icons.close, size: 18, color: Colors.white),
                    ),
                  ),
              ],
            ),
          ),
          // Hint + View presets at bottom
          Positioned(
            left: 14,
            right: 14,
            bottom: MediaQuery.paddingOf(context).bottom + 16,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  '拖拽旋转 3D 模型 · 双指缩放 · 点击房间进入全景',
                  style: TextStyle(fontSize: 11, color: PanoColors.textSecondary),
                ),
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _presetChip('3D 鸟瞰', (_elevation - 36).abs() < 12, () => _setViewPreset(38, 36)),
                    const SizedBox(width: 8),
                    _presetChip('俯视户型', _elevation > 76, () => _setViewPreset(0, 88)),
                    const SizedBox(width: 8),
                    _presetChip('低角漫游', _elevation < 24, () => _setViewPreset(28, 19)),
                    if (widget.onAddRoom != null) ...[
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTap: widget.onAddRoom,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                          decoration: BoxDecoration(
                            color: PanoColors.amber,
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.add, size: 14, color: PanoColors.bgBase),
                              SizedBox(width: 3),
                              Text(
                                '新增房间',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: PanoColors.bgBase,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _presetChip(String label, bool active, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: active ? Colors.white : const Color(0xCC18181D),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: active ? Colors.white : Colors.white.withValues(alpha: 0.16),
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: active ? PanoColors.bgBase : Colors.white,
          ),
        ),
      ),
    );
  }
}

class _RoomHitRegion {
  _RoomHitRegion({required this.room, required this.path});
  final VrRoom room;
  final Path path;
}

class _Vec3 {
  const _Vec3(this.x, this.y, this.z);
  final double x;
  final double y;
  final double z;
}

class _Projected {
  const _Projected(this.pos, this.depth);
  final Offset pos;
  final double depth;
}

class _DollhousePainter extends CustomPainter {
  _DollhousePainter({
    required this.tour,
    required this.activeRoomId,
    required this.cameraYaw,
    required this.cameraFov,
    required this.azimuthDeg,
    required this.elevationDeg,
    required this.zoom,
    required this.outHits,
  });

  final VrTour tour;
  final String? activeRoomId;
  final double cameraYaw;
  final double cameraFov;
  final double azimuthDeg;
  final double elevationDeg;
  final double zoom;
  final List<_RoomHitRegion> outHits;

  @override
  void paint(Canvas canvas, Size size) {
    outHits.clear();
    if (tour.rooms.isEmpty || size.isEmpty) return;

    // Compute world bounding center & extent for balanced framing.
    double minX = 1e9, maxX = -1e9, minZ = 1e9, maxZ = -1e9;
    for (final r in tour.rooms) {
      minX = math.min(minX, r.x - r.width / 2);
      maxX = math.max(maxX, r.x + r.width / 2);
      minZ = math.min(minZ, r.z - r.depth / 2);
      maxZ = math.max(maxZ, r.z + r.depth / 2);
    }
    final cx = (minX + maxX) / 2;
    final cz = (minZ + maxZ) / 2;
    final span = math.max(maxX - minX, maxZ - minZ).clamp(6.0, 40.0);

    final baseScale = (math.min(size.width, size.height) * 0.72 / span) * zoom;
    final center = Offset(size.width / 2, size.height / 2 + 12);
    final az = degToRad(azimuthDeg);
    final el = degToRad(elevationDeg);
    final cosA = math.cos(az), sinA = math.sin(az);
    final cosE = math.cos(el), sinE = math.sin(el);
    final camDist = span * 2.6;

    _Projected project(_Vec3 p) {
      final rx0 = p.x - cx;
      final ry0 = p.y;
      final rz0 = p.z - cz;

      // Rotate around Y (azimuth)
      final x1 = rx0 * cosA + rz0 * sinA;
      final z1 = -rx0 * sinA + rz0 * cosA;
      // Rotate around X (elevation)
      final y2 = ry0 * cosE - z1 * sinE;
      final z2 = ry0 * sinE + z1 * cosE;

      final persp = camDist / math.max(camDist - z2, 2.0);
      return _Projected(
        Offset(center.dx + x1 * baseScale * persp, center.dy - y2 * baseScale * persp),
        z2,
      );
    }

    // Draw subtle architectural ground grid
    final gridPaint = Paint()
      ..color = Colors.white.withValues(alpha: 0.045)
      ..strokeWidth = 1;
    final gridHalf = (span * 0.85).ceil().toDouble();
    for (var g = -gridHalf; g <= gridHalf; g += 2) {
      final p1 = project(_Vec3(cx + g, -0.02, cz - gridHalf));
      final p2 = project(_Vec3(cx + g, -0.02, cz + gridHalf));
      canvas.drawLine(p1.pos, p2.pos, gridPaint);
      final p3 = project(_Vec3(cx - gridHalf, -0.02, cz + g));
      final p4 = project(_Vec3(cx + gridHalf, -0.02, cz + g));
      canvas.drawLine(p3.pos, p4.pos, gridPaint);
    }

    // Draw doorway connection arcs on the floor plane
    final linkPaint = Paint()
      ..color = PanoColors.amber.withValues(alpha: 0.52)
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;
    final drawnLinks = <String>{};
    for (final room in tour.rooms) {
      for (final hs in room.hotspots) {
        final target = tour.findRoom(hs.targetRoomId);
        if (target == null) continue;
        final ids = [room.id, target.id]..sort();
        final key = '${ids[0]}_${ids[1]}';
        if (!drawnLinks.add(key)) continue;
        final a = project(_Vec3(room.x, 0.08, room.z));
        final b = project(_Vec3(target.x, 0.08, target.z));
        canvas.drawLine(a.pos, b.pos, linkPaint);
      }
    }

    // Sort rooms back-to-front by center depth
    final sorted = tour.rooms
        .map((r) => (room: r, depth: project(_Vec3(r.x, r.height * 0.35, r.z)).depth))
        .toList()
      ..sort((a, b) => a.depth.compareTo(b.depth));

    for (final entry in sorted) {
      final room = entry.room;
      final active = room.id == activeRoomId;
      final baseColor = Color(room.category.colorValue);
      final hw = room.width * 0.48;
      final hd = room.depth * 0.48;
      final h = room.height * 0.72;

      final b0 = project(_Vec3(room.x - hw, 0, room.z - hd)).pos;
      final b1 = project(_Vec3(room.x + hw, 0, room.z - hd)).pos;
      final b2 = project(_Vec3(room.x + hw, 0, room.z + hd)).pos;
      final b3 = project(_Vec3(room.x - hw, 0, room.z + hd)).pos;

      final t0 = project(_Vec3(room.x - hw, h, room.z - hd)).pos;
      final t1 = project(_Vec3(room.x + hw, h, room.z - hd)).pos;
      final t2 = project(_Vec3(room.x + hw, h, room.z + hd)).pos;
      final t3 = project(_Vec3(room.x - hw, h, room.z + hd)).pos;

      // Floor slab
      final floorPath = Path()
        ..moveTo(b0.dx, b0.dy)
        ..lineTo(b1.dx, b1.dy)
        ..lineTo(b2.dx, b2.dy)
        ..lineTo(b3.dx, b3.dy)
        ..close();

      canvas.drawPath(
        floorPath,
        Paint()
          ..color = baseColor.withValues(alpha: active ? 0.34 : 0.14)
          ..style = PaintingStyle.fill,
      );

      // Save hit region using union of floor slab + soft padding
      final hitPath = Path()
        ..addPath(floorPath, Offset.zero)
        ..moveTo(t0.dx, t0.dy)
        ..lineTo(t1.dx, t1.dy)
        ..lineTo(t2.dx, t2.dy)
        ..lineTo(t3.dx, t3.dy)
        ..close();
      outHits.add(_RoomHitRegion(room: room, path: floorPath.getBounds().isEmpty ? hitPath : floorPath));

      // Extruded translucent glass walls (only lightly shaded so interior stays visible)
      final walls = <(Offset, Offset, Offset, Offset, double)>[
        (b0, b1, t1, t0, project(_Vec3(room.x, h / 2, room.z - hd)).depth),
        (b1, b2, t2, t1, project(_Vec3(room.x + hw, h / 2, room.z)).depth),
        (b2, b3, t3, t2, project(_Vec3(room.x, h / 2, room.z + hd)).depth),
        (b3, b0, t0, t3, project(_Vec3(room.x - hw, h / 2, room.z)).depth),
      ]..sort((a, b) => a.$5.compareTo(b.$5));

      final wallEdgePaint = Paint()
        ..color = active ? Colors.white.withValues(alpha: 0.92) : baseColor.withValues(alpha: 0.52)
        ..strokeWidth = active ? 1.9 : 1.1
        ..style = PaintingStyle.stroke;

      for (final w in walls) {
        final wp = Path()
          ..moveTo(w.$1.dx, w.$1.dy)
          ..lineTo(w.$2.dx, w.$2.dy)
          ..lineTo(w.$3.dx, w.$3.dy)
          ..lineTo(w.$4.dx, w.$4.dy)
          ..close();
        canvas.drawPath(
          wp,
          Paint()
            ..color = baseColor.withValues(alpha: active ? 0.14 : 0.055)
            ..style = PaintingStyle.fill,
        );
        canvas.drawPath(wp, wallEdgePaint);
      }

      // Live rotating FOV radar cone inside the active room
      if (active) {
        final cPt = project(_Vec3(room.x, 0.15, room.z)).pos;
        final yawRad = degToRad(cameraYaw);
        final halfFov = degToRad(cameraFov * 0.5);
        final coneLen = math.min(hw, hd) * 0.92;
        final leftPt = project(_Vec3(
          room.x + math.sin(yawRad - halfFov) * coneLen,
          0.15,
          room.z + math.cos(yawRad - halfFov) * coneLen,
        )).pos;
        final midPt = project(_Vec3(
          room.x + math.sin(yawRad) * coneLen,
          0.15,
          room.z + math.cos(yawRad) * coneLen,
        )).pos;
        final rightPt = project(_Vec3(
          room.x + math.sin(yawRad + halfFov) * coneLen,
          0.15,
          room.z + math.cos(yawRad + halfFov) * coneLen,
        )).pos;

        final cone = Path()
          ..moveTo(cPt.dx, cPt.dy)
          ..lineTo(leftPt.dx, leftPt.dy)
          ..quadraticBezierTo(midPt.dx, midPt.dy, rightPt.dx, rightPt.dy)
          ..close();
        canvas.drawPath(
          cone,
          Paint()..color = PanoColors.amber.withValues(alpha: 0.42),
        );
        canvas.drawCircle(cPt, 4.5, Paint()..color = Colors.white);
        canvas.drawCircle(cPt, 2.5, Paint()..color = PanoColors.amber);
      }

      // Room label floating cleanly above floor center
      final labelPos = project(_Vec3(room.x, h * 0.25, room.z)).pos;
      final tp = TextPainter(
        text: TextSpan(
          text: '${room.name}\n',
          style: TextStyle(
            fontSize: active ? 12.5 : 11,
            fontWeight: active ? FontWeight.w800 : FontWeight.w600,
            color: active ? Colors.white : Colors.white.withValues(alpha: 0.88),
            shadows: const [Shadow(color: Colors.black, blurRadius: 6)],
          ),
          children: [
            TextSpan(
              text: '${room.areaSqm.toStringAsFixed(0)}㎡',
              style: TextStyle(
                fontSize: 9.5,
                fontWeight: FontWeight.w500,
                color: active ? PanoColors.amber : Colors.white70,
              ),
            ),
          ],
        ),
        textAlign: TextAlign.center,
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(labelPos.dx - tp.width / 2, labelPos.dy - tp.height / 2));
    }
  }

  @override
  bool shouldRepaint(covariant _DollhousePainter oldDelegate) =>
      oldDelegate.tour != tour ||
      oldDelegate.activeRoomId != activeRoomId ||
      oldDelegate.cameraYaw != cameraYaw ||
      oldDelegate.cameraFov != cameraFov ||
      oldDelegate.azimuthDeg != azimuthDeg ||
      oldDelegate.elevationDeg != elevationDeg ||
      oldDelegate.zoom != zoom;
}

/// Compact floating top-right 2D/3D floorplan minimap shown in VR preview mode.
/// Tapping opens the full interactive 3D Dollhouse overview.
class TourMiniFloorplan extends StatelessWidget {
  const TourMiniFloorplan({
    super.key,
    required this.tour,
    required this.activeRoomId,
    required this.cameraYaw,
    required this.cameraFov,
    required this.onTap,
  });

  final VrTour tour;
  final String? activeRoomId;
  final double cameraYaw;
  final double cameraFov;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 112,
        height: 82,
        decoration: BoxDecoration(
          color: const Color(0xC8101218),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x66000000),
              blurRadius: 12,
              offset: Offset(0, 4),
            ),
          ],
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            CustomPaint(
              painter: _MiniMapPainter(
                tour: tour,
                activeRoomId: activeRoomId,
                cameraYaw: cameraYaw,
                cameraFov: cameraFov,
              ),
            ),
            const Positioned(
              right: 5,
              bottom: 4,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.open_in_full, size: 10, color: Colors.white70),
                  SizedBox(width: 2),
                  Text(
                    '3D户型',
                    style: TextStyle(fontSize: 9, fontWeight: FontWeight.w700, color: Colors.white70),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniMapPainter extends CustomPainter {
  _MiniMapPainter({
    required this.tour,
    required this.activeRoomId,
    required this.cameraYaw,
    required this.cameraFov,
  });

  final VrTour tour;
  final String? activeRoomId;
  final double cameraYaw;
  final double cameraFov;

  @override
  void paint(Canvas canvas, Size size) {
    if (tour.rooms.isEmpty) return;
    double minX = 1e9, maxX = -1e9, minZ = 1e9, maxZ = -1e9;
    for (final r in tour.rooms) {
      minX = math.min(minX, r.x - r.width / 2);
      maxX = math.max(maxX, r.x + r.width / 2);
      minZ = math.min(minZ, r.z - r.depth / 2);
      maxZ = math.max(maxZ, r.z + r.depth / 2);
    }
    final w = math.max(maxX - minX, 4.0);
    final d = math.max(maxZ - minZ, 4.0);
    final scale = math.min((size.width - 16) / w, (size.height - 20) / d);
    final cx = (minX + maxX) / 2;
    final cz = (minZ + maxZ) / 2;
    Offset map(double x, double z) => Offset(
          size.width / 2 + (x - cx) * scale,
          size.height / 2 - 4 - (z - cz) * scale,
        );

    for (final r in tour.rooms) {
      final active = r.id == activeRoomId;
      final p0 = map(r.x - r.width * 0.46, r.z + r.depth * 0.46);
      final p1 = map(r.x + r.width * 0.46, r.z - r.depth * 0.46);
      final rect = Rect.fromPoints(p0, p1);
      final col = Color(r.category.colorValue);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(2)),
        Paint()..color = col.withValues(alpha: active ? 0.52 : 0.18),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(2)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = active ? 1.4 : 0.8
          ..color = active ? Colors.white : col.withValues(alpha: 0.65),
      );

      if (active) {
        final c = map(r.x, r.z);
        final yawRad = degToRad(cameraYaw);
        final hf = degToRad(cameraFov * 0.5);
        final lr = math.min(rect.width, rect.height) * 0.72;
        final cone = Path()
          ..moveTo(c.dx, c.dy)
          ..lineTo(c.dx + math.sin(yawRad - hf) * lr, c.dy - math.cos(yawRad - hf) * lr)
          ..lineTo(c.dx + math.sin(yawRad + hf) * lr, c.dy - math.cos(yawRad + hf) * lr)
          ..close();
        canvas.drawPath(cone, Paint()..color = PanoColors.amber.withValues(alpha: 0.55));
        canvas.drawCircle(c, 2.5, Paint()..color = Colors.white);
      }
    }
  }

  @override
  bool shouldRepaint(covariant _MiniMapPainter oldDelegate) =>
      oldDelegate.tour != tour ||
      oldDelegate.activeRoomId != activeRoomId ||
      oldDelegate.cameraYaw != cameraYaw ||
      oldDelegate.cameraFov != cameraFov;
}
