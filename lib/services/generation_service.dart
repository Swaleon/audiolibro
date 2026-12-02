import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../models.dart';
import 'job_store.dart';
import 'library.dart';
import 'notifier.dart';
import 'text_prep.dart';
import 'tts_worker.dart';
import 'voice_installer.dart';

const _cancelButton = 'cancel';

/// Configuración común del servicio. Se llama una vez en `main`.
void initGenerationService() {
  FlutterForegroundTask.init(
    androidNotificationOptions: AndroidNotificationOptions(
      channelId: 'audiolibro_generacion',
      channelName: 'Generación de audio',
      channelDescription: 'Progreso de los audiolibros que se están generando.',
      onlyAlertOnce: true,
    ),
    iosNotificationOptions: const IOSNotificationOptions(),
    foregroundTaskOptions: ForegroundTaskOptions(
      eventAction: ForegroundTaskEventAction.nothing(),
      allowWakeLock: true,
    ),
  );
}

/// Arranca el servicio. Falla con una excepción si Android no lo permite.
/// Si ya estaba en marcha, no hace nada (la pantalla se limita a conectarse).
Future<void> startGenerationService(String title) async {
  if (await FlutterForegroundTask.isRunningService) return;
  final result = await FlutterForegroundTask.startService(
    serviceId: 4711,
    serviceTypes: [ForegroundServiceTypes.dataSync],
    notificationTitle: 'Generando audio',
    notificationText: title,
    notificationIcon: const NotificationIcon(
      metaDataName: 'com.hector.audiolibro.NOTIFICATION_ICON',
      backgroundColor: Color(0xFF00796B),
    ),
    notificationButtons: const [NotificationButton(id: _cancelButton, text: 'Cancelar')],
    callback: generationServiceCallback,
  );
  if (result is ServiceRequestFailure) {
    throw StateError('No se pudo iniciar el servicio: ${result.error}');
  }
}

/// Cancela el trabajo: borra su estado y el audio a medias, y detiene el servicio.
Future<void> cancelGeneration() async {
  await JobStore.clear(deletePartial: true);
  if (await FlutterForegroundTask.isRunningService) {
    await FlutterForegroundTask.stopService();
  }
}

@pragma('vm:entry-point')
void generationServiceCallback() {
  FlutterForegroundTask.setTaskHandler(GenerationTaskHandler());
}

/// Se ejecuta en el motor propio del servicio: sigue vivo aunque Android
/// destruya la pantalla de la app.
class GenerationTaskHandler extends TaskHandler {
  TtsJob? _job;
  StreamSubscription<TtsEvent>? _sub;
  JobMeta? _meta;
  int _startDone = 0;
  final _watch = Stopwatch();
  var _lastSave = DateTime.fromMillisecondsSinceEpoch(0);
  var _lastNotify = DateTime.fromMillisecondsSinceEpoch(0);
  Future<void> _queue = Future.value();

  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      final meta = await JobStore.load();
      if (meta == null || meta.status != JobMeta.running) {
        await FlutterForegroundTask.stopService();
        return;
      }
      _meta = meta;
      _startDone = meta.done;

      final chunks = splitIntoChunks(await JobStore.loadText());
      if (chunks.isEmpty) throw StateError('No hay texto que leer en la selección.');
      final installer = await VoiceInstaller.open();
      final voice = findVoice(meta.voiceId);
      if (voice == null) {
        throw StateError('La voz de este trabajo ya no está disponible. Cancélalo y genera el audio de nuevo.');
      }
      if (!installer.isVoiceReady(voice)) {
        throw StateError('La voz «${voice.name}» no está instalada. Vuelve a elegirla desde «Crear».');
      }

      _job = await TtsJob.start(
        voice: installer.pathsFor(voice),
        chunks: chunks,
        speed: meta.speed,
        outPath: meta.outPath,
        startIndex: meta.done,
        startBytes: meta.bytes,
        steps: meta.steps,
        workers: recommendedWorkers(),
        m4a: meta.format == 'm4a',
      );
      _watch.start();
      // Los eventos se procesan de uno en uno para que no se pisen al escribir el estado.
      _sub = _job!.events.listen((e) => _queue = _queue.then((_) => _onEvent(e)));
    } catch (e) {
      await _fail('$e');
    }
  }

  Future<void> _onEvent(TtsEvent e) async {
    final meta = _meta;
    if (meta == null) return;
    switch (e) {
      case TtsProgress():
        final now = DateTime.now();
        if (now.difference(_lastSave) > const Duration(seconds: 3)) {
          _lastSave = now;
          await JobStore.updateProgress(e.done, e.bytes);
        }
        if (now.difference(_lastNotify) > const Duration(seconds: 1)) {
          _lastNotify = now;
          final pct = (e.done * 100 / e.total).floor();
          FlutterForegroundTask.updateService(
            notificationTitle: 'Generando audio · $pct %',
            notificationText: '${meta.title} · ${_eta(e.done, e.total)}',
          );
        }
      case TtsDone():
        // Si se canceló mientras se terminaba, no se guarda nada.
        if (await JobStore.load() == null) {
          await FlutterForegroundTask.stopService();
          return;
        }
        await JobStore.finish(e.seconds, outPath: e.path == meta.outPath ? null : e.path);
        await Library.saveMeta(AudioEntry(
          path: e.path,
          title: meta.title,
          seconds: e.seconds,
          createdAt: DateTime.now(),
          voice: findVoice(meta.voiceId)?.name ?? '',
        ));
        // Antes de parar el servicio: al pararlo, su motor puede destruirse al instante.
        await notifyAudioReady(meta.title, e.seconds);
        await FlutterForegroundTask.stopService();
      case TtsError():
        await _fail(e.message);
    }
  }

  String _eta(int done, int total) {
    final processed = done - _startDone;
    if (processed <= 0) return 'calculando…';
    final left = Duration(
        milliseconds: (_watch.elapsedMilliseconds / processed * (total - done)).round());
    return left.inMinutes >= 1 ? 'quedan ~${left.inMinutes} min' : 'quedan ~${left.inSeconds} s';
  }

  Future<void> _fail(String message) async {
    await JobStore.fail(message);
    await notifyGenerationFailed(_meta?.title ?? 'Audiolibro');
    await FlutterForegroundTask.stopService();
  }

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {
    // Si el trabajo no terminó (p. ej. el límite de Android para estos servicios),
    // su estado queda guardado y se puede reanudar al abrir la app.
    await _sub?.cancel();
    _job?.cancel();
    if (isTimeout && _meta != null) await notifyGenerationPaused(_meta!.title);
  }

  @override
  void onNotificationButtonPressed(String id) {
    if (id == _cancelButton) {
      _job?.cancel();
      cancelGeneration();
    }
  }

  @override
  void onNotificationPressed() => FlutterForegroundTask.launchApp();
}
