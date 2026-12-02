import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:pdfrx/pdfrx.dart';
import 'package:xml/xml.dart';

import '../models.dart';
import 'text_prep.dart';

Future<LoadedDoc> loadDocument(
  String path, {
  void Function(double)? onProgress,
}) async {
  final ext = p.extension(path).toLowerCase();
  final title = p.basenameWithoutExtension(path);
  switch (ext) {
    case '.pdf':
      return _loadPdf(path, title, onProgress);
    case '.docx':
      return _loadDocx(path, title);
    case '.txt':
      return _loadTxt(path, title);
    default:
      throw UnsupportedError('Formato no soportado: $ext');
  }
}

// ---------------------------------------------------------------- PDF

Future<LoadedDoc> _loadPdf(
  String path,
  String title,
  void Function(double)? onProgress,
) async {
  await pdfrxFlutterInitialize();
  final doc = await PdfDocument.openFile(path);
  try {
    final raw = <String>[];
    for (var i = 0; i < doc.pages.length; i++) {
      final t = await doc.pages[i].loadText();
      raw.add(t?.fullText ?? '');
      onProgress?.call((i + 1) / doc.pages.length);
    }
    final pages = _stripRepeatedLines(raw).map(cleanText).toList();

    var starts = <(String, int)>[];
    try {
      starts = _outlineStarts(await doc.loadOutline(), doc.pages.length);
    } catch (_) {}
    if (starts.length < 2) starts = _headingStarts(raw);

    final chapters = <Chapter>[];
    if (starts.length >= 2) {
      // Si el primer capítulo no empieza en la página 1, lo anterior es "Inicio".
      if (starts.first.$2 > 1) starts.insert(0, ('Inicio', 1));
      for (var i = 0; i < starts.length; i++) {
        final from = starts[i].$2;
        final to = i + 1 < starts.length ? starts[i + 1].$2 - 1 : pages.length;
        if (to < from) continue;
        chapters.add(Chapter(
          starts[i].$1,
          pages.sublist(from - 1, to).join('\n\n'),
          firstPage: from,
          lastPage: to,
        ));
      }
    }
    return LoadedDoc(
      title: title,
      kind: DocKind.pdf,
      chapters: chapters.isEmpty
          ? [
              Chapter(title, pages.join('\n\n'),
                  firstPage: 1, lastPage: pages.length)
            ]
          : chapters,
      pages: pages,
    );
  } finally {
    await doc.dispose();
  }
}

/// Aplana el índice (marcadores) del PDF a (título, página), sin repetir páginas.
List<(String, int)> _outlineStarts(List<PdfOutlineNode> nodes, int pageCount) {
  final out = <(String, int)>[];
  // Se usan solo los marcadores del nivel superior: son los capítulos.
  for (final n in nodes) {
    final page = n.dest?.pageNumber;
    if (page == null || page < 1 || page > pageCount) continue;
    if (out.isNotEmpty && out.last.$2 >= page) continue;
    out.add((n.title.trim().isEmpty ? 'Sección ${out.length + 1}' : n.title.trim(), page));
  }
  return out;
}

/// Sin marcadores: busca "Capítulo X" en las primeras líneas de cada página.
List<(String, int)> _headingStarts(List<String> rawPages) {
  final out = <(String, int)>[];
  for (var i = 0; i < rawPages.length; i++) {
    final lines = rawPages[i]
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .take(4);
    for (final l in lines) {
      if (looksLikeChapterTitle(l)) {
        out.add((l, i + 1));
        break;
      }
    }
  }
  return out;
}

