import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:share_plus/share_plus.dart';

import '../../core/theme/space_theme.dart';
import '../../core/utils/angle_utils.dart';
import '../../domain/vr_space.dart';
import '../viewer/pano_tour_manifest.dart';
import '../viewer/pano_tour_view.dart';
import 'space_routes.dart';
import 'spaces_controller.dart';

class VrTourPage extends ConsumerStatefulWidget {
  const VrTourPage({
    super.key,
    required this.spaceId,
    this.initialPointId,
  });

  final String spaceId;
  final String? initialPointId;

  @override
  ConsumerState<VrTourPage> createState() => _VrTourPageState();
}

class _VrTourPageState extends ConsumerState<VrTourPage> {
  String? _currentPointId;
  bool _repairScheduled = false;
  final PanoTourController _tourController = PanoTourController();

  @override
  void initState() {
    super.initState();
    _currentPointId = widget.initialPointId;
  }

  @override
  Widget build(BuildContext context) {
    final spaces = ref.watch(spacesProvider);
    final space = spaces.byId(widget.spaceId);

    if (space == null) {
      return _Shell(
        child: spaces.loading
            ? const CircularProgressIndicator(color: SpaceColors.accent)
            : _EmptyTour(
                title: '空间不存在',
                message: '该空间可能已被删除。',
                onBack: _goBack,
              ),
      );
    }

    if (space.points.isEmpty) {
      return _Shell(
        child: _EmptyTour(
          title: '还没有可漫游的点位',
          message: '先拍摄一个点位并合成全景，再进入 VR 漫游。',
          onCapture: () => context.push(SpaceRoutes.capture(space.id)),
          onBack: _goBack,
        ),
      );
    }

    final point = space.pointById(_currentPointId) ??
        space.coverPoint ??
        space.points.first;
    if (_currentPointId != point.id && !_repairScheduled) {
      _repairScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _repairScheduled = false;
        if (mounted) setState(() => _currentPointId = point.id);
      });
    }

    return Theme(
      data: buildSpaceTheme(),
      child: AnnotatedRegion<SystemUiOverlayStyle>(
        value: const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Colors.black,
          systemNavigationBarIconBrightness: Brightness.light,
        ),
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Positioned.fill(
                child: PanoTourView(
                  spec: buildSpaceTourSpec(space, activePointId: point.id),
                  controller: _tourController,
                  onEvent: (e) => _onViewerEvent(e, space, point),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _onViewerEvent(
    PanoViewerEvent e,
    VrSpace space,
    VrPoint current,
  ) async {
    if (!mounted) return;
    switch (e.type) {
      case 'sceneChanged':
      case 'ready':
        final id = e.sceneId;
        if (id != null &&
            space.pointById(id) != null &&
            id != _currentPointId) {
          setState(() => _currentPointId = id);
        }
      case 'share':
        final target = space.pointById(e.sceneId) ?? current;
        await _sharePanorama(space, target);
      case 'exit':
        _goBack();
      case 'labelTap':
        final id = e.id;
        final point = space.pointById(e.sceneId) ?? current;
        if (id != null) {
          for (final l in point.labels) {
            if (l.id == id) {
              await _showLabelActions(space, point, l);
              return;
            }
          }
        }
      case 'addLabel':
        final point = space.pointById(e.sceneId) ?? current;
        await _addLabelAt(
          space,
          point,
          yawDeg: e.yaw,
          pitchDeg: e.pitch,
        );
      default:
        break;
    }
  }

  Future<void> _sharePanorama(VrSpace space, VrPoint point) async {
    final file = File(point.imagePath);
    if (!await file.exists()) {
      _showSnack('全景文件不存在，无法分享');
      return;
    }
    try {
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(file.path)],
          text: '${space.name} · ${point.name} · PANO 360 Pro',
        ),
      );
    } catch (e) {
      _showSnack('分享失败：$e');
    }
  }

  Future<void> _addLabelAt(
    VrSpace space,
    VrPoint point, {
    required double yawDeg,
    required double pitchDeg,
  }) async {
    final controller = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('添加标签'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '标签会固定在「${point.name}」的当前视角位置，用于标记空间内的物品、设施或说明。',
              style: const TextStyle(fontSize: 12.5, height: 1.55),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              autofocus: true,
              maxLength: 18,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                hintText: '例如：落地窗 / 消防栓 / 展示柜',
                counterText: '',
              ),
              onSubmitted: (value) {
                final trimmed = value.trim();
                Navigator.of(ctx).pop(trimmed.isEmpty ? null : trimmed);
              },
            ),
            const SizedBox(height: 6),
            Text(
              '位置：水平 ${normalizeDeg360(yawDeg).round()}° · '
              '俯仰 ${pitchDeg.round()}°',
              style: const TextStyle(
                color: SpaceColors.inkMuted,
                fontSize: 10.5,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('取消'),
          ),
          TextButton(
            onPressed: () {
              final trimmed = controller.text.trim();
              Navigator.of(ctx).pop(trimmed.isEmpty ? null : trimmed);
            },
            child: const Text('添加'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (text == null || text.isEmpty || !mounted) return;
    try {
      await ref.read(spacesProvider.notifier).addLabel(
            spaceId: space.id,
            pointId: point.id,
            text: text,
            yawDeg: yawDeg,
            pitchDeg: pitchDeg,
          );
      _showSnack('已添加标签“$text”');
    } catch (e) {
      _showSnack('添加标签失败：$e');
    }
  }

  Future<void> _showLabelActions(
    VrSpace space,
    VrPoint point,
    SpaceLabel label,
  ) async {
    final remove = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Theme(
        data: buildSpaceTheme(),
        child: Container(
          margin: const EdgeInsets.all(12),
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          decoration: BoxDecoration(
            color: SpaceColors.surface,
            borderRadius: BorderRadius.circular(22),
          ),
          child: SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const SizedBox(
                      width: 8,
                      height: 8,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: SpaceColors.accent,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        label.text,
                        style: const TextStyle(
                          color: SpaceColors.ink,
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  '${point.name} · 水平 ${label.yawDeg.round()}° · '
                  '俯仰 ${label.pitchDeg.round()}°',
                  style: const TextStyle(
                    color: SpaceColors.inkMuted,
                    fontSize: 11.5,
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () => Navigator.of(ctx).pop(false),
                        child: const Text('关闭'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: TextButton.icon(
                        onPressed: () => Navigator.of(ctx).pop(true),
                        style: TextButton.styleFrom(
                          foregroundColor: const Color(0xFFE5484D),
                        ),
                        icon: const Icon(Icons.delete_outline_rounded, size: 18),
                        label: const Text('删除标签'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (remove != true || !mounted) return;
    try {
      await ref.read(spacesProvider.notifier).removeLabel(
            space.id,
            point.id,
            label.id,
          );
      _showSnack('标签已删除');
    } catch (e) {
      _showSnack('删除标签失败：$e');
    }
  }

  void _goBack() {
    if (!mounted) return;
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(SpaceRoutes.detail(widget.spaceId));
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }
}

class _Shell extends StatelessWidget {
  const _Shell({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: buildSpaceTheme(),
      child: Scaffold(
        backgroundColor: SpaceColors.bg,
        body: SafeArea(
          child: Stack(
            children: [
              Positioned(
                left: 14,
                top: 6,
                child: Material(
                  color: SpaceColors.surface,
                  shape: const CircleBorder(),
                  elevation: 1,
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go(SpaceRoutes.home);
                      }
                    },
                    child: const SizedBox(
                      width: 42,
                      height: 42,
                      child: Icon(
                        Icons.arrow_back_rounded,
                        color: SpaceColors.ink,
                        size: 20,
                      ),
                    ),
                  ),
                ),
              ),
              Center(child: child),
            ],
          ),
        ),
      ),
    );
  }
}

class _EmptyTour extends StatelessWidget {
  const _EmptyTour({
    required this.title,
    required this.message,
    required this.onBack,
    this.onCapture,
  });

  final String title;
  final String message;
  final VoidCallback onBack;
  final VoidCallback? onCapture;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: const BoxDecoration(
              color: SpaceColors.surface,
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.panorama_photosphere_rounded,
              color: SpaceColors.inkMuted,
              size: 32,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            title,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: SpaceColors.ink,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: SpaceColors.inkSecondary,
              fontSize: 13,
              height: 1.6,
            ),
          ),
          const SizedBox(height: 18),
          if (onCapture != null) ...[
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: SpaceColors.accent,
                foregroundColor: Colors.white,
              ),
              onPressed: onCapture,
              icon: const Icon(Icons.add_a_photo_rounded, size: 18),
              label: const Text('去拍摄点位'),
            ),
            const SizedBox(height: 8),
          ],
          TextButton(onPressed: onBack, child: const Text('返回')),
        ],
      ),
    );
  }
}

