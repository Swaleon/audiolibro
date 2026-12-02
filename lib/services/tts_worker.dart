import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:audiolibro_native/audiolibro_native.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../models.dart';
import 'audio_clean.dart';
import 'text_prep.dart';
import 'voice_installer.dart';

sealed class TtsEvent {}

class TtsProgress extends TtsEvent {
  TtsProgress(this.done, this.total, this.bytes);

  /// Fragmentos ya escritos en orden; es también el punto desde el que se puede reanudar.
  final int done;
  final int total;

  /// Bytes de audio PCM escritos hasta ahora: sirve para reanudar.
  final int bytes;
}

class TtsDone extends TtsEvent {
  TtsDone(this.path, this.seconds);

  /// Ruta del audio final. Puede ser un .wav aunque se pidiera M4A, si la codificación falló.
  final String path;
  final double seconds;
}

class TtsError extends TtsEvent {
  TtsError(this.message);
  final String message;
}

String pcmPathFor(String outPath) => '$outPath.pcm';

/// Cuántos procesos de síntesis en paralelo conviene usar: con 8 núcleos o más, dos.
/// Cada uno carga su propia copia del modelo (unos 250 MB), así que no se sube más.
int recommendedWorkers() => Platform.numberOfProcessors >= 8 ? 2 : 1;


// ------------------------------------------------------------------ mensajes con los procesos

class _WorkerInit {
  _WorkerInit(this.port, this.voice, this.steps, this.speed, this.threads);

  final SendPort port;
  final VoicePaths voice;
  final int steps;
  final double speed;
  final int threads;
}

class _Task {
  _Task(this.index, this.text);
  final int index;
  final String text;
}

class _Ready {
  _Ready(this.rate);
  final int rate;
}

class _Result {
  _Result(this.index, this.samples);
  final int index;
  final TransferableTypedData samples;
}

class _WorkerError {
  _WorkerError(this.message);
  final String message;
}

class _Worker {
  _Worker(this.isolate, this.port);

  final Isolate isolate;
  final ReceivePort port;
  SendPort? cmd;
  bool ready = false;
  bool busy = false;
  bool stopRequested = false;
}

// ------------------------------------------------------------------------------ coordinador

/// Una tarea de síntesis. Reparte los fragmentos entre varios procesos (isolates), escribe el
/// audio en orden en `<salida>.pcm` y, al terminar, lo limpia y lo entrega como WAV o M4A.
///
/// Con [startIndex] y [startBytes] continúa un trabajo interrumpido.
class TtsJob {
  TtsJob._(this._c);

  final _Coordinator _c;

  Stream<TtsEvent> get events => _c.events;

  static Future<TtsJob> start({
    required VoicePaths voice,
    required List<Chunk> chunks,
    required double speed,
    required String outPath,
    int startIndex = 0,
    int startBytes = 0,
    int steps = 5,
    int workers = 1,
    bool m4a = false,
  }) async {
    final c = _Coordinator(voice, chunks, speed, outPath, startIndex, startBytes, steps, workers, m4a);
    await c.begin();
    return TtsJob._(c);
  }

  void cancel() => _c.cancel();
}

class _Coordinator {
  _Coordinator(this.voice, this.chunks, this.speed, this.outPath, this.startIndex, this.startBytes,
      this.steps, this.workerCount, this.m4a);

  final VoicePaths voice;
  final List<Chunk> chunks;
  final double speed;
  final String outPath;
  final int startIndex;
  final int startBytes;
  final int steps;
  final int workerCount;
  final bool m4a;

  final _out = StreamController<TtsEvent>();
  Stream<TtsEvent> get events => _out.stream;

  final _workers = <_Worker>[];
  final _ready = <int, Float32List>{};
  RandomAccessFile? _pcm;
  int _rate = 0;
  int _bytes = 0;
  int _next = 0; // siguiente fragmento por enviar a un proceso
  int _written = 0; // siguiente fragmento por escribir (siempre en orden)
  bool _finishing = false;
  bool _cancelled = false;

  Future<void> begin() async {
    _bytes = startBytes;
    _next = startIndex;
    _written = startIndex;
    try {
      // Se reabre sin perder lo ya generado y se descarta lo posterior al último punto guardado.
      _pcm = File(pcmPathFor(outPath)).openSync(mode: FileMode.append);
      if (_pcm!.lengthSync() < startBytes) {
        // Falta audio ya contado (archivo borrado o incompleto): se empieza de cero en vez de
        // rellenar con silencio.
        _bytes = 0;
        _next = _written = 0;
      }
      _pcm!.truncateSync(_bytes);
      if (_written >= chunks.length) {
        _finish(); // trabajo ya completo, solo faltaba terminarlo
        return;
      }
      for (var i = 0; i < workerCount; i++) {
        await _spawnWorker();
      }
    } catch (e) {
      _fail('$e');
    }
  }

