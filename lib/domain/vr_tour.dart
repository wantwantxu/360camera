import '../domain/app_enums.dart';

enum RoomCategory { living, dining, bedroom, kitchen, bath, balcony }

extension RoomCategoryX on RoomCategory {
  String get label => switch (this) {
        RoomCategory.living => '客厅',
        RoomCategory.dining => '餐厅',
        RoomCategory.bedroom => '卧室',
        RoomCategory.kitchen => '厨房',
        RoomCategory.bath => '卫生间',
        RoomCategory.balcony => '阳台',
      };

  int get colorValue => switch (this) {
        RoomCategory.living => 0xFFF59E0B, // amber
        RoomCategory.dining => 0xFFFB923C, // orange
        RoomCategory.bedroom => 0xFF38BDF8, // sky
        RoomCategory.kitchen => 0xFF34D399, // emerald
        RoomCategory.bath => 0xFFA78BFA, // violet
        RoomCategory.balcony => 0xFF2DD4BF, // teal
      };
}

class VrHotspot {
  const VrHotspot({
    required this.id,
    required this.targetRoomId,
    required this.yaw,
    required this.pitch,
    required this.label,
  });

  final String id;
  final String targetRoomId;
  final double yaw;
  final double pitch;
  final String label;

  VrHotspot copyWith({
    String? id,
    String? targetRoomId,
    double? yaw,
    double? pitch,
    String? label,
  }) {
    return VrHotspot(
      id: id ?? this.id,
      targetRoomId: targetRoomId ?? this.targetRoomId,
      yaw: yaw ?? this.yaw,
      pitch: pitch ?? this.pitch,
      label: label ?? this.label,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'targetRoomId': targetRoomId,
        'yaw': yaw,
        'pitch': pitch,
        'label': label,
      };

  factory VrHotspot.fromJson(Map<String, dynamic> json) => VrHotspot(
        id: json['id'] as String,
        targetRoomId: json['targetRoomId'] as String,
        yaw: (json['yaw'] as num).toDouble(),
        pitch: (json['pitch'] as num).toDouble(),
        label: json['label'] as String? ?? '前往',
      );
}

class VrRoom {
  const VrRoom({
    required this.id,
    required this.name,
    required this.category,
    this.workId,
    this.demoSource = CaptureSource.sunset,
    this.x = 0,
    this.z = 0,
    this.width = 4.2,
    this.depth = 3.8,
    this.height = 2.8,
    this.defaultYaw = 180.0,
    this.defaultPitch = 0.0,
    this.hotspots = const [],
  });

  final String id;
  final String name;
  final RoomCategory category;

  /// Linked gallery work ID (real captured/imported panorama). Null uses [demoSource].
  final String? workId;
  final CaptureSource demoSource;

  /// 3D floorplan center in meters (X = east/west, Z = north/south).
  final double x;
  final double z;
  final double width;
  final double depth;
  final double height;

  final double defaultYaw;
  final double defaultPitch;
  final List<VrHotspot> hotspots;

  double get areaSqm => width * depth;

