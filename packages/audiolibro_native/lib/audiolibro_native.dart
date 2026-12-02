import 'package:flutter/services.dart';

/// Herramientas nativas de Android (se implementan en Java en `android/`).
///
/// Es un plugin y no código en `MainActivity` para que funcione también desde el motor de
/// Flutter del servicio en segundo plano, que es quien genera los audios.
class AudiolibroNative {
  AudiolibroNative._();

  static const _channel = MethodChannel('audiolibro/native');

  /// Convierte un WAV (el que genera la app) a M4A. Devuelve la ruta de salida.
  static Future<String> encodeWavToM4a({required String wavPath, required String outPath}) async =>
      (await _channel.invokeMethod<String>('encodeM4a', {'wav': wavPath, 'out': outPath}))!;

  /// Convierte audio PCM crudo de 16 bit mono a M4A directamente, sin crear un WAV intermedio.
  static Future<String> encodePcmToM4a({
    required String pcmPath,
    required int sampleRate,
    required String outPath,
  }) async =>
      (await _channel.invokeMethod<String>('encodePcmToM4a', {
        'pcm': pcmPath,
        'sampleRate': sampleRate,
        'out': outPath,
      }))!;

  /// Copia un archivo a Descargas/Audiolibro (Android 10+). Devuelve la ruta relativa.
  static Future<String> saveToDownloads({
    required String path,
    required String name,
    required String mime,
  }) async =>
      (await _channel.invokeMethod<String>('saveToDownloads', {
        'path': path,
        'name': name,
        'mime': mime,
      }))!;
}
