import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';
import 'package:just_audio/just_audio.dart';

import '../services/app_player.dart';
import '../services/generation_service.dart';
import '../services/job_store.dart';
import '../services/library.dart';
import '../services/local_prefs.dart';
import '../services/voice_installer.dart';
import 'create_screen.dart';
import 'generation_screen.dart';
import 'library_screen.dart';
import 'player_screen.dart';

class HomeShell extends StatefulWidget {
  const HomeShell({super.key, required this.installer});

  final VoiceInstaller installer;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  int _index = 0;
  JobMeta? _job;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 2), (_) => _refreshJob());
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _checkOnStart();
      await _askNotifications();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _refreshJob() async {
    try {
      final job = await JobStore.load();
      if (mounted) setState(() => _job = job);
    } catch (_) {
      // Se estaba escribiendo: se reintenta en el siguiente tick.
    }
  }

  /// Al abrir la app: si quedó una generación a medias (el servicio ya no está),
  /// se ofrece reanudarla.
  Future<void> _checkOnStart() async {
    JobMeta? job;
    try {
      job = await JobStore.load();
    } catch (_) {
      return;
    }
    if (job == null || !mounted) return;
    setState(() => _job = job);
    if (job.status != JobMeta.running || await FlutterForegroundTask.isRunningService) return;
    if (!mounted) return;

    final resume = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (c) => AlertDialog(
        title: const Text('Generación interrumpida'),
        content: Text(
          '«${job!.title}» se quedó al ${(job.fraction * 100).round()} %. '
          '¿Quieres continuar desde donde se quedó?',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Descartar')),
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Más tarde')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Continuar')),
        ],
      ),
    );
    if (!mounted || resume == null) return; // «Más tarde»: queda en la barra inferior
    if (resume) {
      await _open(launch: true);
    } else {
      await cancelGeneration();
      _refreshJob();
    }
  }

  /// Sin permiso de notificaciones, Android 13+ puede ocultar los controles de la pantalla de
  /// bloqueo y el progreso de la generación. Se pide una sola vez, explicando para qué.
  Future<void> _askNotifications() async {
    final prefs = await LocalPrefs.instance();
    if (prefs.getBool('notif_asked') == true || !mounted) return;
    if (await FlutterForegroundTask.checkNotificationPermission() == NotificationPermission.granted) return;
    if (!mounted) return;
    await prefs.setBool('notif_asked', true);
    if (!mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Notificaciones'),
        content: const Text(
          'Permítelas para poder pausar y reanudar el audio desde la pantalla de bloqueo, '
          'el desplegable y los auriculares, y para ver el progreso al generar un audiolibro.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Ahora no')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Permitir')),
        ],
      ),
    );
    if (ok == true) await FlutterForegroundTask.requestNotificationPermission();
  }

  Future<void> _open({required bool launch}) async {
    final done = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => GenerationScreen(launch: launch)),
    );
    await _refreshJob();
    if (done == true && mounted) setState(() => _index = 1);
  }

  Future<void> _onBannerTap(JobMeta job) async {
    switch (job.status) {
      case JobMeta.running:
        final serviceUp = await FlutterForegroundTask.isRunningService;
        await _open(launch: !serviceUp);
      case JobMeta.finished:
        await JobStore.clear();
        libraryRevision.value++;
        if (mounted) setState(() => _index = 1);
        await _refreshJob();
      case JobMeta.failed:
        // La pantalla de progreso muestra el error y deja reintentar o descartar.
        await _open(launch: false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final job = _job;
    return Scaffold(
      body: IndexedStack(
        index: _index,
        children: [
          CreateScreen(
            installer: widget.installer,
            onFinished: () {
              libraryRevision.value++;
              setState(() => _index = 1);
            },
          ),
          const LibraryScreen(),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const _MiniPlayer(),
          if (job != null) _JobBar(job: job, onTap: () => _onBannerTap(job)),
          NavigationBar(
            selectedIndex: _index,
            onDestinationSelected: (i) => setState(() => _index = i),
            destinations: const [
              NavigationDestination(
                icon: Icon(Icons.add_circle_outline_rounded),
                selectedIcon: Icon(Icons.add_circle_rounded),
                label: 'Crear',
              ),
              NavigationDestination(
                icon: Icon(Icons.library_music_outlined),
                selectedIcon: Icon(Icons.library_music_rounded),
                label: 'Mis audios',
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _JobBar extends StatelessWidget {
  const _JobBar({required this.job, required this.onTap});

  final JobMeta job;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final (icon, text, color) = switch (job.status) {
      JobMeta.finished => (Icons.check_circle_rounded, 'Audio listo: ${job.title}', scheme.primaryContainer),
      JobMeta.failed => (Icons.error_outline_rounded, 'Error al generar: ${job.title}', scheme.errorContainer),
      _ => (Icons.graphic_eq_rounded, 'Generando ${(job.fraction * 100).round()} %: ${job.title}', scheme.secondaryContainer),
    };
    return Material(
      color: color,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 12),
                  Expanded(child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const Icon(Icons.chevron_right_rounded),
                ],
              ),
              if (job.status == JobMeta.running) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(value: job.fraction),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// Mini reproductor: aparece mientras hay un audiolibro cargado, también fuera de su pantalla.
class _MiniPlayer extends StatelessWidget {
  const _MiniPlayer();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ValueListenableBuilder<AudioEntry?>(
      valueListenable: AppPlayer.current,
      builder: (context, entry, _) {
        if (entry == null) return const SizedBox.shrink();
        final player = AppPlayer.instance;
        return Material(
          color: scheme.tertiaryContainer,
          child: InkWell(
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => PlayerScreen(entry: entry)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                StreamBuilder<Duration>(
                  stream: player.positionStream,
                  builder: (context, pos) {
                    final total = player.duration?.inMilliseconds ?? 0;
                    final v = total > 0 ? (pos.data?.inMilliseconds ?? 0) / total : 0.0;
                    return LinearProgressIndicator(value: v.clamp(0.0, 1.0), minHeight: 2);
                  },
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
                  child: Row(
                    children: [
                      const Icon(Icons.headphones_rounded, size: 20),
                      const SizedBox(width: 12),
                      Expanded(child: Text(entry.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      StreamBuilder<PlayerState>(
                        stream: player.playerStateStream,
                        builder: (context, snap) {
                          final playing = snap.data?.playing ?? false;
                          return IconButton(
                            tooltip: playing ? 'Pausa' : 'Reproducir',
                            icon: Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                            onPressed: () => playing ? player.pause() : player.play(),
                          );
                        },
                      ),
                      IconButton(
                        tooltip: 'Cerrar',
                        icon: const Icon(Icons.close_rounded),
                        onPressed: AppPlayer.close,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
