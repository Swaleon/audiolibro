import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'library.dart';
import 'local_prefs.dart';

/// `just_audio_background` solo admite UNA instancia de [AudioPlayer] en toda la app:
/// crear una segunda lanza «supports only a single player instance». Por eso el
/// reproductor es único y se comparte entre la pantalla de reproducción, la mini barra y la
/// prueba de voz. Nunca se debe llamar a `dispose()` sobre él.
///
/// Es `just_audio_background` quien muestra la notificación multimedia: controles en la
/// pantalla de bloqueo, en el desplegable y con los botones de los auriculares.
class AppPlayer {
  AppPlayer._();

  static final AudioPlayer instance = AudioPlayer();

  /// Ruta del audio cargado ahora, o null si lo cargado es otra cosa (p. ej. la prueba de voz).
  static String? currentPath;

  /// Audio que está cargado (para la mini barra). Null si no hay ninguno o es la prueba de voz.
  static final ValueNotifier<AudioEntry?> current = ValueNotifier(null);

  static Future<void> load(
    String path,
    String title, {
    Duration position = Duration.zero,
    Duration? duration,
    AudioEntry? entry,
  }) async {
    await savePosition(); // la del audio anterior, si había uno
    _saver?.cancel();
    currentPath = null;
    current.value = null;
    await instance.setAudioSource(
      AudioSource.file(
        path,
        tag: MediaItem(
          id: path,
          title: title,
          album: entry != null ? 'Audiolibro' : 'Prueba de voz',
          // Con la duración, la pantalla de bloqueo muestra la barra de progreso.
          duration: duration,
        ),
      ),
      initialPosition: position,
    );
    if (entry != null) {
      currentPath = path;
      current.value = entry;
      _saver?.cancel();
      _saver = Timer.periodic(const Duration(seconds: 5), (_) => savePosition());
    }
  }

  static Timer? _saver;

  static String posKey(String path) => 'pos:$path';

  /// Posición guardada de un audio (para reanudar donde se quedó).
  static Future<Duration> savedPosition(String path) async {
    final prefs = await LocalPrefs.instance();
    return Duration(milliseconds: prefs.getInt(posKey(path)) ?? 0);
  }

  /// Guarda dónde va el audio cargado. Si llegó casi al final, la próxima vez empieza de nuevo.
  static Future<void> savePosition() async {
    final path = currentPath;
    if (path == null) return;
    final dur = instance.duration;
    final pos = instance.position;
    final finished = dur != null && pos > dur - const Duration(seconds: 3);
    final prefs = await LocalPrefs.instance();
    await prefs.setInt(posKey(path), finished ? 0 : pos.inMilliseconds);
  }

  /// Detiene la reproducción y quita la mini barra y la notificación.
  static Future<void> close() async {
    await savePosition();
    _saver?.cancel();
    await instance.stop();
    currentPath = null;
    current.value = null;
  }
}
