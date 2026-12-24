import 'dart:io';

import '../../domain/app_enums.dart';
import '../../domain/pano_work.dart';
import '../../domain/vr_space.dart';
import '../../domain/vr_tour.dart';
import '../session/pano_session.dart';

/// Where a scene's panorama image comes from. Resolved by [PanoViewerServer].
class ViewerSceneSource {
  const ViewerSceneSource._({
    required this.path,
    required this.thumbPath,
    required this.demoPreset,
  });

  factory ViewerSceneSource.file({required String path, String? thumbPath}) {
    final hasThumb = thumbPath != null &&
        thumbPath.isNotEmpty &&
        File(thumbPath).existsSync();
    return ViewerSceneSource._(
      path: path,
      thumbPath: hasThumb ? thumbPath : null,
      demoPreset: null,
    );
  }

  factory ViewerSceneSource.demo(CaptureSource preset) => ViewerSceneSource._(
        path: null,
        thumbPath: null,
        demoPreset: preset == CaptureSource.camera
            ? CaptureSource.sunset
            : preset,
      );

  final String? path;
  final String? thumbPath;
  final CaptureSource? demoPreset;

  bool get hasThumb => thumbPath != null;
  bool get exists => demoPreset != null || (path != null && File(path!).existsSync());
}

/// One scene (room / VR point / gallery work) shown in the three.js viewer.
class ViewerScene {
  ViewerScene({
    required this.id,
    required this.name,
    required this.source,
    this.yaw = 0,
    this.pitch = 0,
    this.fov,
    this.hotspots = const [],
    this.labels = const [],
    this.map,
    this.colors,
  });

  final String id;
  final String name;
  final ViewerSceneSource source;
  final double yaw;
  final double pitch;
  final double? fov;
  final List<Map<String, dynamic>> hotspots;
  final List<Map<String, dynamic>> labels;

  /// Schematic footprint in metres: `{x, z, w, d, h, color}`.
  final Map<String, dynamic>? map;

  /// Placeholder gradient colours `[start, end]` for demo scenes.
  final List<String>? colors;
}

/// Declarative description of everything the viewer needs for one session.
class ViewerTourSpec {
  const ViewerTourSpec({
    required this.title,
    required this.scenes,
    this.startScene,
    this.infoTitle,
    this.infoSubtitle = '',
    this.infoAction = 'none',
    this.infoActionLabel,
    this.footerLeft = 'PANO 360 Pro',
    this.footerRight = '360° 实景漫游',
    this.watermark = 'PANO 360 Pro',
    this.showBack = true,
    this.showRefresh = true,
    this.showTopbar = true,
    this.showStrip = true,
    this.showInfo = true,
    this.showWatermark = true,
    this.showFooter = true,
    this.showGallery = false,
    this.addScene = false,
    this.autoRotate = true,
    this.planet = true,
    this.filter = true,
    this.editHotspots = false,
    this.addLabel = false,
    this.dollhouse = false,
    this.plan = false,
    this.filterId = 'none',
  });

  final String title;
  final List<ViewerScene> scenes;
  final String? startScene;
  final String? infoTitle;
  final String infoSubtitle;

  /// `none` | `export` | `share`
  final String infoAction;
  final String? infoActionLabel;
  final String footerLeft;
  final String footerRight;
  final String watermark;
  final bool showBack;
  final bool showRefresh;
  final bool showTopbar;
  final bool showStrip;
  final bool showInfo;
  final bool showWatermark;
  final bool showFooter;
  final bool showGallery;
  final bool addScene;
  final bool autoRotate;
  final bool planet;
  final bool filter;
  final bool editHotspots;
  final bool addLabel;
  final bool dollhouse;
  final bool plan;
  final String filterId;

  bool get isEmpty => scenes.isEmpty;

  ViewerScene? sceneById(String? id) {
    if (id == null) return null;
    for (final s in scenes) {
      if (s.id == id) return s;
    }
    return null;
  }

  /// Content signature covering everything rendered by the viewer except the
  /// active start scene. Used to avoid reloading the manifest on unrelated
  /// session state changes (toasts, HUD toggles, gyro ticks).
  String get signature {
    final buf = StringBuffer()
      ..write(title)
      ..write('|')
      ..write(filterId)
      ..write('|')
      ..write(dollhouse)
      ..write('|')
      ..write(plan)
      ..write('|');
    for (final s in scenes) {
      buf
        ..write(s.id)
        ..write(',')
        ..write(s.name)
        ..write(',')
        ..write(s.yaw)
        ..write(',')
        ..write(s.pitch)
        ..write(',')
        ..write(s.fov)
        ..write(',');
      final src = s.source;
      if (src.demoPreset != null) {
        buf.write('demo:${src.demoPreset!.name}');
      } else if (src.path != null) {
        var stamp = 0;
        try {
          final f = File(src.path!);
          stamp = f.lastModifiedSync().millisecondsSinceEpoch + f.lengthSync();
        } catch (_) {
          // Ignore missing files; viewer shows placeholder.
        }
        buf
          ..write(src.path)
          ..write(':')
          ..write(stamp);
      }
      buf.write(',');
      for (final h in s.hotspots) {
        buf.write('${h['id']}:${h['target']}:${h['yaw']}:${h['pitch']}:${h['label']};');
      }
      buf.write(',');
      for (final l in s.labels) {
        buf.write('${l['id']}:${l['yaw']}:${l['pitch']}:${l['text']};');
      }
      final m = s.map;
      if (m != null) buf.write(',m:${m['x']}:${m['z']}:${m['w']}:${m['d']}');
      buf.write(';');
    }
    return buf.toString();
  }

