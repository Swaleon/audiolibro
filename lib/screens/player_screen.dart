import 'dart:io';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';

import '../services/app_player.dart';
import '../services/library.dart';

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key, required this.entry});

  final AudioEntry entry;

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen> {
  final _player = AppPlayer.instance;
  String? _error;
  double _speed = 1.0;
  double? _dragValue;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    if (mounted) setState(() => _error = null);
    try {
      // Si este mismo audio ya estaba cargado (se salió y se volvió a entrar), se continúa sin recargar.
      final alreadyLoaded = AppPlayer.currentPath == widget.entry.path &&
          _player.processingState != ProcessingState.idle;
      if (!alreadyLoaded) {
        await _loadWithRetry(await AppPlayer.savedPosition(widget.entry.path));
      }
      _player.play();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  /// Un fallo puntual de carga (recursos del sistema ocupados, archivo recién escrito…)
  /// suele resolverse reintentando un instante después.
  Future<void> _loadWithRetry(Duration saved) async {
    Object? lastError;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (!File(widget.entry.path).existsSync()) {
          throw StateError('El archivo de audio ya no existe:\n${widget.entry.path}');
        }
        await AppPlayer.load(
          widget.entry.path,
          widget.entry.title,
          position: saved,
          duration: widget.entry.seconds > 0
              ? Duration(milliseconds: (widget.entry.seconds * 1000).round())
              : null,
          entry: widget.entry,
        );
        return;
      } catch (e) {
        lastError = e;
        if (e is StateError) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 1200));
      }
    }
    throw lastError!;
  }

  @override
  void dispose() {
    AppPlayer.savePosition();
    // El reproductor es compartido y no se destruye: al salir de esta pantalla el audio sigue
    // sonando y se controla desde la mini barra o la notificación.
    super.dispose();
  }

  void _seekBy(int seconds) {
    final dur = _player.duration ?? Duration.zero;
    var target = _player.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (target > dur) target = dur;
    _player.seek(target);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Reproduciendo')),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.error_outline_rounded, size: 64, color: scheme.error),
                      const SizedBox(height: 12),
                      const Text('No se pudo reproducir el audio', style: TextStyle(fontSize: 18)),
                      const SizedBox(height: 8),
                      SelectableText('$_error', textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: _init,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Reintentar'),
                      ),
                    ],
                  ),
                )
              : Column(
                  children: [
                    const Spacer(),
                    Icon(Icons.headphones_rounded, size: 120, color: scheme.primary),
                    const SizedBox(height: 24),
                    Text(
                      widget.entry.title,
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const Spacer(),
                    StreamBuilder<Duration?>(
                      stream: _player.durationStream,
                      builder: (context, durSnap) {
                        final total = durSnap.data ?? Duration.zero;
                        return StreamBuilder<Duration>(
                          stream: _player.positionStream,
                          builder: (context, posSnap) {
                            final pos = posSnap.data ?? Duration.zero;
                            final max = total.inMilliseconds.toDouble();
                            final value = (_dragValue ?? pos.inMilliseconds.toDouble())
                                .clamp(0, max <= 0 ? 1 : max)
                                .toDouble();
                            return Column(
                              children: [
                                Slider(
                                  value: value,
                                  max: max <= 0 ? 1 : max,
                                  onChanged: (v) => setState(() => _dragValue = v),
                                  onChangeEnd: (v) {
                                    _player.seek(Duration(milliseconds: v.round()));
                                    setState(() => _dragValue = null);
                                  },
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(horizontal: 16),
                                  child: Row(
                                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                    children: [
                                      Text(formatDuration(value / 1000)),
                                      Text(formatDuration(total.inSeconds.toDouble())),
                                    ],
                                  ),
                                ),
                              ],
                            );
                          },
                        );
                      },
                    ),
                    const SizedBox(height: 16),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        IconButton(
                          iconSize: 36,
                          tooltip: 'Retroceder 15 s',
                          icon: const Icon(Icons.replay_10_rounded),
                          onPressed: () => _seekBy(-15),
                        ),
                        const SizedBox(width: 16),
                        StreamBuilder<PlayerState>(
                          stream: _player.playerStateStream,
                          builder: (context, snap) {
                            final st = snap.data;
                            final loading = st == null ||
                                st.processingState == ProcessingState.loading ||
                                st.processingState == ProcessingState.buffering;
                            final playing = st?.playing ?? false;
                            final completed = st?.processingState == ProcessingState.completed;
                            return IconButton.filled(
                              iconSize: 56,
                              tooltip: playing ? 'Pausa' : 'Reproducir',
                              icon: loading
                                  ? const SizedBox(
                                      width: 40,
                                      height: 40,
                                      child: CircularProgressIndicator(strokeWidth: 3),
                                    )
                                  : Icon(playing ? Icons.pause_rounded : Icons.play_arrow_rounded),
                              onPressed: loading
                                  ? null
                                  : () {
                                      if (completed) {
                                        _player.seek(Duration.zero);
                                        _player.play();
                                      } else if (playing) {
                                        _player.pause();
                                        AppPlayer.savePosition();
                                      } else {
                                        _player.play();
                                      }
                                    },
                            );
                          },
                        ),
                        const SizedBox(width: 16),
                        IconButton(
                          iconSize: 36,
                          tooltip: 'Adelantar 15 s',
                          icon: const Icon(Icons.forward_10_rounded),
                          onPressed: () => _seekBy(15),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    SegmentedButton<double>(
                      showSelectedIcon: false,
                      segments: [
                        for (final s in const [0.75, 1.0, 1.25, 1.5, 2.0])
                          ButtonSegment(value: s, label: Text('${s}x')),
                      ],
                      selected: {_speed},
                      onSelectionChanged: (v) {
                        setState(() => _speed = v.first);
                        _player.setSpeed(_speed);
                      },
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
        ),
      ),
    );
  }
}
