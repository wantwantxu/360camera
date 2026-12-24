import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;

import '../capture/demo_scene_assets.dart';
import 'pano_tour_manifest.dart';

/// Loopback HTTP server that feeds the bundled three.js viewer (assets/viewer)
/// with its manifest and panorama images from the app's private storage.
///
/// Serving over `127.0.0.1:<random port>` avoids `file://` CORS restrictions
/// inside the Android WebView, lets the viewer stream large JPEGs directly and
/// keeps everything on-device (no external network access).
class PanoViewerServer {
  PanoViewerServer._();

  static final PanoViewerServer instance = PanoViewerServer._();

  HttpServer? _server;
  Future<int>? _starting;
  int _seq = 0;
  final Map<String, _RegisteredTour> _tours = {};
  final Map<String, Uint8List> _assetCache = {};

  bool get isRunning => _server != null;
  int? get port => _server?.port;

  Future<int> ensureStarted() {
    final server = _server;
    if (server != null) return Future.value(server.port);
    return _starting ??= _start();
  }

  Future<int> _start() async {
    try {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.autoCompress = true;
      _server = server;
      server.listen((req) {
        unawaited(_handle(req));
      });
      return server.port;
    } finally {
      _starting = null;
    }
  }

  /// Registers [spec] and returns the viewer URL + token for the WebView.
  Future<({String url, String token})> open(
    ViewerTourSpec spec, {
    double safeTop = 0,
    double safeBottom = 0,
  }) async {
    final port = await ensureStarted();
    final token = 't${++_seq}';
    _tours[token] = _RegisteredTour(token, spec);
    return (
      url: 'http://127.0.0.1:$port/viewer/index.html'
          '?m=$token&sat=${safeTop.round()}&sab=${safeBottom.round()}',
      token: token,
    );
  }

  /// Records the scene currently displayed inside the WebView so manifest
  /// refreshes never jump back to a stale scene.
  void setCurrentScene(String token, String? sceneId) {
    final reg = _tours[token];
    if (reg != null) reg.currentSceneId = sceneId;
  }

  /// Replaces the manifest served for [token]; the page refreshes via JS.
  void update(String token, ViewerTourSpec spec) {
    final reg = _tours[token];
    if (reg != null) reg.spec = spec;
  }

  void close(String token) {
    _tours.remove(token);
  }

  /// Manifest JSON currently served for [token] (used by tests / debugging).
  Map<String, dynamic>? manifestFor(String token) => _tours[token]?.manifestJson();

