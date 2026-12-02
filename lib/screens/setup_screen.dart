import 'package:flutter/material.dart';

import '../services/voice_installer.dart';
import 'home_shell.dart';

/// Primer arranque: copia las voces del APK al almacenamiento de la app.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key});

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  VoiceInstaller? _installer;
  double _progress = 0;
  String _label = 'Preparando…';
  String? _error;

  @override
  void initState() {
    super.initState();
    _setup();
  }

  Future<void> _setup() async {
    setState(() => _error = null);
    try {
      final installer = await VoiceInstaller.open();
      // Siempre: además de los datos de pronunciación, borra voces de versiones anteriores.
      await installer.install((p, label) {
        if (mounted) {
          setState(() {
            _progress = p;
            _label = label;
          });
        }
      });
      if (mounted) setState(() => _installer = installer);
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final installer = _installer;
    if (installer != null) return HomeShell(installer: installer);

    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.headphones_rounded, size: 80, color: Theme.of(context).colorScheme.primary),
              const SizedBox(height: 16),
              Text('Audiolibro', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 32),
              if (_error != null) ...[
                Text('Error al preparar las voces:\n$_error', textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton(onPressed: _setup, child: const Text('Reintentar')),
              ] else ...[
                LinearProgressIndicator(value: _progress == 0 ? null : _progress),
                const SizedBox(height: 12),
                Text(_label),
                const SizedBox(height: 4),
                const Text('Solo ocurre la primera vez.', style: TextStyle(fontSize: 12)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
