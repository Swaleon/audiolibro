import 'package:flutter/material.dart';

import '../services/library.dart';
import 'player_screen.dart';

class LibraryScreen extends StatefulWidget {
  const LibraryScreen({super.key});

  @override
  State<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends State<LibraryScreen> {
  List<AudioEntry>? _entries;
  final _busy = <String>{};

  @override
  void initState() {
    super.initState();
    libraryRevision.addListener(_reload);
    _reload();
  }

  @override
  void dispose() {
    libraryRevision.removeListener(_reload);
    super.dispose();
  }

  Future<void> _reload() async {
    final list = await Library.list();
    if (mounted) setState(() => _entries = list);
  }

  void _toast(String msg) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));

  Future<void> _run(AudioEntry e, Future<void> Function() action) async {
    setState(() => _busy.add(e.path));
    try {
      await action();
    } catch (err) {
      _toast('Error: $err');
    } finally {
      if (mounted) setState(() => _busy.remove(e.path));
    }
  }

  Future<void> _onAction(AudioEntry e, String action) async {
    switch (action) {
      case 'share':
        await _run(e, () => Library.share(e));
      case 'save':
        await _run(e, () async {
          final where = await Library.saveToDownloads(e);
          _toast('Guardado en $where');
        });
      case 'm4a':
        await _run(e, () async {
          final out = await Library.convertToM4a(e);
          _toast('Creado ${out.fileName} (${formatSize(out.sizeBytes)})');
        });
      case 'delete':
        final ok = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('¿Eliminar este audio?'),
            content: Text(e.title),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancelar')),
              FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Eliminar')),
            ],
          ),
        );
        if (ok == true) await Library.delete(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final entries = _entries;
    return Scaffold(
      appBar: AppBar(title: const Text('Mis audios')),
      body: entries == null
          ? const Center(child: CircularProgressIndicator())
          : entries.isEmpty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(32),
                    child: Text(
                      'Todavía no has generado ningún audio.\nVe a «Crear» para empezar.',
                      textAlign: TextAlign.center,
                    ),
                  ),
                )
              : ListView.separated(
                  itemCount: entries.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (context, i) {
                    final e = entries[i];
                    final busy = _busy.contains(e.path);
                    return ListTile(
                      leading: CircleAvatar(
                        child: busy
                            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.play_arrow_rounded),
                      ),
                      title: Text(e.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                      subtitle: Text([
                        if (e.seconds > 0) formatDuration(e.seconds),
                        e.isWav ? 'WAV' : 'M4A',
                        formatSize(e.sizeBytes),
                        if (e.voice.isNotEmpty) e.voice,
                      ].join(' · ')),
                      onTap: busy
                          ? null
                          : () => Navigator.push(
                                context,
                                MaterialPageRoute(builder: (_) => PlayerScreen(entry: e)),
                              ),
                      trailing: PopupMenuButton<String>(
                        enabled: !busy,
                        onSelected: (a) => _onAction(e, a),
                        itemBuilder: (_) => [
                          const PopupMenuItem(value: 'share', child: Text('Compartir')),
                          const PopupMenuItem(value: 'save', child: Text('Guardar en Descargas')),
                          if (e.isWav)
                            const PopupMenuItem(value: 'm4a', child: Text('Convertir a M4A (más ligero)')),
                          const PopupMenuItem(value: 'delete', child: Text('Eliminar')),
                        ],
                      ),
                    );
                  },
                ),
    );
  }
}