  /// Stops the server (tests / hot restart).
  Future<void> stop() async {
    _tours.clear();
    final server = _server;
    _server = null;
    _starting = null;
    await server?.close(force: true);
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        await res.close();
        return;
      }
      final path = req.uri.path;
      if (path == '/' || path == '/viewer' || path == '/viewer/') {
        await _serveAsset(res, 'assets/viewer/index.html');
        return;
      }
      if (path.startsWith('/viewer/')) {
        final name = path.substring('/viewer/'.length);
        if (name.isEmpty ||
            name.contains('..') ||
            name.contains('/') ||
            name.contains('\\')) {
          await _notFound(res);
          return;
        }
        await _serveAsset(res, 'assets/viewer/$name');
        return;
      }
      if (path.startsWith('/m/')) {
        final parts = path.substring(3).split('/');
        if (parts.length >= 2) {
          final reg = _tours[parts[0]];
          if (reg == null) {
            await _notFound(res);
            return;
          }
          final rest = parts.sublist(1).join('/');
          if (rest == 'manifest.json') {
            await _serveJson(res, reg.manifestJson());
            return;
          }
          if (rest.startsWith('img/')) {
            await _serveSceneImage(
              res,
              reg,
              Uri.decodeComponent(rest.substring(4)),
              thumb: false,
            );
            return;
          }
          if (rest.startsWith('thumb/')) {
            await _serveSceneImage(
              res,
              reg,
              Uri.decodeComponent(rest.substring(6)),
              thumb: true,
            );
            return;
          }
        }
      }
      await _notFound(res);
    } catch (_) {
      try {
        await res.close();
      } catch (_) {
        // Response may already be closed.
      }
    }
  }

  Future<void> _serveJson(HttpResponse res, Map<String, dynamic> json) async {
    final body = utf8.encode(jsonEncode(json));
    res.statusCode = HttpStatus.ok;
    res.headers.contentType = ContentType('application', 'json', charset: 'utf-8');
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    res.headers.contentLength = body.length;
    res.add(body);
    await res.close();
  }

  Future<void> _serveAsset(HttpResponse res, String key) async {
    final bytes = await _loadAsset(key);
    if (bytes == null) {
      await _notFound(res);
      return;
    }
    res.statusCode = HttpStatus.ok;
    res.headers.contentType = ContentType.parse(_mimeFor(key));
    res.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
    res.headers.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  Future<void> _serveSceneImage(
    HttpResponse res,
    _RegisteredTour reg,
    String sceneId, {
    required bool thumb,
  }) async {
    final scene = reg.sceneById(sceneId);
    if (scene == null) {
      await _notFound(res);
      return;
    }
    final src = scene.source;
    Uint8List? bytes;
    if (thumb) {
      final tp = src.thumbPath;
      if (tp != null && tp.isNotEmpty) {
        final f = File(tp);
        if (await f.exists()) bytes = await f.readAsBytes();
      }
    } else if (src.demoPreset != null) {
      bytes = await loadDemoPanoJpeg(src.demoPreset!);
    } else if (src.path != null) {
      final f = File(src.path!);
      if (await f.exists()) bytes = await f.readAsBytes();
    }
    if (bytes == null) {
      await _notFound(res);
      return;
    }
    res.statusCode = HttpStatus.ok;
    res.headers.contentType = ContentType('image', 'jpeg');
    res.headers.set(HttpHeaders.cacheControlHeader, 'private, max-age=300');
    res.headers.contentLength = bytes.length;
    res.add(bytes);
    await res.close();
  }

  Future<Uint8List?> _loadAsset(String key) async {
    final cached = _assetCache[key];
    if (cached != null) return cached;
    try {
      final data = await rootBundle.load(key);
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      _assetCache[key] = bytes;
      return bytes;
    } catch (_) {
      // Desktop debugging / unit tests without an asset bundle: read from the
      // project directory instead.
      final file = File(key);
      if (await file.exists()) {
        final bytes = await file.readAsBytes();
        _assetCache[key] = bytes;
        return bytes;
      }
      return null;
    }
  }

  Future<void> _notFound(HttpResponse res) async {
    res.statusCode = HttpStatus.notFound;
    res.headers.contentType = ContentType.text;
    res.write('not found');
    await res.close();
  }

  String _mimeFor(String name) {
    final lower = name.toLowerCase();
    if (lower.endsWith('.html') || lower.endsWith('.htm')) {
      return 'text/html; charset=utf-8';
    }
    if (lower.endsWith('.css')) return 'text/css; charset=utf-8';
    if (lower.endsWith('.js') || lower.endsWith('.mjs')) {
      return 'text/javascript; charset=utf-8';
    }
    if (lower.endsWith('.json')) return 'application/json; charset=utf-8';
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) return 'image/jpeg';
    if (lower.endsWith('.png')) return 'image/png';
    if (lower.endsWith('.webp')) return 'image/webp';
    if (lower.endsWith('.svg')) return 'image/svg+xml';
    return 'application/octet-stream';
  }
}

class _RegisteredTour {
  _RegisteredTour(this.token, this._spec);

  final String token;
  ViewerTourSpec _spec;
  String? currentSceneId;
  Map<String, ViewerScene>? _index;

  ViewerTourSpec get spec => _spec;
  set spec(ViewerTourSpec value) {
    _spec = value;
    _index = null;
  }

  ViewerScene? sceneById(String id) {
    final index = _index ??= {for (final s in spec.scenes) s.id: s};
    return index[id];
  }

  Map<String, dynamic> manifestJson() {
    final base = '/m/$token';
    final effectiveStart = currentSceneId != null && spec.sceneById(currentSceneId) != null
        ? currentSceneId
        : spec.resolvedStartScene;
    final json = spec.toManifestJson(
      imageUrl: (s) => '$base/img/${Uri.encodeComponent(s.id)}',
      thumbUrl: (s) =>
          s.source.hasThumb ? '$base/thumb/${Uri.encodeComponent(s.id)}' : null,
    );
    json['startScene'] = effectiveStart;
    return json;
  }
}
