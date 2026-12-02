import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models.dart';

/// Carpeta de una voz ya instalada en el almacenamiento interno, y su hablante.
class VoicePaths {
  const VoicePaths(this.dir, this.sid, {this.engine = Engine.supertonic, this.dataDir = ''});

  final String dir;

  /// Hablante dentro del modelo (el modelo de Supertonic tiene 10 voces).
  final int sid;

  final Engine engine;

  /// Piper: carpeta de datos de pronunciación (espeak-ng-data).
  final String dataDir;

  /// Frecuencia de salida del motor (para reanudar un trabajo que ya estaba completo).
  int get sampleRate => engine == Engine.piper ? 22050 : 44100;

  String get durationPredictor => p.join(dir, 'duration_predictor.int8.onnx');
  String get textEncoder => p.join(dir, 'text_encoder.int8.onnx');
  String get vectorEstimator => p.join(dir, 'vector_estimator.int8.onnx');
  String get vocoder => p.join(dir, 'vocoder.int8.onnx');
  String get ttsJson => p.join(dir, 'tts.json');
  String get unicodeIndexer => p.join(dir, 'unicode_indexer.bin');
  String get voiceStyle => p.join(dir, 'voice.bin');

  String get piperModel => p.join(dir, 'model.onnx');
  String get piperTokens => p.join(dir, 'tokens.txt');
}

/// Se lanza al cancelar una descarga.
class DownloadCancelled implements Exception {
  @override
  String toString() => 'Descarga cancelada';
}

/// Permite cancelar una descarga en curso.
class CancelToken {
  bool cancelled = false;
  void cancel() => cancelled = true;
}

/// Prepara las voces en el almacenamiento de la app (sherpa-onnx necesita rutas de archivo
/// reales, no assets). Supertonic viene dentro del APK (~140 MB) y se copia al usarlo por primera
/// vez; las voces Piper se descargan de Hugging Face una sola vez y quedan guardadas.
class VoiceInstaller {
  VoiceInstaller._(this.root);

  /// Se cambia al sustituir el modelo: así nunca se usa una copia antigua.
  static const _ver = 'v3';
  static const _piperVer = 'p1';
  static const _files = [
    'duration_predictor.int8.onnx',
    'text_encoder.int8.onnx',
    'vector_estimator.int8.onnx',
    'vocoder.int8.onnx',
    'tts.json',
    'unicode_indexer.bin',
    'voice.bin',
  ];

  final Directory root;

  static Future<VoiceInstaller> open() async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory(p.join(base.path, 'voices'));
    await dir.create(recursive: true);
    return VoiceInstaller._(dir);
  }

  Directory _modelDir(Voice v) => Directory(
      p.join(root.path, '${v.model}.${v.engine == Engine.piper ? _piperVer : _ver}'));
  File _marker(Voice v) => File(p.join(_modelDir(v).path, '.ok'));
  File get _espeakMarker => File(p.join(root.path, 'espeak-ng-data', '.ok'));

  bool isVoiceReady(Voice v) =>
      _marker(v).existsSync() && (v.engine != Engine.piper || _espeakMarker.existsSync());

  /// Borra instalaciones anteriores (versiones 1.x), conservando lo vigente.
  Future<void> removeLegacy() async {
    for (final e in root.listSync()) {
      final name = p.basename(e.path);
      if (name == 'espeak-ng-data' || name.endsWith('.$_ver') || name.endsWith('.$_piperVer')) continue;
      try {
        e.deleteSync(recursive: true);
      } catch (_) {}
    }
  }

  Future<void> install(void Function(double progress, String label) onProgress) async {
    onProgress(0, 'Preparando…');
    await removeLegacy();
    onProgress(1, 'Listo');
  }

  /// Datos de pronunciación (espeak-ng) que necesitan las voces Piper; vienen en el APK.
  Future<void> _ensureEspeak() async {
    if (_espeakMarker.existsSync()) return;
    final data = await rootBundle.load('assets/voices/espeak-ng-data.zip');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    final dir = Directory(p.join(root.path, 'espeak-ng-data'));
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    for (final f in ZipDecoder().decodeBytes(bytes)) {
      final out = p.join(root.path, f.name);
      if (f.isFile) {
        await Directory(p.dirname(out)).create(recursive: true);
        await File(out).writeAsBytes(f.content as List<int>);
      } else {
        await Directory(out).create(recursive: true);
      }
    }
    await _espeakMarker.writeAsString('ok');
  }

  /// Deja la voz lista para usar. Supertonic: copia local (segundos). Piper: descarga la primera
  /// vez (necesita internet) y avisa del progreso (0-1).
  Future<void> ensureVoice(Voice v, {void Function(double progress)? onProgress, CancelToken? cancel}) async {
    if (_marker(v).existsSync() && v.engine == Engine.piper) {
      await _ensureEspeak(); // el modelo está; faltaban los datos de pronunciación
      return;
    }
    if (isVoiceReady(v)) return;
    final dir = _modelDir(v);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    await dir.create(recursive: true);
    try {
      if (v.engine == Engine.piper) {
        await _ensureEspeak();
        await _download(v, dir, onProgress, cancel ?? CancelToken());
      } else {
        for (var i = 0; i < _files.length; i++) {
          final name = _files[i];
          final data = await rootBundle.load('assets/voices/${v.model}/$name');
          await File(p.join(dir.path, name)).writeAsBytes(
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            flush: true,
          );
          onProgress?.call((i + 1) / _files.length);
        }
      }
      await _marker(v).writeAsString('ok');
    } catch (_) {
      // Sin dejar restos a medias: la próxima vez se empieza limpio.
      try {
        dir.deleteSync(recursive: true);
      } catch (_) {}
      rethrow;
    }
  }

  Future<void> _download(Voice v, Directory dir, void Function(double)? onProgress, CancelToken cancel) async {
    final base = 'https://huggingface.co/csukuangfj/${v.repo}/resolve/main';
    final files = [('${v.model}.onnx', 'model.onnx'), ('tokens.txt', 'tokens.txt')];
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      var doneBytes = 0;
      var totalBytes = v.sizeMb * 1000 * 1000; // estimado hasta conocer el tamaño real
      for (final (remote, local) in files) {
        final req = await client.getUrl(Uri.parse('$base/$remote'));
        final res = await req.close();
        if (res.statusCode != 200) {
          await res.drain<void>();
          throw HttpException('El servidor respondió ${res.statusCode}');
        }
        if (local == 'model.onnx' && res.contentLength > 0) totalBytes = res.contentLength + 1024;
        final sink = File(p.join(dir.path, local)).openWrite();
        var received = 0;
        try {
          await for (final chunk in res.timeout(const Duration(seconds: 30))) {
            if (cancel.cancelled) throw DownloadCancelled();
            sink.add(chunk);
            received += chunk.length;
            onProgress?.call(((doneBytes + received) / totalBytes).clamp(0.0, 0.99));
          }
        } finally {
          await sink.close();
        }
        if (res.contentLength > 0 && received != res.contentLength) {
          throw const HttpException('La descarga quedó incompleta. Inténtalo de nuevo.');
        }
        doneBytes += received;
      }
      onProgress?.call(1);
    } on SocketException {
      throw const HttpException('No hay conexión a internet.');
    } on TimeoutException {
      throw const HttpException('La conexión es demasiado lenta o se cortó.');
    } finally {
      client.close(force: true);
    }
  }

  VoicePaths pathsFor(Voice v) => VoicePaths(
        _modelDir(v).path,
        v.sid,
        engine: v.engine,
        dataDir: p.join(root.path, 'espeak-ng-data'),
      );
}
