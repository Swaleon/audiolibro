import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../services/generation_service.dart';
import '../services/job_store.dart';
import '../services/library.dart';
import '../services/local_prefs.dart';
import 'player_screen.dart';

/// Muestra el progreso de la generación en curso.
///
/// La generación en sí corre en un servicio en segundo plano; esta pantalla solo
/// lee su estado, así que se puede cerrar y volver a abrir sin interrumpirla.
/// Con [launch] arranca (o reanuda) el servicio; sin él, solo se conecta a uno existente.
class GenerationScreen extends StatefulWidget {
  const GenerationScreen({super.key, this.launch = true});

  final bool launch;

  @override
  State<GenerationScreen> createState() => _GenerationScreenState();
}

class _GenerationScreenState extends State<GenerationScreen> {
  Timer? _timer;
  JobMeta? _meta;
  String? _fatal;
  final _clock = Stopwatch();
  int _doneAtStart = -1;
  int _missingTicks = 0; // segundos seguidos con el trabajo «en curso» pero sin servicio
  int _restarts = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      if (widget.launch) {
        await _requestPermissions();
        final meta = await JobStore.load();
        if (meta == null) throw StateError('No hay ninguna generación pendiente.');
        await startGenerationService(meta.title);
      }
    } catch (e) {
      if (mounted) setState(() => _fatal = '$e');
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    await _poll();
  }

  Future<void> _requestPermissions() async {
    if (await FlutterForegroundTask.checkNotificationPermission() !=
        NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
    if (await FlutterForegroundTask.isIgnoringBatteryOptimizations) return;
    final prefs = await LocalPrefs.instance();
    if (prefs.getBool('battery_asked') == true || !mounted) return;
    await prefs.setBool('battery_asked', true);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Para que no se corte en segundo plano'),
        content: const Text(
          'Algunos móviles detienen las apps cuando no las usas. Permite que '
          'Audiolibro ignore el ahorro de batería para que la generación termine '
          'aunque uses otras apps o bloquees la pantalla.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Ahora no')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Permitir')),
        ],
      ),
    );
    if (ok == true) await FlutterForegroundTask.requestIgnoreBatteryOptimization();
  }

  Future<void> _poll() async {
    try {
      final meta = await JobStore.load();
      if (!mounted) return;
      if (meta != null && _doneAtStart < 0) {
        _doneAtStart = meta.done;
        _clock.start();
      }
      setState(() => _meta = meta);
      if (meta == null || meta.status != JobMeta.running) {
        _timer?.cancel();
        return;
      }
      // Si Android detuvo el servicio (límite de tiempo, falta de memoria…), se relanza solo.
      if (await FlutterForegroundTask.isRunningService) {
        _missingTicks = 0;
      } else if (++_missingTicks >= 4) {
        _missingTicks = 0;
        if (_restarts++ < 3) {
          await startGenerationService(meta.title);
        } else {
          _timer?.cancel();
          if (mounted) setState(() => _fatal = 'El sistema detuvo la generación varias veces.');
        }
      }
    } catch (_) {
      // El archivo se estaba escribiendo: se vuelve a intentar en el siguiente tick.
    }
  }

  String get _eta {
    final m = _meta!;
    final processed = m.done - _doneAtStart;
    if (processed <= 0) return 'Calculando tiempo restante…';
    final left = Duration(
        milliseconds: (_clock.elapsedMilliseconds / processed * (m.total - m.done)).round());
    return left.inMinutes >= 1
        ? 'Quedan unos ${left.inMinutes} min'
        : 'Quedan unos ${left.inSeconds} s';
  }

  Future<void> _cancel() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('¿Cancelar la generación?'),
        content: const Text('Se perderá el audio generado hasta ahora.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Seguir')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Cancelar')),
        ],
      ),
    );
    if (ok != true) return;
    _timer?.cancel();
    await cancelGeneration();
    if (mounted) Navigator.pop(context);
  }

  /// Tras un error al arrancar: vuelve a intentarlo sin perder la selección.
  Future<void> _retry() async {
    setState(() {
      _fatal = null;
      _restarts = 0;
    });
    _timer?.cancel();
    _timer = null;
    try {
      final meta = await JobStore.load();
      if (meta == null) throw StateError('La generación ya no existe.');
      if (meta.status != JobMeta.running) await JobStore.resume();
      await startGenerationService(meta.title);
    } catch (e) {
      if (mounted) setState(() => _fatal = '$e');
      return;
    }
    _timer = Timer.periodic(const Duration(seconds: 1), (_) => _poll());
    await _poll();
  }

  Future<void> _dismiss({bool listen = false, AudioEntry? entry}) async {
    await JobStore.clear();
    if (!mounted) return;
    if (listen && entry != null) {
      Navigator.pushReplacement(
        context,
        MaterialPageRoute(builder: (_) => PlayerScreen(entry: entry)),
      );
    } else {
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final meta = _meta;
    final Widget body;
    if (_fatal != null) {
      final navigator = Navigator.of(context);
      body = _ErrorView(
        message: _fatal!,
        onRetry: _retry,
        onBack: () async {
          await cancelGeneration();
          navigator.pop();
        },
      );
    } else if (meta == null) {
      body = _timer == null
          ? const CircularProgressIndicator()
          : _ErrorView(message: 'La generación ya no existe.', onBack: () => Navigator.pop(context));
    } else if (meta.status == JobMeta.finished) {
      final entry = AudioEntry(
        path: meta.outPath,
        title: meta.title,
        seconds: meta.seconds,
        createdAt: DateTime.now(),
        voice: '',
      );
      body = _DoneView(
        entry: entry,
        onListen: () => _dismiss(listen: true, entry: entry),
        onBack: () => _dismiss(),
      );
    } else if (meta.status == JobMeta.failed) {
      body = _ErrorView(
        message: meta.error ?? 'Error desconocido',
        onRetry: meta.error?.contains('voz') == true ? null : _retry,
        onBack: () async {
          await cancelGeneration(); // borra también el audio a medias
          if (context.mounted) Navigator.pop(context);
        },
      );
    } else {
      body = _ProgressView(
        meta: meta,
        eta: _eta,
        onBackground: () => Navigator.pop(context),
        onCancel: _cancel,
      );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Generando audio')),
      body: Padding(padding: const EdgeInsets.all(24), child: Center(child: body)),
    );
  }
}

