import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../../core/theme/pano_colors.dart';
import 'pano_tour_manifest.dart';
import 'pano_viewer_server.dart';

/// Event posted by the embedded three.js viewer (`window.PanoBridge`).
class PanoViewerEvent {
  const PanoViewerEvent(this.type, this.data);

  final String type;
  final Map<String, dynamic> data;

  String? get sceneId => data['sceneId'] as String?;
  String? get target => data['target'] as String?;
  String? get id => data['id'] as String?;
  String? get filter => data['filter'] as String?;
  String? get text => data['text'] as String?;
  String? get via => data['via'] as String?;
  double get yaw => (data['yaw'] as num?)?.toDouble() ?? 0;
  double get pitch => (data['pitch'] as num?)?.toDouble() ?? 0;
  double get fov => (data['fov'] as num?)?.toDouble() ?? 75;

  @override
  String toString() => 'PanoViewerEvent($type, $data)';
}

/// Imperative handle for a [PanoTourView].
class PanoTourController {
  WebViewController? _web;
  bool _ready = false;

  bool get isReady => _ready;

  Future<void> refresh() async {
    if (!_ready) return;
    await _run('window.Pano && window.Pano.refresh();');
  }

  Future<void> reload() async {
    if (!_ready) return;
    await _run('window.Pano && window.Pano.reload();');
  }

  Future<void> setScene(String sceneId) async {
    if (!_ready) return;
    await _run('window.Pano && window.Pano.setScene(${jsonEncode(sceneId)});');
  }

  Future<void> setFilter(String filterId) async {
    if (!_ready) return;
    await _run('window.Pano && window.Pano.setFilter(${jsonEncode(filterId)});');
  }

  Future<void> setPaused(bool paused) async {
    await _run('window.Pano && window.Pano.setPaused(${paused ? 'true' : 'false'});');
  }

  Future<void> togglePlanet() async {
    if (!_ready) return;
    await _run('window.Pano && window.Pano.togglePlanet();');
  }

  Future<void> setAutoRotate(bool on) async {
    if (!_ready) return;
    await _run('window.Pano && window.Pano.setAutoRotate(${on ? 'true' : 'false'});');
  }

  Future<void> _run(String script) async {
    try {
      await _web?.runJavaScript(script);
    } catch (_) {
      // The page may be navigating or already disposed.
    }
  }
}

/// Full-bleed three.js VR panorama viewer hosted in a WebView.
///
/// The viewer page and panorama images are served by [PanoViewerServer] on
/// `127.0.0.1`. Whenever [spec] changes the manifest is updated on the server
/// and the page refreshes in place, preserving the current camera view.
class PanoTourView extends StatefulWidget {
  const PanoTourView({
    super.key,
    required this.spec,
    this.onEvent,
    this.controller,
    this.extraSafeBottom = 0,
  });

  final ViewerTourSpec? spec;
  final ValueChanged<PanoViewerEvent>? onEvent;
  final PanoTourController? controller;

  /// Extra bottom inset so viewer tools stay above Flutter sheets.
  final double extraSafeBottom;

  @override
  State<PanoTourView> createState() => _PanoTourViewState();
}

class _PanoTourViewState extends State<PanoTourView> {
  WebViewController? _web;
  String? _token;
  bool _ready = false;
  bool _failed = false;
  String? _error;
  bool _needsRefreshOnReady = false;
  String? _lastSignature;
  int _openSeq = 0;

  @override
  void initState() {
    super.initState();
    widget.controller?._web = null;
    widget.controller?._ready = false;
    if (_hasSpec) _open();
  }

  bool get _hasSpec {
    final spec = widget.spec;
    return spec != null && !spec.isEmpty;
  }

  Future<void> _open() async {
    final spec = widget.spec;
    if (spec == null || spec.isEmpty) return;
    final seq = ++_openSeq;
    _lastSignature = spec.signature;
    try {
      final WebViewController controller;
      try {
        controller = WebViewController()
          ..setJavaScriptMode(JavaScriptMode.unrestricted)
          ..setBackgroundColor(const Color(0xFF07090D))
          ..addJavaScriptChannel('PanoBridge', onMessageReceived: _onMessage)
          ..setNavigationDelegate(
            NavigationDelegate(
              onNavigationRequest: (request) {
                final uri = Uri.tryParse(request.url);
                if (uri != null &&
                    (uri.host == '127.0.0.1' || uri.host == 'localhost')) {
                  return NavigationDecision.navigate;
                }
                return NavigationDecision.prevent;
              },
              onWebResourceError: (err) {
                if (err.isForMainFrame == true && mounted && seq == _openSeq) {
                  setState(() {
                    _failed = true;
                    _error = err.description;
                  });
                }
              },
            ),
          );
      } catch (e) {
        if (mounted) {
          setState(() {
            _failed = true;
            _error = '当前平台不支持内嵌 3D 全景视图';
          });
        }
        return;
      }

      final insets = MediaQuery.maybePaddingOf(context) ?? EdgeInsets.zero;
      final opened = await PanoViewerServer.instance.open(
        spec,
        safeTop: insets.top,
        safeBottom: insets.bottom + widget.extraSafeBottom,
      );
      if (!mounted || seq != _openSeq) {
        PanoViewerServer.instance.close(opened.token);
        return;
      }
      _web = controller;
      _token = opened.token;
      _ready = false;
      widget.controller?._web = controller;
      widget.controller?._ready = false;
      setState(() {
        _failed = false;
        _error = null;
      });
      await controller.loadRequest(Uri.parse(opened.url));
    } catch (e) {
      if (mounted) {
        setState(() {
          _failed = true;
          _error = '$e';
        });
      }
    }
  }

