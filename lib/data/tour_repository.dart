import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../domain/vr_tour.dart';

final tourRepositoryProvider = Provider<TourRepository>((ref) {
  return TourRepository();
});

class TourRepository {
  File? _file;

  Future<File> _ensureFile() async {
    if (_file != null) return _file!;
    final docs = await getApplicationDocumentsDirectory();
    final root = Directory(p.join(docs.path, 'pano_gallery'));
    if (!await root.exists()) {
      await root.create(recursive: true);
    }
    _file = File(p.join(root.path, 'tours.json'));
    return _file!;
  }

  Future<VrTour> loadActiveTour() async {
    final file = await _ensureFile();
    if (!await file.exists()) {
      final demo = createDefaultDemoTour();
      await saveTour(demo);
      return demo;
    }
    try {
      final raw = await file.readAsString();
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final tour = VrTour.fromJson(decoded);
      if (tour.rooms.isEmpty) {
        final demo = createDefaultDemoTour();
        await saveTour(demo);
        return demo;
      }
      return tour;
    } catch (_) {
      return createDefaultDemoTour();
    }
  }

  Future<void> saveTour(VrTour tour) async {
    final file = await _ensureFile();
    await file.writeAsString(jsonEncode(tour.toJson()));
  }
}