  Future<void> _spawnWorker() async {
    final rp = ReceivePort();
    final iso = await Isolate.spawn(
      _workerMain,
      _WorkerInit(rp.sendPort, voice, steps, speed, 2),
      onError: rp.sendPort,
      onExit: rp.sendPort,
      errorsAreFatal: true,
    );
    final w = _Worker(iso, rp);
    _workers.add(w);
    rp.listen((m) => _onMessage(w, m));
  }

  void _onMessage(_Worker w, Object? m) {
    if (_cancelled) {
      if (m == null) w.port.close();
      return;
    }
    if (m is SendPort) {
      w.cmd = m;
      if (w.stopRequested) m.send('stop');
    } else if (m is _Ready) {
      _rate = m.rate;
      w.ready = true;
      _pump();
    } else if (m is _Result) {
      _ready[m.index] = m.samples.materialize().asFloat32List();
      w.busy = false;
      _drain();
      _pump();
    } else if (m is _WorkerError) {
      _fail(m.message);
    } else if (m is List) {
      _fail('${m.first}'); // error no capturado en el proceso: [mensaje, traza]
    } else if (m == null) {
      w.port.close();
      if (!_finishing) _fail('El proceso de síntesis terminó de forma inesperada.');
    }
  }

  /// Da trabajo a los procesos libres, sin adelantarse demasiado a lo ya escrito.
  void _pump() {
    if (_cancelled || _finishing) return;
    for (final w in _workers) {
      if (!w.ready || w.busy || w.cmd == null) continue;
      if (_next >= chunks.length) break;
      if (_next - _written >= workerCount * 2 + 1) break;
      w.busy = true;
      w.cmd!.send(_Task(_next, chunks[_next].text));
      _next++;
    }
  }

  /// Escribe, en orden, todos los fragmentos consecutivos que ya están listos.
  void _drain() {
    while (!_cancelled && !_finishing && _ready.containsKey(_written)) {
      _writeChunk(_ready.remove(_written)!, chunks[_written]);
      _written++;
      _emit(TtsProgress(_written, chunks.length, _bytes));
    }
    if (!_cancelled && !_finishing && _written >= chunks.length) _finish();
  }

  void _writeChunk(Float32List s, Chunk c) {
    final silence = (_rate * (c.endsParagraph ? 0.55 : 0.12)).round();
    final pcm = Int16List(s.length + silence);
    for (var i = 0; i < s.length; i++) {
      pcm[i] = (s[i].clamp(-1.0, 1.0) * 32767).round();
    }
    _pcm!.writeFromSync(pcm.buffer.asUint8List());
    _pcm!.flushSync();
    _bytes += pcm.lengthInBytes;
  }

  void _emit(TtsEvent e) {
    if (!_out.isClosed) _out.add(e);
  }

  Future<void> _finish() async {
    _finishing = true;
    _stopWorkers();
    // Valores en variables locales: los cierres que se envían a otro proceso (Isolate.run) no
    // pueden usar campos de la clase, porque arrastrarían al coordinador entero (con sus puertos).
    final target = outPath;
    final pcmPath = pcmPathFor(target);
    final cleanPath = '$pcmPath.clean';
    final tmpPath = '$target.tmp';
    try {
      _pcm?.closeSync();
      _pcm = null;
      final rate = _rate == 0 ? voice.sampleRate : _rate;

      // Limpieza (filtros, puerta contra el siseo, normalizado, 44,1 -> 22,05 kHz) en otro proceso.
      // Si fallara, se usa el audio sin limpiar.
      var source = pcmPath, outRate = rate, outBytes = _bytes;
      try {
        final r = await Isolate.run(() => cleanPcm16(pcmPath, cleanPath, rate));
        source = cleanPath;
        outRate = r.rate;
        outBytes = r.bytes;
      } catch (_) {}
      if (_cancelled) return _cleanup([pcmPath, cleanPath, tmpPath]);

      final srcPath = source, sampleRate = outRate, dataBytes = outBytes;
      var finalPath = target;
      if (m4a) {
        try {
          await AudiolibroNative.encodePcmToM4a(pcmPath: srcPath, sampleRate: sampleRate, outPath: tmpPath);
          if (_cancelled) return _cleanup([pcmPath, cleanPath, tmpPath]);
          File(tmpPath).renameSync(target);
        } catch (_) {
          // Sin M4A no se pierde el trabajo: se entrega en WAV.
          final wavPath = '${target.substring(0, target.lastIndexOf('.'))}.wav';
          finalPath = wavPath;
          await Isolate.run(() => _writeWav(wavPath, srcPath, sampleRate, dataBytes));
        }
      } else {
        await Isolate.run(() => _writeWav(target, srcPath, sampleRate, dataBytes));
      }
      _cleanup([pcmPath, cleanPath, tmpPath]);
      if (_cancelled) return;
      _emit(TtsDone(finalPath, outBytes / (outRate * 2)));
      await _out.close();
    } catch (e) {
      _fail('$e');
    }
  }