  String? get resolvedStartScene {
    if (startScene != null && sceneById(startScene) != null) return startScene;
    return scenes.isEmpty ? null : scenes.first.id;
  }

  Map<String, dynamic> toManifestJson({
    required String Function(ViewerScene scene) imageUrl,
    required String? Function(ViewerScene scene) thumbUrl,
  }) {
    return {
      'version': 1,
      'title': title,
      'startScene': resolvedStartScene,
      'filter': filterId,
      'ui': {
        'back': showBack,
        'refresh': showRefresh,
        'topbar': showTopbar,
        'strip': showStrip,
        'info': showInfo,
        'watermark': showWatermark,
        'footer': showFooter,
        'addScene': addScene,
        'gallery': showGallery,
      },
      'features': {
        'autoRotate': autoRotate,
        'planet': planet,
        'dollhouse': dollhouse && scenes.any((s) => s.map != null),
        'plan': plan && scenes.any((s) => s.map != null),
        'filter': filter,
        'editHotspots': editHotspots,
        'addLabel': addLabel,
      },
      'info': {
        'title': infoTitle ?? title,
        'subtitle': infoSubtitle,
        'action': infoAction,
        'actionLabel': infoActionLabel,
      },
      'footer': {'left': footerLeft, 'right': footerRight},
      'watermark': watermark,
      'scenes': [
        for (final s in scenes)
          {
            'id': s.id,
            'name': s.name,
            'image': imageUrl(s),
            if (thumbUrl(s) != null) 'thumb': thumbUrl(s),
            'yaw': s.yaw,
            'pitch': s.pitch,
            if (s.fov != null) 'fov': s.fov,
            'hotspots': s.hotspots,
            'labels': s.labels,
            if (s.map != null) 'map': s.map,
            if (s.colors != null) 'colors': s.colors,
          },
      ],
    };
  }
}

List<String> _demoColors(CaptureSource preset) {
  return switch (preset) {
    CaptureSource.cyberpunk => const ['#2E1065', '#EC4899'],
    CaptureSource.starry => const ['#020617', '#1E3A8A'],
    _ => const ['#1E1B4B', '#F97316'],
  };
}

String _hexColor(int argb) =>
    '#${(argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

/// Viewer spec for the home page preview: either the multi-room demo/real
/// tour or the gallery + demo scenes.
ViewerTourSpec buildHomePreviewSpec(PanoSessionState state) {
  final tour = state.tour;
  final rooms = tour?.rooms ?? const <VrRoom>[];
  final worksById = <String, PanoWork>{
    for (final w in state.gallery) w.id: w,
  };
  final scenes = <ViewerScene>[];
  var workSceneCount = 0;

  // 1) 用户实拍/导入/拼接的全景作品（真实作品优先展示在场景条最前）
  for (final work in state.gallery) {
    if (!File(work.imagePath).existsSync()) continue;
    workSceneCount++;
    scenes.add(
      ViewerScene(
        id: 'work:${work.id}',
        name: work.title,
        source: ViewerSceneSource.file(
          path: work.imagePath,
          thumbPath: work.thumbPath,
        ),
        yaw: 180,
        pitch: 0,
      ),
    );
  }

  // 2) 多房间导览样板间（演示实景或房间关联作品）
  for (final room in rooms) {
    final work = room.workId != null ? worksById[room.workId] : null;
    final preset = room.demoSource == CaptureSource.camera
        ? CaptureSource.sunset
        : room.demoSource;
    final ViewerSceneSource source;
    if (work != null && File(work.imagePath).existsSync()) {
      source = ViewerSceneSource.file(
        path: work.imagePath,
        thumbPath: work.thumbPath,
      );
    } else {
      source = ViewerSceneSource.demo(preset);
    }
    scenes.add(
      ViewerScene(
        id: room.id,
        name: room.name,
        source: source,
        yaw: room.defaultYaw,
        pitch: room.defaultPitch,
        hotspots: [
          for (final hs in room.hotspots)
            {
              'id': hs.id,
              'target': hs.targetRoomId,
              'yaw': hs.yaw,
              'pitch': hs.pitch,
              'label': hs.label,
            },
        ],
        map: {
          'x': room.x,
          'z': room.z,
          'w': room.width,
          'd': room.depth,
          'h': room.height,
          'color': _hexColor(room.category.colorValue),
        },
        colors: source.demoPreset != null ? _demoColors(preset) : null,
      ),
    );
  }

  // 3) 无作品时兜底提供实景演示场景
  if (workSceneCount == 0) {
    const demos = [
      CaptureSource.sunset,
      CaptureSource.cyberpunk,
      CaptureSource.starry,
    ];
    for (final preset in demos) {
      scenes.add(
        ViewerScene(
          id: 'demo:${preset.name}',
          name: '${preset.label} · 实景',
          source: ViewerSceneSource.demo(preset),
          yaw: 180,
          pitch: 0,
          colors: _demoColors(preset),
        ),
      );
    }
  }

  String? startId;
  final activeWorkKey = 'work:${state.activeWorkId}';
  if (state.activeWorkId != null && scenes.any((s) => s.id == activeWorkKey)) {
    startId = activeWorkKey;
  } else if (state.activeRoomId != null &&
      scenes.any((s) => s.id == state.activeRoomId)) {
    startId = state.activeRoomId;
  } else if (state.activeWorkId == null) {
    final demoSrc = state.activeDemoSource == CaptureSource.camera
        ? CaptureSource.sunset
        : state.activeDemoSource;
    final demoKey = 'demo:${demoSrc.name}';
    if (scenes.any((s) => s.id == demoKey)) startId = demoKey;
  }

  final title = state.activeWorkId != null &&
          scenes.any((s) => s.id == activeWorkKey)
      ? state.activeSceneTitle
      : (state.activeRoom?.name ?? tour?.title ?? state.activeSceneTitle);

  return ViewerTourSpec(
    title: title,
    startScene: startId ?? (scenes.isEmpty ? null : scenes.first.id),
    scenes: scenes,
    infoTitle: 'PANO 360 · VR 实景漫游',
    infoSubtitle: '$workSceneCount 张实景全景 · ${rooms.length} 个样板间 · 支持热点跳转',
    infoAction: 'export',
    infoActionLabel: '导出',
    showBack: false,
    showGallery: true,
    addScene: true,
    editHotspots: true,
    dollhouse: rooms.isNotEmpty,
    filterId: state.filter.name,
  );
}

