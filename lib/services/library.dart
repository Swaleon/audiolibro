import 'dart:convert';
import 'dart:io';

import 'package:audiolibro_native/audiolibro_native.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'app_player.dart';
import 'local_prefs.dart';

/// Un audio generado, con sus metadatos (guardados en un .json junto al archivo).
class AudioEntry {
  AudioEntry({
    required this.path,
    required this.title,
    required this.seconds,
    required this.createdAt,
    required this.voice,
  });

  final String path;
  final String title;
  final double seconds;
  final DateTime createdAt;
  final String voice;

  bool get isWav => p.extension(path).toLowerCase() == '.wav';
  /// 0 si el archivo ya no existe.
  int get sizeBytes {
    try {
      return File(path).lengthSync();
    } catch (_) {
      return 0;
    }
  }
  String get fileName => p.basename(path);

  Map<String, dynamic> toJson() => {
        'title': title,
        'seconds': seconds,
        'createdAt': createdAt.toIso8601String(),
        'voice': voice,
      };
}

/// Cambia cuando la biblioteca se modifica, para que la lista se refresque.
final libraryRevision = ValueNotifier<int>(0);

class Library {
  static Future<Directory> dir() async {
    final base = await getApplicationDocumentsDirectory();
    final d = Directory(p.join(base.path, 'audios'));
    await d.create(recursive: true);
    return d;
  }

  static String safeName(String s) {
    final t = s
        .replaceAll(RegExp(r'[^\wáéíóúüñÁÉÍÓÚÜÑ \-]'), '')
        .trim()
        .replaceAll(RegExp(r'\s+'), '_');
    return t.isEmpty ? 'audio' : (t.length > 50 ? t.substring(0, 50) : t);
  }

  /// Ruta nueva para un audio; [ext] es `wav` o `m4a`.
  static Future<String> newAudioPath(String title, String ext) async {
    final d = await dir();
    final stamp = DateTime.now().millisecondsSinceEpoch;
    return p.join(d.path, '${safeName(title)}_$stamp.$ext');
  }

  /// Metadatos de cada audio: `nombre.m4a.json`. Así el WAV y su M4A convertido no comparten
  /// archivo (borrar uno ya no borra los datos del otro).
  static File _meta(String audioPath) => File('$audioPath.json');

  /// Formato antiguo (`nombre.json`), compartido por el WAV y el M4A.
  static File _legacyMeta(String audioPath) => File(p.setExtension(audioPath, '.json'));

  static Future<void> saveMeta(AudioEntry e) async {
    await _meta(e.path).writeAsString(jsonEncode(e.toJson()));
    libraryRevision.value++;
  }

  static Future<List<AudioEntry>> list() async {
    final d = await dir();
    final entries = <AudioEntry>[];
    for (final f in d.listSync().whereType<File>()) {
      final ext = p.extension(f.path).toLowerCase();
      if (ext != '.wav' && ext != '.m4a') continue;
      var title = p.basenameWithoutExtension(f.path);
      var seconds = 0.0;
      var created = f.lastModifiedSync();
      var voice = '';
      try {
        final meta = _meta(f.path).existsSync() ? _meta(f.path) : _legacyMeta(f.path);
        final m = jsonDecode(await meta.readAsString()) as Map;
        title = m['title'] as String? ?? title;
        seconds = (m['seconds'] as num?)?.toDouble() ?? 0;
        created = DateTime.tryParse(m['createdAt'] as String? ?? '') ?? created;
        voice = m['voice'] as String? ?? '';
      } catch (_) {}
      entries.add(AudioEntry(
          path: f.path,
          title: title,
          seconds: seconds,
          createdAt: created,
          voice: voice));
    }
    entries.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return entries;
  }

  static Future<void> delete(AudioEntry e) async {
    if (AppPlayer.currentPath == e.path) await AppPlayer.close();
    final files = [File(e.path), _meta(e.path)];
    // El .json antiguo solo se borra si no queda el otro formato del mismo audio.
    final sibling = p.setExtension(e.path, e.isWav ? '.m4a' : '.wav');
    if (!File(sibling).existsSync()) files.add(_legacyMeta(e.path));
    for (final f in files) {
      try {
        if (f.existsSync()) await f.delete();
      } catch (_) {}
    }
    try {
      await (await LocalPrefs.instance()).remove(AppPlayer.posKey(e.path));
    } catch (_) {}
    libraryRevision.value++;
  }

  /// Convierte un WAV a M4A (AAC) y conserva ambos.
  static Future<AudioEntry> convertToM4a(AudioEntry wav) async {
    final out = p.setExtension(wav.path, '.m4a');
    await AudiolibroNative.encodeWavToM4a(wavPath: wav.path, outPath: out);
    final e = AudioEntry(
      path: out,
      title: wav.title,
      seconds: wav.seconds,
      createdAt: wav.createdAt,
      voice: wav.voice,
    );
    await saveMeta(e);
    return e;
  }

  /// Copia el audio a la carpeta Descargas/Audiolibro del móvil.
  static Future<String> saveToDownloads(AudioEntry e) async {
    final mime = e.isWav ? 'audio/wav' : 'audio/mp4';
    final name = '${safeName(e.title)}${p.extension(e.path)}';
    return AudiolibroNative.saveToDownloads(path: e.path, name: name, mime: mime);
  }

  static Future<void> share(AudioEntry e) async {
    await SharePlus.instance.share(
      ShareParams(files: [XFile(e.path)], title: e.title),
    );
  }
}

String formatDuration(double seconds) {
  final s = seconds.round();
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

String formatSize(int bytes) {
  if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
  if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
  return '${(bytes / 1024).round()} KB';
}