class _ProgressView extends StatelessWidget {
  const _ProgressView({
    required this.meta,
    required this.eta,
    required this.onBackground,
    required this.onCancel,
  });

  final JobMeta meta;
  final String eta;
  final VoidCallback onBackground;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(meta.title, textAlign: TextAlign.center, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 32),
        LinearProgressIndicator(
          value: meta.fraction,
          minHeight: 10,
          borderRadius: BorderRadius.circular(8),
        ),
        const SizedBox(height: 12),
        Text('${(meta.fraction * 100).round()} %  ·  ${meta.done} de ${meta.total} fragmentos'),
        const SizedBox(height: 4),
        Text(eta, style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 24),
        const Text(
          'Puedes salir de la app y usar el móvil: el audio se sigue generando en segundo '
          'plano y verás el progreso en la notificación.',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton.tonal(onPressed: onBackground, child: const Text('Seguir en segundo plano')),
        const SizedBox(height: 8),
        TextButton(onPressed: onCancel, child: const Text('Cancelar generación')),
      ],
    );
  }
}

class _DoneView extends StatelessWidget {
  const _DoneView({required this.entry, required this.onListen, required this.onBack});

  final AudioEntry entry;
  final VoidCallback onListen;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.check_circle_rounded, size: 80, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 16),
        Text('¡Audio listo!', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 8),
        Text(
          '${entry.title}\nDuración: ${formatDuration(entry.seconds)}'
          '${entry.sizeBytes > 0 ? '  ·  ${formatSize(entry.sizeBytes)}' : ''}',
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 24),
        FilledButton.icon(
          icon: const Icon(Icons.play_arrow_rounded),
          label: const Text('Escuchar ahora'),
          onPressed: onListen,
        ),
        const SizedBox(height: 8),
        TextButton(onPressed: onBack, child: const Text('Volver (se guarda en «Mis audios»)')),
      ],
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onBack, this.onRetry});

  final String message;
  final VoidCallback onBack;

  /// Si no es null, se ofrece «Reintentar» (continúa desde donde se quedó).
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.error_outline_rounded, size: 72, color: Theme.of(context).colorScheme.error),
        const SizedBox(height: 16),
        Text('No se pudo generar el audio', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(message, textAlign: TextAlign.center),
        const SizedBox(height: 24),
        if (onRetry != null) ...[
          FilledButton.icon(
            onPressed: onRetry,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Reintentar'),
          ),
          const SizedBox(height: 8),
          TextButton(onPressed: onBack, child: const Text('Descartar')),
        ] else
          FilledButton(onPressed: onBack, child: const Text('Volver')),
      ],
    );
  }
}