  void _onMessage(JavaScriptMessage message) {
    final Map<String, dynamic> data;
    try {
      final decoded = jsonDecode(message.message);
      if (decoded is! Map) return;
      data = Map<String, dynamic>.from(decoded);
    } catch (_) {
      return;
    }
    final type = data['type'] as String? ?? '';
    if (type == 'ready' || type == 'sceneChanged') {
      final token = _token;
      if (token != null && data['sceneId'] is String) {
        PanoViewerServer.instance.setCurrentScene(token, data['sceneId'] as String);
      }
    }
    if (type == 'ready') {
      _ready = true;
      widget.controller?._ready = true;
      if (mounted) setState(() {});
      if (_needsRefreshOnReady) {
        _needsRefreshOnReady = false;
        widget.controller?.refresh();
      }
    }
    widget.onEvent?.call(PanoViewerEvent(type, data));
  }

  void _retry() {
    final token = _token;
    if (token != null) PanoViewerServer.instance.close(token);
    _openSeq++;
    _web = null;
    _token = null;
    _ready = false;
    _failed = false;
    _error = null;
    widget.controller?._web = null;
    widget.controller?._ready = false;
    setState(() {});
    _open();
  }

  @override
  void didUpdateWidget(covariant PanoTourView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._web = null;
      oldWidget.controller?._ready = false;
      widget.controller?._web = _web;
      widget.controller?._ready = _ready;
    }
    final newSpec = widget.spec;
    if (newSpec == null || newSpec.isEmpty) return;
    if (identical(oldWidget.spec, newSpec)) return;
    final sig = newSpec.signature;
    if (sig == _lastSignature) return;
    _lastSignature = sig;
    final token = _token;
    if (token == null) {
      if (!_failed && _web == null) _open();
      return;
    }
    PanoViewerServer.instance.update(token, newSpec);
    if (_ready) {
      widget.controller?.refresh();
    } else {
      _needsRefreshOnReady = true;
    }
  }

  @override
  void dispose() {
    _openSeq++;
    final token = _token;
    if (token != null) PanoViewerServer.instance.close(token);
    if (widget.controller != null) {
      widget.controller?._web = null;
      widget.controller?._ready = false;
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasSpec) {
      return const ColoredBox(
        color: Color(0xFF07090D),
        child: Center(
          child: Text(
            '暂无可预览的全景',
            style: TextStyle(color: PanoColors.textSecondary, fontSize: 13),
          ),
        ),
      );
    }
    final web = _web;
    return ColoredBox(
      color: const Color(0xFF07090D),
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (web != null) WebViewWidget(controller: web),
          if (!_ready && !_failed)
            const _ViewerBootOverlay(text: '正在启动 3D 全景引擎…'),
          if (_failed)
            _ViewerErrorOverlay(
              message: _error ?? '3D 全景视图加载失败',
              onRetry: _retry,
            ),
        ],
      ),
    );
  }
}

class _ViewerBootOverlay extends StatelessWidget {
  const _ViewerBootOverlay({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF07090D),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 30,
              height: 30,
              child: CircularProgressIndicator(
                color: PanoColors.amber,
                strokeWidth: 2.6,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              text,
              style: const TextStyle(
                color: PanoColors.textSecondary,
                fontSize: 12,
                letterSpacing: 0.3,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ViewerErrorOverlay extends StatelessWidget {
  const _ViewerErrorOverlay({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: const Color(0xFF07090D),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.panorama_photosphere_rounded,
                color: PanoColors.textMuted,
                size: 40,
              ),
              const SizedBox(height: 12),
              Text(
                message,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: PanoColors.textSecondary,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: onRetry,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 18, vertical: 9),
                  decoration: BoxDecoration(
                    color: PanoColors.amber,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: const Text(
                    '重新载入',
                    style: TextStyle(
                      color: PanoColors.bgBase,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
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