/// Viewer spec for a VR space tour (captured points with sequential hotspots,
/// labels and a schematic 2D plan).
ViewerTourSpec buildSpaceTourSpec(VrSpace space, {String? activePointId}) {
  final scenes = <ViewerScene>[];
  for (final point in space.points) {
    if (!File(point.imagePath).existsSync()) continue;
    final hotspots = buildSequentialHotspots(space, point);
    scenes.add(
      ViewerScene(
        id: point.id,
        name: point.name,
        source: ViewerSceneSource.file(
          path: point.imagePath,
          thumbPath: point.thumbPath,
        ),
        yaw: 0,
        pitch: 0,
        hotspots: [
          for (final hs in hotspots)
            {
              'id': 'hs-${point.id}-${hs.targetPointId}',
              'target': hs.targetPointId,
              'yaw': hs.yawDeg,
              'pitch': hs.pitchDeg,
              'label': hs.label,
            },
        ],
        labels: [
          for (final l in point.labels)
            {
              'id': l.id,
              'text': l.text,
              'yaw': l.yawDeg,
              'pitch': l.pitchDeg,
            },
        ],
        map: {
          'kind': 'point',
          'index': scenes.length + 1,
          'x': point.mapX,
          'z': -point.mapY,
          'w': 2.4,
          'd': 2.4,
          'h': 2.8,
          'color': '#38BDF8',
        },
      ),
    );
  }
  String? start;
  if (activePointId != null && scenes.any((s) => s.id == activePointId)) {
    start = activePointId;
  } else if (scenes.isNotEmpty) {
    final coverId = space.coverPointId;
    start = scenes.any((s) => s.id == coverId) ? coverId : scenes.first.id;
  }
  return ViewerTourSpec(
    title: space.name,
    startScene: start,
    scenes: scenes,
    infoTitle: space.name,
    infoSubtitle:
        '${space.points.length} 个点位 · ${space.category.label} · 360° 实景漫游',
    infoAction: 'share',
    infoActionLabel: '分享',
    showGallery: false,
    addLabel: true,
    dollhouse: true,
    plan: true,
    filterId: 'none',
  );
}

/// Compact 3D review of a just-stitched panorama, before it is saved into a space.
ViewerTourSpec buildCaptureReviewSpec(PanoWork work, {String? title}) {
  final name = (title == null || title.trim().isEmpty) ? work.title : title.trim();
  return ViewerTourSpec(
    title: name,
    startScene: work.id,
    scenes: [
      ViewerScene(
        id: work.id,
        name: name,
        source: ViewerSceneSource.file(
          path: work.imagePath,
          thumbPath: work.thumbPath,
        ),
        yaw: 180,
        pitch: 0,
      ),
    ],
    showBack: false,
    showRefresh: false,
    showTopbar: false,
    showStrip: false,
    showInfo: false,
    showWatermark: false,
    showFooter: false,
    autoRotate: true,
    planet: true,
    filter: true,
    filterId: 'none',
  );
}
