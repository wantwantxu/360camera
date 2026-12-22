import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/pano_colors.dart';
import '../../../domain/app_enums.dart';
import '../../../domain/vr_tour.dart';
import '../../../widgets/glass.dart';
import '../../session/pano_session.dart';

Future<void> openAddRoomSheet(BuildContext context, WidgetRef ref) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => const _AddRoomSheet(),
  );
}

Future<void> openAddHotspotSheet(BuildContext context, WidgetRef ref) async {
  await showModalBottomSheet<void>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => const _AddHotspotSheet(),
  );
}

class _AddRoomSheet extends ConsumerStatefulWidget {
  const _AddRoomSheet();

  @override
  ConsumerState<_AddRoomSheet> createState() => _AddRoomSheetState();
}

class _AddRoomSheetState extends ConsumerState<_AddRoomSheet> {
  final _nameCtrl = TextEditingController(text: '书房');
  RoomCategory _category = RoomCategory.bedroom;
  String? _selectedWorkId;
  CaptureSource _demoSource = CaptureSource.sunset;
  bool _autoLink = true;

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final gallery = ref.watch(panoSessionProvider.select((s) => s.gallery));
    final notifier = ref.read(panoSessionProvider.notifier);

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: GlassPanel(
        borderRadius: 20,
        opacity: 0.96,
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Text('新增房间节点', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close, color: PanoColors.textSecondary),
                    ),
                  ],
                ),
                TextField(
                  controller: _nameCtrl,
                  style: const TextStyle(color: Colors.white),
                  decoration: InputDecoration(
                    labelText: '房间名称',
                    labelStyle: const TextStyle(color: PanoColors.textSecondary),
                    filled: true,
                    fillColor: PanoColors.bgCard,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide: const BorderSide(color: PanoColors.borderSubtle),
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                const Text('空间类型', style: TextStyle(color: PanoColors.textMuted, fontSize: 12)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final c in RoomCategory.values)
                      ChoiceChip(
                        label: Text(c.label),
                        selected: _category == c,
                        selectedColor: Color(c.colorValue).withValues(alpha: 0.28),
                        onSelected: (_) => setState(() => _category = c),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text('绑定全景图源', style: TextStyle(color: PanoColors.textMuted, fontSize: 12)),
                const SizedBox(height: 6),
                if (gallery.isNotEmpty) ...[
                  SizedBox(
                    height: 64,
                    child: ListView.separated(
                      scrollDirection: Axis.horizontal,
                      itemCount: gallery.length,
                      separatorBuilder: (_, _) => const SizedBox(width: 8),
                      itemBuilder: (context, i) {
                        final w = gallery[i];
                        final selected = _selectedWorkId == w.id;
                        return GestureDetector(
                          onTap: () => setState(() => _selectedWorkId = w.id),
                          child: Container(
                            width: 96,
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: selected ? PanoColors.amber : PanoColors.borderSubtle,
                                width: selected ? 2 : 1,
                              ),
                              image: DecorationImage(
                                image: FileImage(File(w.thumbPath)),
                                fit: BoxFit.cover,
                              ),
                            ),
                            alignment: Alignment.bottomCenter,
                            child: Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                              color: Colors.black54,
                              child: Text(
                                w.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 9, color: Colors.white),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
                Wrap(
                  spacing: 8,
                  children: [
                    for (final s in [CaptureSource.sunset, CaptureSource.cyberpunk, CaptureSource.starry])
                      ChoiceChip(
                        label: Text(s.label),
                        selected: _selectedWorkId == null && _demoSource == s,
                        onSelected: (_) => setState(() {
                          _selectedWorkId = null;
                          _demoSource = s;
                        }),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _autoLink,
                  onChanged: (v) => setState(() => _autoLink = v),
                  activeThumbColor: PanoColors.amber,
                  title: const Text('自动与当前房间创建双向热点', style: TextStyle(fontSize: 13)),
                ),
                const SizedBox(height: 10),
                FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: PanoColors.amber,
                    foregroundColor: PanoColors.bgBase,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                  ),
                  onPressed: () async {
                    final name = _nameCtrl.text.trim().isEmpty
                        ? _category.label
                        : _nameCtrl.text.trim();
                    await notifier.addRoomToTour(
                      name: name,
                      category: _category,
                      workId: _selectedWorkId,
                      demoSource: _demoSource,
                      autoLinkToCurrent: _autoLink,
                    );
                    if (context.mounted) Navigator.pop(context);
                  },
                  child: const Text('添加到全屋户型', style: TextStyle(fontWeight: FontWeight.w800)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _AddHotspotSheet extends ConsumerWidget {
  const _AddHotspotSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(panoSessionProvider);
    final notifier = ref.read(panoSessionProvider.notifier);
    final tour = state.tour;
    final others = tour?.rooms.where((r) => r.id != state.activeRoomId).toList() ?? const [];

    return GlassPanel(
      borderRadius: 20,
      opacity: 0.96,
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Text('在当前视角放置跳转热点', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close, color: PanoColors.textSecondary),
                ),
              ],
            ),
            Text(
              '当前准星方向：Yaw ${state.yaw.toStringAsFixed(0)}° / Pitch ${state.pitch.toStringAsFixed(0)}°',
              style: const TextStyle(color: PanoColors.textSecondary, fontSize: 12, fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            if (others.isEmpty)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 16),
                child: Text('请先添加更多房间后再放置跳转热点', textAlign: TextAlign.center),
              )
            else
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  for (final r in others)
                    ActionChip(
                      avatar: Icon(Icons.meeting_room_outlined, size: 16, color: Color(r.category.colorValue)),
                      label: Text('前往 ${r.name}'),
                      onPressed: () async {
                        await notifier.addHotspotAtCurrentView(
                          targetRoomId: r.id,
                          label: r.name,
                        );
                        if (context.mounted) Navigator.pop(context);
                      },
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
