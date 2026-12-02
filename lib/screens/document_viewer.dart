import 'package:flutter/material.dart';
import 'package:pdfrx/pdfrx.dart';

import '../models.dart';
import '../services/text_prep.dart';

/// Intervalo elegido en un visor: páginas (PDF) o párrafos (Word/TXT), ambos inclusive.
class RangeResult {
  const RangeResult(this.from, this.to);

  final int from;
  final int to;
}

String _approxTime(int chars, double speed) {
  final s = estimateSeconds(chars, speed);
  if (s >= 3600) return '${s ~/ 3600} h ${(s % 3600) ~/ 60} min';
  if (s >= 60) return '${s ~/ 60} min';
  return '$s s';
}

// ------------------------------------------------------------------------------- PDF

/// Muestra el PDF tal cual y deja marcar en qué página empezar y en cuál terminar.
class PdfRangePicker extends StatefulWidget {
  const PdfRangePicker({
    super.key,
    required this.path,
    required this.doc,
    required this.speed,
    this.initialFrom,
    this.initialTo,
  });

  final String path;
  final LoadedDoc doc;
  final double speed;
  final int? initialFrom;
  final int? initialTo;

  @override
  State<PdfRangePicker> createState() => _PdfRangePickerState();
}

class _PdfRangePickerState extends State<PdfRangePicker> {
  final _controller = PdfViewerController();
  int _page = 1;
  int? _from;
  int? _to;

  @override
  void initState() {
    super.initState();
    _from = widget.initialFrom;
    _to = widget.initialTo;
    if (_from != null && _to != null && _from! > _to!) _from = _to = null;
  }

  int get _pageCount => widget.doc.pageCount;
  bool get _valid => _from != null && _to != null && _from! <= _to!;

  int get _chars {
    if (!_valid) return 0;
    return widget.doc.textForPages(_from!, _to!).length;
  }

  void _markStart() => setState(() {
        _from = _page;
        if (_to != null && _to! < _from!) _to = null;
      });

  void _markEnd() => setState(() {
        _to = _page;
        if (_from == null || _from! > _to!) _from = _to;
      });

  Future<void> _chapters() async {
    final doc = widget.doc;
    final picked = await showModalBottomSheet<Chapter>(
      context: context,
      isScrollControlled: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .6,
        builder: (c, scroll) => ListView(
          controller: scroll,
          children: [
            const ListTile(title: Text('Capítulos'), subtitle: Text('Toca uno para seleccionarlo entero')),
            for (final ch in doc.chapters)
              if (ch.firstPage != null)
                ListTile(
                  title: Text(ch.title, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('págs. ${ch.firstPage}-${ch.lastPage}'),
                  onTap: () => Navigator.pop(c, ch),
                ),
          ],
        ),
      ),
    );
    if (picked == null) return;
    setState(() {
      _from = picked.firstPage;
      _to = picked.lastPage;
    });
    _controller.goToPage(pageNumber: picked.firstPage!);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Elegir intervalo'),
        actions: [
          if (widget.doc.chapters.length > 1)
            IconButton(
              tooltip: 'Capítulos',
              icon: const Icon(Icons.list_alt_rounded),
              onPressed: _chapters,
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: PdfViewer.file(
              widget.path,
              controller: _controller,
              initialPageNumber: (widget.initialFrom ?? 1).clamp(1, _pageCount),
              params: PdfViewerParams(
                onPageChanged: (n) {
                  if (n != null && n != _page) setState(() => _page = n);
                },
              ),
            ),
          ),
          Material(
            elevation: 8,
            color: scheme.surfaceContainer,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'Mirando la página $_page de $_pageCount',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _markStart,
                            icon: const Icon(Icons.first_page_rounded),
                            label: const Text('Empezar aquí'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _markEnd,
                            icon: const Icon(Icons.last_page_rounded),
                            label: const Text('Terminar aquí'),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _valid
                          ? 'Intervalo: páginas $_from a $_to · ≈ ${_approxTime(_chars, widget.speed)} de audio'
                          : _from != null
                              ? 'Empieza en la página $_from. Ahora marca dónde terminar.'
                              : 'Pasa a la página donde quieres empezar y pulsa «Empezar aquí».',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _valid ? () => Navigator.pop(context, RangeResult(_from!, _to!)) : null,
                        child: const Text('Usar este intervalo'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

// ------------------------------------------------------------------- Word / TXT

/// Muestra el texto por párrafos y deja marcar dónde empezar y dónde terminar.
class TextRangePicker extends StatefulWidget {
  const TextRangePicker({
    super.key,
    required this.doc,
    required this.speed,
    this.initialFrom,
    this.initialTo,
  });

  final LoadedDoc doc;
  final double speed;
  final int? initialFrom;
  final int? initialTo;

  @override
  State<TextRangePicker> createState() => _TextRangePickerState();
}

class _TextRangePickerState extends State<TextRangePicker> {
  final _scroll = ScrollController();
  int? _from;
  int? _to;

  @override
  void initState() {
    super.initState();
    _from = widget.initialFrom;
    _to = widget.initialTo;
    if (_from != null && _to != null && _from! > _to!) _from = _to = null;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  List<String> get _paras => widget.doc.paragraphs;
  bool get _valid => _from != null && _to != null && _from! <= _to!;

  int get _chars {
    if (!_valid) return 0;
    var n = 0;
    for (var i = _from!; i <= _to!; i++) {
      n += _paras[i].length;
    }
    return n;
  }

  Future<void> _tap(int i) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.first_page_rounded),
              title: const Text('Empezar a leer aquí'),
              onTap: () => Navigator.pop(c, 'from'),
            ),
            ListTile(
              leading: const Icon(Icons.last_page_rounded),
              title: const Text('Terminar aquí'),
              onTap: () => Navigator.pop(c, 'to'),
            ),
          ],
        ),
      ),
    );
    if (choice == null) return;
    setState(() {
      if (choice == 'from') {
        _from = i;
        if (_to != null && _to! < i) _to = null;
      } else {
        _to = i;
        if (_from == null || _from! > i) _from = i;
      }
    });
  }