/// Quita cabeceras y pies de página: líneas que se repiten en muchas páginas.
List<String> _stripRepeatedLines(List<String> pages) {
  if (pages.length < 4) return pages;
  String norm(String l) => l.trim().replaceAll(RegExp(r'\d+'), '#');

  List<String> edges(String page) {
    final lines = page
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();
    return [...lines.take(2), ...lines.skip(lines.length > 2 ? lines.length - 2 : 0)];
  }

  final counts = <String, int>{};
  for (final page in pages) {
    for (final l in edges(page).map(norm).toSet()) {
      counts[l] = (counts[l] ?? 0) + 1;
    }
  }
  final threshold = (pages.length * 0.3).ceil().clamp(3, 1 << 30);
  final repeated = {
    for (final e in counts.entries)
      if (e.value >= threshold && e.key.length < 90) e.key,
  };
  if (repeated.isEmpty) return pages;

  return [
    for (final page in pages)
      page
          .split('\n')
          .where((l) => l.trim().isEmpty || !repeated.contains(norm(l)))
          .join('\n'),
  ];
}

// --------------------------------------------------------------- DOCX

final _headingStyleRe = RegExp(r'^(heading|ttulo|titulo|título)\s*1$', caseSensitive: false);

Future<LoadedDoc> _loadDocx(String path, String title) async {
  final bytes = await File(path).readAsBytes();
  final archive = ZipDecoder().decodeBytes(bytes);
  final entry = archive.findFile('word/document.xml');
  if (entry == null) throw const FormatException('El .docx no tiene contenido.');
  final xml = XmlDocument.parse(utf8.decode(entry.content as List<int>));

  final chapters = <Chapter>[];
  var chapterTitle = title;
  var buf = StringBuffer();
  var hasHeadings = false;

  void flush() {
    final text = cleanText(buf.toString());
    if (text.isNotEmpty) chapters.add(Chapter(chapterTitle, text));
    buf = StringBuffer();
  }

  for (final para in xml.findAllElements('w:p')) {
    final style = para
        .findElements('w:pPr')
        .expand((e) => e.findElements('w:pStyle'))
        .map((e) => e.getAttribute('w:val') ?? '')
        .firstOrNull;
    final text = StringBuffer();
    for (final n in para.descendants.whereType<XmlElement>()) {
      switch (n.name.qualified) {
        case 'w:t':
          text.write(n.innerText);
        case 'w:tab':
          text.write(' ');
        case 'w:br':
          text.write('\n');
      }
    }
    final line = text.toString().trim();
    if (style != null && _headingStyleRe.hasMatch(style) && line.isNotEmpty) {
      hasHeadings = true;
      flush();
      chapterTitle = line;
      // El título también se lee, como separación natural.
      buf.write('$line.\n\n');
    } else {
      buf.write('$line\n\n');
    }
  }
  flush();

  if (!hasHeadings) {
    final all = chapters.map((c) => c.text).join('\n\n');
    return LoadedDoc(
        title: title, kind: DocKind.docx, chapters: [Chapter(title, all)]);
  }
  return LoadedDoc(title: title, kind: DocKind.docx, chapters: chapters);
}

// ---------------------------------------------------------------- TXT

Future<LoadedDoc> _loadTxt(String path, String title) async {
  final bytes = await File(path).readAsBytes();
  String content;
  try {
    content = utf8.decode(bytes);
  } on FormatException {
    content = latin1.decode(bytes);
  }
  if (content.startsWith('﻿')) content = content.substring(1);

  final chapters = <Chapter>[];
  var chapterTitle = title;
  var buf = StringBuffer();
  void flush() {
    final text = cleanText(buf.toString());
    if (text.isNotEmpty) chapters.add(Chapter(chapterTitle, text));
    buf = StringBuffer();
  }

  for (final line in content.split(RegExp(r'\r?\n'))) {
    if (looksLikeChapterTitle(line)) {
      flush();
      chapterTitle = line.trim();
    }
    buf.writeln(line);
  }
  flush();

  if (chapters.isEmpty) {
    chapters.add(Chapter(title, cleanText(content)));
  }
  return LoadedDoc(title: title, kind: DocKind.txt, chapters: chapters);
}
