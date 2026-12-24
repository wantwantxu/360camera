import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'package:pano_360_pro/domain/app_enums.dart';
import 'package:pano_360_pro/domain/pano_work.dart';
import 'package:pano_360_pro/features/viewer/pano_tour_manifest.dart';
import 'package:pano_360_pro/features/viewer/pano_viewer_server.dart';

class _BaseOverrides extends HttpOverrides {}

Future<(int, String, List<int>)> _get(Uri uri) {
  return HttpOverrides.runZoned(
    () async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(uri);
        final res = await req.close();
        final bytes = <int>[];
        await for (final chunk in res) {
          bytes.addAll(chunk);
        }
        final ct = res.headers.contentType?.mimeType ?? '';
        final body = ct.startsWith('text/') || ct.contains('json')
            ? utf8.decode(bytes, allowMalformed: true)
            : '';
        return (res.statusCode, body, bytes);
      } finally {
        client.close(force: true);
      }
    },
    createHttpClient: (context) => _BaseOverrides().createHttpClient(context),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('PanoViewerServer serves viewer assets, manifest and images on loopback',
      () async {
    final server = PanoViewerServer.instance;
    final tmp = Directory.systemTemp.createTempSync('pano_viewer_test');
    try {
      final jpgFile = File('${tmp.path}/scene.jpg');
      final im = img.Image(width: 64, height: 32);
      img.fill(im, color: img.ColorRgb8(200, 120, 40));
      await jpgFile.writeAsBytes(img.encodeJpg(im, quality: 85));
      final thumbFile = File('${tmp.path}/thumb.jpg');
      await thumbFile.writeAsBytes(img.encodeJpg(im, quality: 70));

      final spec = ViewerTourSpec(
        title: '测试全景',
        startScene: 'room-a',
        scenes: [
          ViewerScene(
            id: 'room-a',
            name: '客厅',
            source: ViewerSceneSource.file(
              path: jpgFile.path,
              thumbPath: thumbFile.path,
            ),
            hotspots: [
              {'id': 'h1', 'target': 'room-b', 'yaw': 90, 'pitch': 0, 'label': '卧室'},
            ],
            map: {'x': 0, 'z': 0, 'w': 4, 'd': 4, 'h': 2.8, 'color': '#38BDF8'},
          ),
          ViewerScene(
            id: 'room-b',
            name: '卧室',
            source: ViewerSceneSource.demo(CaptureSource.sunset),
          ),
        ],
      );

      final opened = await server.open(spec, safeTop: 24, safeBottom: 20);
      final base = Uri.parse(opened.url);
      expect(base.host, '127.0.0.1');
      expect(base.queryParameters['sat'], '24');

      // Viewer HTML / CSS / JS / three.js assets resolve.
      final html = await _get(Uri.parse('${base.origin}/viewer/index.html'));
      expect(html.$1, 200);
      expect(html.$2, contains('viewer.js'));
      final three =
          await _get(Uri.parse('${base.origin}/viewer/three.module.min.js'));
      expect(three.$1, 200);
      expect(three.$3.length, greaterThan(500000));
      final viewerJs =
          await _get(Uri.parse('${base.origin}/viewer/viewer.js'));
      expect(viewerJs.$1, 200);

      // Manifest & images.
      final mUri = Uri.parse('${base.origin}/m/${opened.token}/manifest.json');
      final m1 = await _get(mUri);
      expect(m1.$1, 200);
      final map1 = jsonDecode(m1.$2) as Map<String, dynamic>;
      expect(map1['startScene'], 'room-a');
      expect((map1['scenes'] as List).length, 2);

      final imgA = await _get(
          Uri.parse('${base.origin}/m/${opened.token}/img/room-a'));
      expect(imgA.$1, 200);
      expect(imgA.$3.length, jpgFile.lengthSync());

      final thumbA = await _get(
          Uri.parse('${base.origin}/m/${opened.token}/thumb/room-a'));
      expect(thumbA.$1, 200);

      // Demo image served from bundled real photograph.
      final imgB = await _get(
          Uri.parse('${base.origin}/m/${opened.token}/img/room-b'));
      expect(imgB.$1, 200);
      expect(imgB.$3.length, greaterThan(100000));

      // Scene sync: manifest startScene follows the viewer's current scene,
      // and updates are served without restarting the server.
      server.setCurrentScene(opened.token, 'room-b');
      final m2 = await _get(mUri);
      expect((jsonDecode(m2.$2) as Map<String, dynamic>)['startScene'],
          'room-b');

      server.close(opened.token);
      final gone = await _get(mUri);
      expect(gone.$1, 404);

      await server.stop();
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });

  test('buildSpaceTourSpec and home spec expose expected flags', () {
    final spec = ViewerTourSpec(
      title: 'x',
      scenes: [
        ViewerScene(
          id: 'a',
          name: 'A',
          source: ViewerSceneSource.demo(CaptureSource.cyberpunk),
        ),
      ],
    );
    expect(spec.resolvedStartScene, 'a');
    expect(spec.isEmpty, isFalse);
    final json = spec.toManifestJson(
      imageUrl: (s) => '/img/${s.id}',
      thumbUrl: (s) => null,
    );
    expect(json['features']['planet'], isTrue);
    expect(json['ui']['topbar'], isTrue);
    expect(json['scenes'], hasLength(1));
  });

  test('buildCaptureReviewSpec is a compact 3D preview of one stitched work', () {
    final tmp = Directory.systemTemp.createTempSync('pano_review_spec');
    addTearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });
    final jpg = File('${tmp.path}/pano.jpg')..writeAsBytesSync(const [0xFF, 0xD8, 0xFF, 0xD9]);
    final work = PanoWork(
      id: 'w1',
      title: '客厅全景',
      createdAt: DateTime.utc(2026, 12, 24),
      imagePath: jpg.path,
      thumbPath: '',
      source: 'camera',
    );
    final spec = buildCaptureReviewSpec(work, title: '客厅');
    expect(spec.scenes, hasLength(1));
    expect(spec.showTopbar, isFalse);
    expect(spec.planet, isTrue);
    expect(spec.dollhouse, isFalse);
    final json = spec.toManifestJson(
      imageUrl: (s) => '/img/${s.id}',
      thumbUrl: (s) => null,
    );
    expect(json['ui']['topbar'], isFalse);
    expect(json['features']['planet'], isTrue);
    expect(json['features']['dollhouse'], isFalse);
  });
}
