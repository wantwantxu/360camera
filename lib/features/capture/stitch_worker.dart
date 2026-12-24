import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import '../../core/constants.dart';
import 'stitch_projector.dart';

/// Persistent isolate that owns the equirectangular stitcher so per-frame
/// projection and hole filling never block the UI thread.
class StitchWorker {
  StitchWorker._(this._isolate, this._commands);

  final Isolate _isolate;
  final SendPort _commands;
  int _seq = 0;
  final Map<int, Completer<Map<dynamic, dynamic>>> _pending = {};
  late final ReceivePort _replies;
  StreamSubscription<dynamic>? _sub;

  int frameCount = 0;
  double coverageRatio = 0;
  int width = PanoConstants.stitchWidth4k;
  int height = PanoConstants.stitchHeight4k;

  static Future<StitchWorker> spawn({
    int width = PanoConstants.stitchWidth4k,
    int height = PanoConstants.stitchHeight4k,
  }) async {
    final ready = ReceivePort();
    final isolate = await Isolate.spawn(_stitchWorkerMain, ready.sendPort);
    final commands = await ready.first as SendPort;
    ready.close();
    final worker = StitchWorker._(isolate, commands);
    worker._replies = ReceivePort();
    worker._sub = worker._replies.listen(worker._onReply);
    await worker._call({
      'op': 'init',
      'width': width,
      'height': height,
    });
    return worker;
  }

  Future<void> reset() async {
    final reply = await _call({'op': 'reset'});
    _applyStats(reply);
  }

  Future<void> projectRgba({
    required Uint8List rgba,
    required int imageWidth,
    required int imageHeight,
    required double yawDeg,
    required double pitchDeg,
    double rollDeg = 0,
    double? altYawDeg,
    double? diagonalFovDeg,
  }) async {
    final reply = await _call({
      'op': 'project',
      'rgba': TransferableTypedData.fromList([rgba]),
      'imageWidth': imageWidth,
      'imageHeight': imageHeight,
      'yawDeg': yawDeg,
      'pitchDeg': pitchDeg,
      'rollDeg': rollDeg,
      'altYawDeg': altYawDeg,
      'diagonalFovDeg': diagonalFovDeg,
    });
    _applyStats(reply);
  }

  Future<double> refreshCoverage() async {
    final reply = await _call({'op': 'coverage'});
    _applyStats(reply);
    return coverageRatio;
  }

  Future<Uint8List> fillAndEncodeJpeg({int quality = 90}) async {
    final reply = await _call({'op': 'fillEncode', 'quality': quality});
    _applyStats(reply);
    final packed = reply['jpeg'] as TransferableTypedData;
    return packed.materialize().asUint8List();
  }

  Future<void> dispose() async {
    try {
      await _call({'op': 'dispose'});
    } catch (_) {}
    await _sub?.cancel();
    _replies.close();
    _isolate.kill(priority: Isolate.immediate);
    for (final pending in _pending.values) {
      if (!pending.isCompleted) {
        pending.completeError(StateError('stitch worker disposed'));
      }
    }
    _pending.clear();
  }

  Future<Map<dynamic, dynamic>> _call(Map<String, dynamic> message) {
    final id = ++_seq;
    final completer = Completer<Map<dynamic, dynamic>>();
    _pending[id] = completer;
    _commands.send({
      ...message,
      'id': id,
      'reply': _replies.sendPort,
    });
    return completer.future;
  }

  void _onReply(dynamic raw) {
    if (raw is! Map) return;
    final id = raw['id'] as int?;
    if (id == null) return;
    final pending = _pending.remove(id);
    if (pending == null || pending.isCompleted) return;
    if (raw['error'] != null) {
      pending.completeError(StateError('${raw['error']}'));
    } else {
      pending.complete(raw);
    }
  }

  void _applyStats(Map<dynamic, dynamic> reply) {
    frameCount = (reply['frameCount'] as num?)?.toInt() ?? frameCount;
    coverageRatio = (reply['coverage'] as num?)?.toDouble() ?? coverageRatio;
    width = (reply['width'] as num?)?.toInt() ?? width;
    height = (reply['height'] as num?)?.toInt() ?? height;
  }
}

void _stitchWorkerMain(SendPort ready) {
  final inbox = ReceivePort();
  ready.send(inbox.sendPort);
  StitchProjector? projector;

  Map<String, dynamic> stats() => {
        'frameCount': projector?.frameCount ?? 0,
        'coverage': projector?.coverageRatio ?? 0.0,
        'width': projector?.width ?? PanoConstants.stitchWidth4k,
        'height': projector?.height ?? PanoConstants.stitchHeight4k,
      };

  inbox.listen((raw) {
    if (raw is! Map) return;
    final reply = raw['reply'] as SendPort?;
    final id = raw['id'];
    try {
      switch (raw['op'] as String?) {
        case 'init':
          projector = StitchProjector(
            width: raw['width'] as int? ?? PanoConstants.stitchWidth4k,
            height: raw['height'] as int? ?? PanoConstants.stitchHeight4k,
          );
          reply?.send({'id': id, ...stats()});
        case 'reset':
          projector?.reset();
          reply?.send({'id': id, ...stats()});
        case 'project':
          final packed = raw['rgba'] as TransferableTypedData;
          projector?.projectRgba(
            rgba: packed.materialize().asUint8List(),
            imageWidth: raw['imageWidth'] as int,
            imageHeight: raw['imageHeight'] as int,
            yawDeg: (raw['yawDeg'] as num).toDouble(),
            pitchDeg: (raw['pitchDeg'] as num).toDouble(),
            rollDeg: (raw['rollDeg'] as num?)?.toDouble() ?? 0,
            altYawDeg: (raw['altYawDeg'] as num?)?.toDouble(),
            diagonalFovDeg: (raw['diagonalFovDeg'] as num?)?.toDouble(),
          );
          reply?.send({'id': id, ...stats()});
        case 'coverage':
          reply?.send({'id': id, ...stats()});
        case 'fillEncode':
          final current = projector;
          if (current == null) {
            throw StateError('stitcher not initialised');
          }
          current.fillHoles();
          final jpeg = current.encodeJpeg(
            quality: raw['quality'] as int? ?? 90,
          );
          reply?.send({
            'id': id,
            ...stats(),
            'jpeg': TransferableTypedData.fromList([jpeg]),
          });
        case 'dispose':
          projector = null;
          reply?.send({'id': id, ...stats()});
          inbox.close();
        default:
          throw StateError('unknown stitch op ${raw['op']}');
      }
    } catch (e) {
      reply?.send({'id': id, 'error': '$e'});
    }
  });
}