  void _cleanup(List<String> paths) {
    for (final p in paths) {
      try {
        final f = File(p);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  /// Pide a los procesos que terminen y liberen el modelo (memoria nativa).
  void _stopWorkers() {
    for (final w in _workers) {
      w.stopRequested = true;
      w.cmd?.send('stop');
    }
  }

  void _fail(String message) {
    if (_cancelled) return;
    _cancelled = true;
    _stopWorkers();
    try {
      _pcm?.closeSync();
    } catch (_) {}
    _pcm = null;
    _emit(TtsError(message));
    if (!_out.isClosed) _out.close();
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _stopWorkers();
    try {
      _pcm?.closeSync();
    } catch (_) {}
    _pcm = null;
    if (!_out.isClosed) _out.close();
  }
}

// ------------------------------------------------------------------------------ un proceso

void _workerMain(_WorkerInit init) {
  final cmd = ReceivePort();
  init.port.send(cmd.sendPort);
  sherpa.OfflineTts? tts;
  try {
    sherpa.initBindings();
    final v = init.voice;
    final sherpa.OfflineTtsModelConfig model;
    if (v.engine == Engine.piper) {
      model = sherpa.OfflineTtsModelConfig(
        vits: sherpa.OfflineTtsVitsModelConfig(
          model: v.piperModel,
          tokens: v.piperTokens,
          dataDir: v.dataDir,
          // Menos aleatoriedad que el valor por defecto (0.667 / 0.8): reduce el siseo y la aspereza.
          noiseScale: 0.5,
          noiseScaleW: 0.7,
        ),
        numThreads: init.threads,
        debug: false,
      );
    } else {
      model = sherpa.OfflineTtsModelConfig(
        supertonic: sherpa.OfflineTtsSupertonicModelConfig(
          durationPredictor: v.durationPredictor,
          textEncoder: v.textEncoder,
          vectorEstimator: v.vectorEstimator,
          vocoder: v.vocoder,
          ttsJson: v.ttsJson,
          unicodeIndexer: v.unicodeIndexer,
          voiceStyle: v.voiceStyle,
        ),
        numThreads: init.threads,
        debug: false,
      );
    }
    final loaded = sherpa.OfflineTts(sherpa.OfflineTtsConfig(model: model));
    tts = loaded;
    init.port.send(_Ready(loaded.sampleRate));
  } catch (e) {
    init.port.send(_WorkerError('$e'));
    cmd.close();
    return;
  }

  cmd.listen((m) {
    if (m is _Task) {
      try {
        final audio = init.voice.engine == Engine.piper
            ? tts!.generate(text: m.text, sid: init.voice.sid, speed: init.speed)
            : tts!.generateWithConfig(
                text: m.text,
                config: sherpa.OfflineTtsGenerationConfig(
                  sid: init.voice.sid,
                  speed: init.speed,
                  numSteps: init.steps,
                  extra: const {'lang': 'es'},
                ),
              );
        init.port.send(_Result(m.index, TransferableTypedData.fromList([audio.samples])));
      } catch (e) {
        init.port.send(_WorkerError('$e'));
      }
    } else if (m == 'stop') {
      tts?.free();
      tts = null;
      cmd.close();
    }
  });
}

// ------------------------------------------------------------------------------------ WAV

/// Crea el WAV (PCM 16 bit mono) copiando el audio crudo tras una cabecera de 44 bytes.
/// Se escribe en un temporal y se renombra al final: así el .wav nunca existe a medias.
void _writeWav(String wavPath, String pcmPath, int rate, int bytes) {
  final header = ByteData(44);
  void tag(int offset, String s) {
    for (var i = 0; i < 4; i++) {
      header.setUint8(offset + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  header.setUint32(4, 36 + bytes, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  header.setUint32(16, 16, Endian.little);
  header.setUint16(20, 1, Endian.little); // PCM
  header.setUint16(22, 1, Endian.little); // mono
  header.setUint32(24, rate, Endian.little);
  header.setUint32(28, rate * 2, Endian.little);
  header.setUint16(32, 2, Endian.little);
  header.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  header.setUint32(40, bytes, Endian.little);

  final tmpPath = '$wavPath.tmp';
  final out = File(tmpPath).openSync(mode: FileMode.write);
  final input = File(pcmPath).openSync();
  try {
    out.writeFromSync(header.buffer.asUint8List());
    final buf = Uint8List(1 << 20);
    var n = input.readIntoSync(buf);
    while (n > 0) {
      out.writeFromSync(buf, 0, n);
      n = input.readIntoSync(buf);
    }
    out.flushSync();
  } finally {
    input.closeSync();
    out.closeSync();
  }
  File(tmpPath).renameSync(wavPath);
}