  VrRoom copyWith({
    String? id,
    String? name,
    RoomCategory? category,
    Object? workId = _sentinel,
    CaptureSource? demoSource,
    double? x,
    double? z,
    double? width,
    double? depth,
    double? height,
    double? defaultYaw,
    double? defaultPitch,
    List<VrHotspot>? hotspots,
  }) {
    return VrRoom(
      id: id ?? this.id,
      name: name ?? this.name,
      category: category ?? this.category,
      workId: identical(workId, _sentinel) ? this.workId : workId as String?,
      demoSource: demoSource ?? this.demoSource,
      x: x ?? this.x,
      z: z ?? this.z,
      width: width ?? this.width,
      depth: depth ?? this.depth,
      height: height ?? this.height,
      defaultYaw: defaultYaw ?? this.defaultYaw,
      defaultPitch: defaultPitch ?? this.defaultPitch,
      hotspots: hotspots ?? this.hotspots,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'category': category.name,
        'workId': workId,
        'demoSource': demoSource.name,
        'x': x,
        'z': z,
        'width': width,
        'depth': depth,
        'height': height,
        'defaultYaw': defaultYaw,
        'defaultPitch': defaultPitch,
        'hotspots': hotspots.map((h) => h.toJson()).toList(),
      };

  factory VrRoom.fromJson(Map<String, dynamic> json) {
    final catName = json['category'] as String? ?? 'living';
    final demoName = json['demoSource'] as String? ?? 'sunset';
    return VrRoom(
      id: json['id'] as String,
      name: json['name'] as String,
      category: RoomCategory.values.firstWhere(
        (e) => e.name == catName,
        orElse: () => RoomCategory.living,
      ),
      workId: json['workId'] as String?,
      demoSource: CaptureSource.values.firstWhere(
        (e) => e.name == demoName,
        orElse: () => CaptureSource.sunset,
      ),
      x: (json['x'] as num?)?.toDouble() ?? 0,
      z: (json['z'] as num?)?.toDouble() ?? 0,
      width: (json['width'] as num?)?.toDouble() ?? 4.2,
      depth: (json['depth'] as num?)?.toDouble() ?? 3.8,
      height: (json['height'] as num?)?.toDouble() ?? 2.8,
      defaultYaw: (json['defaultYaw'] as num?)?.toDouble() ?? 180.0,
      defaultPitch: (json['defaultPitch'] as num?)?.toDouble() ?? 0.0,
      hotspots: (json['hotspots'] as List<dynamic>? ?? const [])
          .map((e) => VrHotspot.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }
}

class VrTour {
  const VrTour({
    required this.id,
    required this.title,
    required this.rooms,
    required this.createdAt,
  });

  final String id;
  final String title;
  final List<VrRoom> rooms;
  final DateTime createdAt;

  double get totalAreaSqm => rooms.fold(0.0, (sum, r) => sum + r.areaSqm);

  VrRoom? findRoom(String? roomId) {
    if (roomId == null) return null;
    for (final r in rooms) {
      if (r.id == roomId) return r;
    }
    return null;
  }

  VrTour copyWith({
    String? id,
    String? title,
    List<VrRoom>? rooms,
    DateTime? createdAt,
  }) {
    return VrTour(
      id: id ?? this.id,
      title: title ?? this.title,
      rooms: rooms ?? this.rooms,
      createdAt: createdAt ?? this.createdAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'rooms': rooms.map((r) => r.toJson()).toList(),
        'createdAt': createdAt.toIso8601String(),
      };

  factory VrTour.fromJson(Map<String, dynamic> json) => VrTour(
        id: json['id'] as String,
        title: json['title'] as String? ?? '全屋漫游',
        rooms: (json['rooms'] as List<dynamic>? ?? const [])
            .map((e) => VrRoom.fromJson(e as Map<String, dynamic>))
            .toList(),
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? '') ??
            DateTime.now(),
      );
}

const _sentinel = Object();

/// Creates a realistic 6-room demo apartment tour with linked doorway hotspots
/// so multi-room navigation, 3D dollhouse, and transitions work out of the box.
VrTour createDefaultDemoTour() {
  return VrTour(
    id: 'demo-apartment',
    title: '全屋漫游 · 演示户型',
    createdAt: DateTime.now(),
    rooms: const [
      VrRoom(
        id: 'room-living',
        name: '客厅',
        category: RoomCategory.living,
        demoSource: CaptureSource.sunset,
        x: 0.0,
        z: 0.0,
        width: 5.4,
        depth: 4.4,
        height: 2.9,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-living-dining',
            targetRoomId: 'room-dining',
            yaw: 95,
            pitch: -12,
            label: '餐厅',
          ),
          VrHotspot(
            id: 'hs-living-balcony',
            targetRoomId: 'room-balcony',
            yaw: 180,
            pitch: -10,
            label: '阳台',
          ),
          VrHotspot(
            id: 'hs-living-master',
            targetRoomId: 'room-master',
            yaw: 265,
            pitch: -12,
            label: '主卧',
          ),
        ],
      ),
      VrRoom(
        id: 'room-dining',
        name: '餐厅',
        category: RoomCategory.dining,
        demoSource: CaptureSource.cyberpunk,
        x: 5.0,
        z: 0.0,
        width: 4.2,
        depth: 4.2,
        height: 2.9,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-dining-living',
            targetRoomId: 'room-living',
            yaw: 270,
            pitch: -12,
            label: '客厅',
          ),
          VrHotspot(
            id: 'hs-dining-kitchen',
            targetRoomId: 'room-kitchen',
            yaw: 180,
            pitch: -12,
            label: '厨房',
          ),
          VrHotspot(
            id: 'hs-dining-guest',
            targetRoomId: 'room-guest',
            yaw: 90,
            pitch: -12,
            label: '次卧',
          ),
        ],
      ),
      VrRoom(
        id: 'room-kitchen',
        name: '厨房',
        category: RoomCategory.kitchen,
        demoSource: CaptureSource.cyberpunk,
        x: 5.0,
        z: 3.9,
        width: 3.6,
        depth: 3.2,
        height: 2.7,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-kitchen-dining',
            targetRoomId: 'room-dining',
            yaw: 0,
            pitch: -12,
            label: '餐厅',
          ),
        ],
      ),
      VrRoom(
        id: 'room-balcony',
        name: '阳台',
        category: RoomCategory.balcony,
        demoSource: CaptureSource.sunset,
        x: 0.0,
        z: 3.4,
        width: 5.2,
        depth: 2.0,
        height: 2.9,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-balcony-living',
            targetRoomId: 'room-living',
            yaw: 0,
            pitch: -12,
            label: '客厅',
          ),
        ],
      ),
      VrRoom(
        id: 'room-master',
        name: '主卧',
        category: RoomCategory.bedroom,
        demoSource: CaptureSource.starry,
        x: -4.8,
        z: 0.4,
        width: 4.4,
        depth: 4.6,
        height: 2.8,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-master-living',
            targetRoomId: 'room-living',
            yaw: 90,
            pitch: -12,
            label: '客厅',
          ),
          VrHotspot(
            id: 'hs-master-bath',
            targetRoomId: 'room-bath',
            yaw: 215,
            pitch: -14,
            label: '卫生间',
          ),
        ],
      ),
      VrRoom(
        id: 'room-guest',
        name: '次卧',
        category: RoomCategory.bedroom,
        demoSource: CaptureSource.starry,
        x: 9.2,
        z: -0.2,
        width: 3.8,
        depth: 4.0,
        height: 2.8,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-guest-dining',
            targetRoomId: 'room-dining',
            yaw: 270,
            pitch: -12,
            label: '餐厅',
          ),
        ],
      ),
      VrRoom(
        id: 'room-bath',
        name: '卫生间',
        category: RoomCategory.bath,
        demoSource: CaptureSource.cyberpunk,
        x: -4.8,
        z: -3.5,
        width: 3.2,
        depth: 2.8,
        height: 2.6,
        defaultYaw: 180,
        hotspots: [
          VrHotspot(
            id: 'hs-bath-master',
            targetRoomId: 'room-master',
            yaw: 0,
            pitch: -14,
            label: '主卧',
          ),
        ],
      ),
    ],
  );
}
