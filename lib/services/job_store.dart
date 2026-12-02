import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'tts_worker.dart' show pcmPathFor;

/// Estado de la generación en curso. Lo escribe el servicio en segundo plano
/// y lo lee la interfaz; así sobrevive aunque se cierre la pantalla o el proceso.
class JobMeta {
  JobMeta({
    required this.title,
    required this.voiceId,
    required this.speed,
    required this.outPath,
    required this.total,
    this.format = 'm4a',
    this.steps = 5,
    this.done = 0,
    this.bytes = 0,
    this.status = running,
    this.error,
    this.seconds = 0,
  });

  static const running = 'running';
  static const finished = 'done';
  static const failed = 'error';

  final String title;
  final String voiceId;
  final double speed;
  /// Ruta del audio final (.m4a o .wav).
  final String outPath;
  final int total;

  /// `m4a` (MP4/AAC, ligero) o `wav` (sin compresión).
  final String format;

  /// Pasos de síntesis de Supertonic: 3 = rápido, 5 = máxima calidad.
  final int steps;
  final int done;
  final int bytes;
  final String status;
  final String? error;
  final double seconds;

  double get fraction => total == 0 ? 0 : done / total;

  JobMeta copyWith({int? done, int? bytes, String? status, String? error, double? seconds, String? outPath}) =>
      JobMeta(
        title: title,
        voiceId: voiceId,
        speed: speed,
        outPath: outPath ?? this.outPath,
        total: total,
        format: format,
        steps: steps,
        done: done ?? this.done,
        bytes: bytes ?? this.bytes,
        status: status ?? this.status,
        error: error ?? this.error,
        seconds: seconds ?? this.seconds,
      );

  Map<String, dynamic> toJson() => {
        'title': title,
        'voiceId': voiceId,
        'speed': speed,
        'outPath': outPath,
        'total': total,
        'format': format,
        'steps': steps,
        'done': done,
        'bytes': bytes,
        'status': status,
        'error': error,
        'seconds': seconds,
      };

  factory JobMeta.fromJson(Map<String, dynamic> j) => JobMeta(
        title: j['title'] as String,
        voiceId: j['voiceId'] as String,
        speed: (j['speed'] as num).toDouble(),
        outPath: (j['outPath'] ?? j['wavPath']) as String,
        total: j['total'] as int,
        format: j['format'] as String? ?? 'wav',
        steps: j['steps'] as int? ?? 5,
        done: j['done'] as int? ?? 0,
        bytes: j['bytes'] as int? ?? 0,
        status: j['status'] as String? ?? running,
        error: j['error'] as String?,
        seconds: (j['seconds'] as num?)?.toDouble() ?? 0,
      );
}

class JobStore {
  static Future<Directory> _dir() async {
    final base = await getApplicationSupportDirectory();
    final d = Directory(p.join(base.path, 'job'));
    await d.create(recursive: true);
    return d;
  }

  static Future<File> _metaFile() async => File(p.join((await _dir()).path, 'meta.json'));
  static Future<File> _textFile() async => File(p.join((await _dir()).path, 'text.txt'));

  /// Escritura atómica: se escribe a un temporal y se renombra. Con [onlyIfExists] no hace nada
  /// si el trabajo se borró mientras tanto (cancelado desde la pantalla): así no se revive.
  static Future<void> _writeMeta(JobMeta m, {bool onlyIfExists = false}) async {
    final f = await _metaFile();
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode(m.toJson()), flush: true);
    if (onlyIfExists && !f.existsSync()) {
      await tmp.delete();
      return;
    }
    await tmp.rename(f.path);
  }

  static Future<void> create(JobMeta meta, String text) async {
    await (await _textFile()).writeAsString(text, flush: true);
    await _writeMeta(meta);
  }

  /// Devuelve null si no hay trabajo. Si el archivo está dañado (no solo a medio escribir),
  /// lo borra para que la app no se quede atascada.
  static Future<JobMeta?> load() async {
    final f = await _metaFile();
    if (!f.existsSync()) return null;
    try {
      return JobMeta.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
    } on FormatException {
      await Future<void>.delayed(const Duration(milliseconds: 300));
      try {
        if (!f.existsSync()) return null;
        return JobMeta.fromJson(jsonDecode(await f.readAsString()) as Map<String, dynamic>);
      } on FormatException {
        await _deleteState(); // sin pasar por clear(), que vuelve a llamar a load()
        return null;
      }
    }
  }

  /// Vuelve a poner en marcha un trabajo que falló, desde el último punto guardado.
  static Future<void> resume() async {
    final m = await load();
    if (m == null) return;
    await _writeMeta(JobMeta(
      title: m.title,
      voiceId: m.voiceId,
      speed: m.speed,
      outPath: m.outPath,
      total: m.total,
      format: m.format,
      steps: m.steps,
      done: m.done,
      bytes: m.bytes,
    ));
  }

  static Future<String> loadText() async => (await _textFile()).readAsString();

  /// Solo actualiza si el trabajo sigue existiendo y en curso (así no revive uno cancelado).
  static Future<void> updateProgress(int done, int bytes) async {
    final m = await load();
    if (m == null || m.status != JobMeta.running) return;
    await _writeMeta(m.copyWith(done: done, bytes: bytes), onlyIfExists: true);
  }

  /// [outPath] solo se pasa si el audio final no quedó donde se esperaba (p. ej. M4A falló y es WAV).
  static Future<void> finish(double seconds, {String? outPath}) async {
    final m = await load();
    if (m == null) return;
    await _writeMeta(m.copyWith(status: JobMeta.finished, done: m.total, seconds: seconds, outPath: outPath),
        onlyIfExists: true);
  }

  static Future<void> fail(String message) async {
    final m = await load();
    if (m == null) return;
    // El audio a medias se conserva: «Reintentar» continúa desde el último punto guardado.
    await _writeMeta(m.copyWith(status: JobMeta.failed, error: message), onlyIfExists: true);
  }

  /// Borra el trabajo. Con [deletePartial] también el audio a medias.
  static Future<void> clear({bool deletePartial = false}) async {
    if (deletePartial) {
      try {
        final m = await load();
        if (m != null) await _deletePartial(m);
      } catch (_) {}
    }
    await _deleteState();
  }

  static Future<void> _deleteState() async {
    for (final f in [await _metaFile(), await _textFile()]) {
      try {
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
  }

  static Future<void> _deletePartial(JobMeta m) async {
    final pcm = pcmPathFor(m.outPath);
    for (final path in [pcm, '$pcm.clean', '${m.outPath}.tmp', m.outPath]) {
      final f = File(path);
      if (f.existsSync()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
  }
}