  Future<void> _chapters() async {
    final doc = widget.doc;
    final picked = await showModalBottomSheet<int>(
      context: context,
      isScrollControlled: true,
      builder: (c) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: .6,
        builder: (c, scroll) => ListView(
          controller: scroll,
          children: [
            const ListTile(title: Text('Ir a un capítulo')),
            for (var i = 0; i < doc.chapters.length; i++)
              ListTile(
                title: Text(doc.chapters[i].title, maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => Navigator.pop(c, i),
              ),
          ],
        ),
      ),
    );
    if (picked == null || !_scroll.hasClients) return;
    // Cada párrafo mide algo distinto; se aproxima para acercar la lista al capítulo.
    final start = doc.chapterParagraphStarts[picked];
    final target = (_scroll.position.maxScrollExtent * start / _paras.length).clamp(0.0, _scroll.position.maxScrollExtent);
    _scroll.animateTo(target, duration: const Duration(milliseconds: 300), curve: Curves.easeOut);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Elegir intervalo'),
        actions: [
          if (widget.doc.chapters.length > 1)
            IconButton(
              tooltip: 'Capítulos',
              icon: const Icon(Icons.list_alt_rounded),
              onPressed: _chapters,
            ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.all(12),
              itemCount: _paras.length,
              itemBuilder: (context, i) {
                final inside = _from != null && i >= _from! && (_to == null ? i == _from : i <= _to!);
                final edge = i == _from || i == _to;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Material(
                    color: inside ? scheme.primaryContainer : scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _tap(i),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (edge)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 4),
                                child: Text(
                                  i == _from && i == _to
                                      ? '▶ Empieza y termina aquí'
                                      : i == _from
                                          ? '▶ Empieza aquí'
                                          : '■ Termina aquí',
                                  style: Theme.of(context).textTheme.labelMedium?.copyWith(color: scheme.primary),
                                ),
                              ),
                            Text(_paras[i]),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Material(
            elevation: 8,
            color: scheme.surfaceContainer,
            child: SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _valid
                          ? 'Seleccionados ${_to! - _from! + 1} párrafos · ≈ ${_approxTime(_chars, widget.speed)} de audio'
                          : 'Toca un párrafo para marcar dónde empezar y dónde terminar.',
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _valid ? () => Navigator.pop(context, RangeResult(_from!, _to!)) : null,
                        child: const Text('Usar este intervalo'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
