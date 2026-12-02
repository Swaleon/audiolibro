import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models.dart';
import '../services/app_player.dart';
import '../services/doc_loader.dart';
import '../services/job_store.dart';
import '../services/library.dart';
import '../services/local_prefs.dart';
import '../services/text_prep.dart';
import '../services/tts_worker.dart';
import '../services/voice_installer.dart';
import 'document_viewer.dart';
import 'generation_screen.dart';

enum _Scope { all, pages, chapters, range }

class CreateScreen extends StatefulWidget {
  const CreateScreen({super.key, required this.installer, required this.onFinished});

  final VoiceInstaller installer;

  /// Se llama cuando se termina un audio, para saltar a «Mis audios».
  final VoidCallback onFinished;

  @override
  State<CreateScreen> createState() => _CreateScreenState();
}

class _CreateScreenState extends State<CreateScreen> {
  LoadedDoc? _doc;
  double? _loadProgress;
  String? _error;

  _Scope _scope = _Scope.all;
  final _from = TextEditingController(text: '1');
  final _to = TextEditingController();
  final _selected = <int>{};
  String? _docPath;
  int? _paraFrom; // intervalo de párrafos elegido en el visor (Word/TXT)
  int? _paraTo;

  Voice _voice = voices.first; // Daniela (acento argentino)
  double _speed = 1.0;
  int _steps = 5; // pasos de síntesis: 3 = rápida, 5 = máxima calidad
  String _format = 'm4a'; // m4a (MP4/AAC, ligero) o wav (sin compresión)

  bool _previewing = false;
  String? _lastPreview;

  @override
  void initState() {
    super.initState();
    _restorePrefs();
  }

  /// Recuerda la última voz y ajustes elegidos.
  Future<void> _restorePrefs() async {
    try {
      final prefs = await LocalPrefs.instance();
      final voice = findVoice(prefs.getString('voiceId') ?? '');
      final speed = prefs.getString('speed');
      final steps = prefs.getInt('steps');
      final format = prefs.getString('format');
      if (!mounted) return;
      setState(() {
        if (voice != null) _voice = voice;
        final sp = double.tryParse(speed ?? '');
        if (sp != null && sp >= 0.7 && sp <= 1.5) _speed = sp;
        if (steps == 3 || steps == 5) _steps = steps!;
        if (format == 'm4a' || format == 'wav') _format = format!;
      });
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final prefs = await LocalPrefs.instance();
      await prefs.setString('voiceId', _voice.id);
      await prefs.setString('speed', _speed.toString());
      await prefs.setInt('steps', _steps);
      await prefs.setString('format', _format);
    } catch (_) {}
  }

  @override
  void dispose() {
    _from.dispose();
    _to.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    final file = await FilePicker.pickFile(
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'docx', 'txt'],
    );
    final path = file?.path;
    if (path == null) return;
    setState(() {
      _loadProgress = 0;
      _error = null;
      _doc = null;
    });
    try {
      final doc = await loadDocument(
        path,
        onProgress: (v) {
          if (mounted) setState(() => _loadProgress = v);
        },
      );
      if (!mounted) return;
      setState(() {
        _doc = doc;
        _docPath = path;
        _paraFrom = _paraTo = null;
        _scope = _Scope.all;
        _selected.clear();
        _from.text = '1';
        _to.text = doc.pageCount > 0 ? '${doc.pageCount}' : '';
        _loadProgress = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = 'No se pudo abrir el documento: $e';
        _loadProgress = null;
      });
    }
  }

  /// Texto elegido según el modo, o null si la selección no es válida.
  String? get _selectedText {
    final doc = _doc;
    if (doc == null) return null;
    switch (_scope) {
      case _Scope.all:
        return doc.pages != null ? doc.pages!.join('\n\n') : doc.fullText;
      case _Scope.pages:
        final a = int.tryParse(_from.text.trim());
        final b = int.tryParse(_to.text.trim());
        if (a == null || b == null || a < 1 || b > doc.pageCount || a > b) return null;
        return doc.textForPages(a, b);
      case _Scope.chapters:
        if (_selected.isEmpty) return null;
        final idx = _selected.toList()..sort();
        return idx.map((i) => doc.chapters[i].text).join('\n\n');
      case _Scope.range:
        final a = _paraFrom, b = _paraTo;
        if (a == null || b == null || a > b || b >= doc.paragraphs.length) return null;
        return doc.paragraphs.sublist(a, b + 1).join('\n\n');
    }
  }

  /// Abre el visor para elegir el intervalo sobre el propio documento.
  Future<void> _openViewer() async {
    final doc = _doc!;
    RangeResult? r;
    if (doc.kind == DocKind.pdf) {
      r = await Navigator.push<RangeResult>(
        context,
        MaterialPageRoute(
          builder: (_) => PdfRangePicker(
            path: _docPath!,
            doc: doc,
            speed: _speed,
            initialFrom: int.tryParse(_from.text.trim()),
            initialTo: int.tryParse(_to.text.trim()),
          ),
        ),
      );
    } else {
      r = await Navigator.push<RangeResult>(
        context,
        MaterialPageRoute(
          builder: (_) => TextRangePicker(doc: doc, speed: _speed, initialFrom: _paraFrom, initialTo: _paraTo),
        ),
      );
    }
    if (r == null || !mounted) return;
    setState(() {
      if (doc.kind == DocKind.pdf) {
        _from.text = '${r!.from}';
        _to.text = '${r.to}';
        _scope = _Scope.pages;
      } else {
        _paraFrom = r!.from;
        _paraTo = r.to;
        _scope = _Scope.range;
      }
    });
  }

  String get _selectionTitle {
    final doc = _doc!;
    switch (_scope) {
      case _Scope.all:
        return doc.title;
      case _Scope.pages:
        return '${doc.title} (p. ${_from.text.trim()}-${_to.text.trim()})';
      case _Scope.chapters:
        final idx = _selected.toList()..sort();
        return idx.length == 1
            ? '${doc.title} - ${doc.chapters[idx.first].title}'
            : '${doc.title} (${idx.length} capítulos)';
      case _Scope.range:
        return '${doc.title} (fragmento)';
    }
  }

  Future<void> _generate() async {
    final text = _selectedText;
    if (text == null || text.trim().isEmpty) return;
    final chunks = splitIntoChunks(text);
    if (chunks.isEmpty) return;

    if (await _hasActiveJob()) return;
    if (!await _ensureVoice()) return;
    _savePrefs();
    final title = _selectionTitle;
    await JobStore.create(
      JobMeta(
        title: title,
        voiceId: _voice.id,
        speed: _speed,
        outPath: await Library.newAudioPath(title, _format),
        total: chunks.length,
        format: _format,
        steps: _steps,
      ),
      text,
    );
    if (!mounted) return;
    final done = await Navigator.push<bool>(
      context,
      MaterialPageRoute(builder: (_) => const GenerationScreen()),
    );
    if (done == true) widget.onFinished();
  }

  /// Solo se permite una generación a la vez.
  Future<bool> _hasActiveJob() async {
    JobMeta? job;
    try {
      job = await JobStore.load();
    } catch (_) {}
    if (job == null || !mounted) return false;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Ya hay una generación en curso o pendiente. Ábrela desde la barra inferior.')),
    );
    return true;
  }

  /// Deja la voz lista. Las de Piper se descargan la primera vez (con progreso y cancelación).
  Future<bool> _ensureVoice() async {
    final installer = widget.installer;
    final voice = _voice;
    if (installer.isVoiceReady(voice)) return true;
    final navigator = Navigator.of(context, rootNavigator: true);
    final messenger = ScaffoldMessenger.of(context);
    final progress = ValueNotifier<double>(0);
    final cancel = CancelToken();
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(voice.needsDownload ? 'Descargando «${voice.name}»' : 'Preparando «${voice.name}»'),
          content: ValueListenableBuilder<double>(
            valueListenable: progress,
            builder: (_, v, _) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: v <= 0 ? null : v),
                const SizedBox(height: 12),
                Text(voice.needsDownload
                    ? '${(v * 100).round()} % de ~${voice.sizeMb} MB. Solo se descarga una vez; después '
                        'funciona sin internet. Mejor con wifi.'
                    : 'Solo ocurre la primera vez.'),
              ],
            ),
          ),
          actions: [
            if (voice.needsDownload) TextButton(onPressed: cancel.cancel, child: const Text('Cancelar')),
          ],
        ),
      ),
    );
    try {
      await installer.ensureVoice(voice, onProgress: (v) => progress.value = v, cancel: cancel);
      return true;
    } on DownloadCancelled {
      return false;
    } catch (e) {
      final msg = e is HttpException ? e.message : '$e';
      messenger.showSnackBar(SnackBar(
        duration: const Duration(seconds: 6),
        content: Text('No se pudo preparar la voz «${voice.name}»: $msg'),
      ));
      return false;
    } finally {
      navigator.pop();
      progress.dispose();
      if (mounted) setState(() {});
    }
  }

  Future<void> _preview() async {
    if (_previewing) return;
    setState(() => _previewing = true);
    String? out;
    try {
      if (!await _ensureVoice()) return;
      final base = _selectedText;
      final sample = (base == null || base.trim().isEmpty)
          ? 'Hola, esta es mi voz. Así sonará tu audiolibro.'
          : splitIntoChunks(base).take(2).map((c) => c.text).join(' ');
      final tmp = await getTemporaryDirectory();
      out = p.join(tmp.path, 'preview_${_voice.id}_${DateTime.now().millisecondsSinceEpoch}.wav');
      final job = await TtsJob.start(
        voice: widget.installer.pathsFor(_voice),
        chunks: [Chunk(sample, endsParagraph: true)],
        speed: _speed,
        outPath: out,
        steps: _steps,
      );
      await for (final e in job.events) {
        if (e is TtsError) throw StateError(e.message);
        if (e is TtsDone) break;
      }
      // Se usa el reproductor compartido de la app (solo puede existir uno).
      await AppPlayer.instance.stop();
      await AppPlayer.load(out, 'Prueba de voz');
      AppPlayer.instance.play();
      final old = _lastPreview;
      _lastPreview = out;
      if (old != null) {
        try {
          File(old).deleteSync();
        } catch (_) {}
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Error en la prueba: $e')));
      }
    } finally {
      if (mounted) setState(() => _previewing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final doc = _doc;
    final text = _selectedText;
    final chars = text?.length ?? 0;
    final canGenerate = text != null && text.trim().isNotEmpty;

    return Scaffold(
      appBar: AppBar(title: const Text('Crear audiolibro')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _Section(
            title: '1. Documento',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_loadProgress != null) ...[
                  const Text('Leyendo el documento…'),
                  const SizedBox(height: 8),
                  LinearProgressIndicator(value: _loadProgress == 0 ? null : _loadProgress),
                ] else if (doc != null) ...[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(switch (doc.kind) {
                      DocKind.pdf => Icons.picture_as_pdf_rounded,
                      DocKind.docx => Icons.description_rounded,
                      DocKind.txt => Icons.article_rounded,
                    }),
                    title: Text(doc.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                    subtitle: Text([
                      if (doc.pageCount > 0) '${doc.pageCount} páginas',
                      if (doc.chapters.length > 1) '${doc.chapters.length} capítulos',
                    ].join(' · ')),
                  ),
                  if (doc.fullText.trim().isEmpty)
                    Text(
                      'No se encontró texto. Si es un PDF escaneado (imágenes), '
                      'aún no se puede leer: requiere reconocimiento de texto (OCR).',
                      style: TextStyle(color: Theme.of(context).colorScheme.error),
                    ),
                ],
                if (_error != null)
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                const SizedBox(height: 8),
                FilledButton.tonalIcon(
                  onPressed: _loadProgress != null ? null : _pickFile,
                  icon: const Icon(Icons.folder_open_rounded),
                  label: Text(doc == null ? 'Elegir PDF, Word o TXT' : 'Cambiar documento'),
                ),
              ],
            ),
          ),
          if (doc != null && doc.fullText.trim().isNotEmpty) ...[
            _Section(
              title: '2. ¿Qué quieres escuchar?',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<_Scope>(
                    showSelectedIcon: false,
                    segments: [
                      const ButtonSegment(value: _Scope.all, label: Text('Todo')),
                      if (doc.pageCount > 0)
                        const ButtonSegment(value: _Scope.pages, label: Text('Páginas')),
                      if (doc.chapters.length > 1)
                        const ButtonSegment(value: _Scope.chapters, label: Text('Capítulos')),
                      if (doc.kind != DocKind.pdf)
                        const ButtonSegment(value: _Scope.range, label: Text('Intervalo')),
                    ],
                    selected: {_scope},
                    onSelectionChanged: (s) => setState(() => _scope = s.first),
                  ),
                  if (_scope == _Scope.range) ...[
                    const SizedBox(height: 12),
                    Text(
                      _paraFrom != null && _paraTo != null
                          ? 'Fragmento elegido: ${_paraTo! - _paraFrom! + 1} párrafos.'
                          : 'Abre el texto y toca dónde quieres empezar y terminar.',
                    ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: _openViewer,
                      icon: const Icon(Icons.article_outlined),
                      label: const Text('Ver el texto y elegir'),
                    ),
                  ],
                  if (_scope == _Scope.pages) ...[
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(child: _PageField(controller: _from, label: 'Desde', onChanged: () => setState(() {}))),
                        const SizedBox(width: 12),
                        Expanded(child: _PageField(controller: _to, label: 'Hasta', onChanged: () => setState(() {}))),
                      ],
                    ),
                    if (text == null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text('Indica un rango entre 1 y ${doc.pageCount}.',
                            style: TextStyle(color: Theme.of(context).colorScheme.error)),
                      ),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: _openViewer,
                      icon: const Icon(Icons.menu_book_rounded),
                      label: const Text('Ver el PDF y elegir las páginas'),
                    ),
                  ],
                  if (_scope == _Scope.chapters) ...[
                    Row(
                      children: [
                        TextButton(
                          onPressed: () => setState(() =>
                              _selected.addAll(List.generate(doc.chapters.length, (i) => i))),
                          child: const Text('Seleccionar todos'),
                        ),
                        TextButton(
                          onPressed: () => setState(_selected.clear),
                          child: const Text('Ninguno'),
                        ),
                      ],
                    ),
                    for (var i = 0; i < doc.chapters.length; i++)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: _selected.contains(i),
                        onChanged: (v) => setState(() => v == true ? _selected.add(i) : _selected.remove(i)),
                        title: Text(doc.chapters[i].title, maxLines: 2, overflow: TextOverflow.ellipsis),
                        subtitle: Text([
                          if (doc.chapters[i].firstPage != null)
                            'págs. ${doc.chapters[i].firstPage}-${doc.chapters[i].lastPage}',
                          '≈ ${_minutes(doc.chapters[i].text.length)}',
                        ].join(' · ')),
                      ),
                  ],
                ],
              ),
            ),
            _Section(
              title: '3. Voz',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  RadioGroup<Voice>(
                    groupValue: _voice,
                    onChanged: (x) => setState(() => _voice = x!),
                    child: Column(
                      children: [
                        for (final v in voices)
                          RadioListTile<Voice>(
                            contentPadding: EdgeInsets.zero,
                            value: v,
                            title: Text(v.name),
                            subtitle: Text(v.description),
                            secondary: widget.installer.isVoiceReady(v)
                                ? const Icon(Icons.check_circle_outline_rounded, size: 20)
                                : Chip(
                                    visualDensity: VisualDensity.compact,
                                    label: Text(v.needsDownload ? '${v.sizeMb} MB' : 'Lista'),
                                    avatar: v.needsDownload ? const Icon(Icons.download_rounded, size: 16) : null,
                                  ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text('Velocidad de lectura: ${_speed.toStringAsFixed(2)}x'),
                  Slider(
                    value: _speed,
                    min: 0.7,
                    max: 1.5,
                    divisions: 16,
                    onChanged: (v) => setState(() => _speed = v),
                  ),
                  const SizedBox(height: 4),
                  if (_voice.engine == Engine.supertonic) ...[
                  Text('Calidad de la voz', style: Theme.of(context).textTheme.labelLarge),
                  const SizedBox(height: 6),
                  SegmentedButton<int>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 3, label: Text('Rápida')),
                      ButtonSegment(value: 5, label: Text('Máxima')),
                    ],
                    selected: {_steps},
                    onSelectionChanged: (v) => setState(() => _steps = v.first),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _steps == 3
                        ? 'Unas 1,5 veces más rápida de generar; la voz es algo menos fina.'
                        : 'La mejor calidad de voz; tarda más en generarse.',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  ],
                  Text('Formato del audio', style: Theme.of(context).textTheme.labelLarge),
                  const SizedBox(height: 6),
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(value: 'm4a', label: Text('MP4 / M4A')),
                      ButtonSegment(value: 'wav', label: Text('WAV')),
                    ],
                    selected: {_format},
                    onSelectionChanged: (v) => setState(() => _format = v.first),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _format == 'm4a'
                        ? 'Se genera ya comprimido (unas 10 veces más ligero que WAV). Recomendado.'
                        : 'Sin compresión: calidad máxima, pero ocupa mucho (unos 160 MB por hora).',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: _previewing ? null : _preview,
                    icon: _previewing
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.record_voice_over_rounded),
                    label: Text(_previewing ? 'Preparando…' : 'Probar voz'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 8),
            if (canGenerate)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  'Duración estimada del audio: ≈ ${_minutes(chars)}',
                  textAlign: TextAlign.center,
                ),
              ),
            FilledButton.icon(
              onPressed: canGenerate ? _generate : null,
              icon: const Icon(Icons.auto_awesome_rounded),
              label: const Text('Generar audio'),
              style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
            ),
            const SizedBox(height: 24),
          ],
        ],
      ),
    );
  }

  String _minutes(int chars) {
    final s = estimateSeconds(chars, _speed);
    return s >= 3600
        ? '${s ~/ 3600} h ${(s % 3600) ~/ 60} min'
        : s >= 60
            ? '${s ~/ 60} min'
            : '$s s';
  }
}

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            child,
          ],
        ),
      ),
    );
  }
}

class _PageField extends StatelessWidget {
  const _PageField({required this.controller, required this.label, required this.onChanged});

  final TextEditingController controller;
  final String label;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: TextInputType.number,
      decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
      onChanged: (_) => onChanged(),
    );
  }
}
