/// Un fragmento listo para sintetizar.
class Chunk {
  const Chunk(this.text, {this.endsParagraph = false});

  final String text;
  final bool endsParagraph;
}

final _chapterRe = RegExp(
  r'^\s*((cap[ií]tulo|chapter|parte|part)\s+(\d+|[ivxlcdm]+|primer[oa]|segund[oa]|tercer[oa]|cuart[oa]|quint[oa]|[uú]nic[oa])\b.{0,50}'
  r'|(pr[oó]logo|ep[ií]logo|introducci[oó]n|prefacio|conclusi[oó]n(es)?))\s*[.:]?\s*$',
  caseSensitive: false,
);

bool looksLikeChapterTitle(String line) {
  final t = line.trim();
  return t.isNotEmpty && t.length <= 70 && _chapterRe.hasMatch(t);
}

const _abbreviations = {
  r'\bDr\.': 'doctor',
  r'\bDra\.': 'doctora',
  r'\bSr\.': 'señor',
  r'\bSra\.': 'señora',
  r'\bSrta\.': 'señorita',
  r'\bUd\.': 'usted',
  r'\bUds\.': 'ustedes',
  r'\bpág\.': 'página',
  r'\bpágs\.': 'páginas',
  r'\bp\. ej\.': 'por ejemplo',
  r'\betc\.': 'etcétera',
  r'\bEE\. ?UU\.': 'Estados Unidos',
  r'\bvs\.': 'versus',
  r'\bcap\.': 'capítulo',
  r'\bfig\.': 'figura',
};

/// Deja el texto limpio para leerlo en voz alta.
String cleanText(String raw) {
  var t = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  t = t.replaceAll('­', ''); // guion blando
  t = t.replaceAll(' ', ' ');
  // Palabras cortadas por guion al final de línea.
  t = t.replaceAllMapped(
    RegExp(r'([a-záéíóúüñ])-\n([a-záéíóúüñ])'),
    (m) => '${m[1]}${m[2]}',
  );
  // Líneas que solo son un número de página.
  t = t.replaceAll(RegExp(r'^\s*\d{1,4}\s*$', multiLine: true), '');
  // Saltos simples dentro de un párrafo -> espacio.
  t = t.replaceAllMapped(
    RegExp(r'([^\n])\n(?!\n)([^\n])'),
    (m) => '${m[1]} ${m[2]}',
  );
  t = t.replaceAll(RegExp(r'[ \t]+'), ' ');
  t = t.replaceAll(RegExp(r'\n[ \t]*\n[\s]*'), '\n\n');
  for (final e in _abbreviations.entries) {
    t = t.replaceAll(RegExp(e.key), e.value);
  }
  // Miles con punto (1.250.000 -> 1250000): así no se leen como decimales.
  t = t.replaceAllMapped(RegExp(r'(?<![\d.,])\d{1,3}(?:\.\d{3})+(?![\d]|,\d)'), (m) => m[0]!.replaceAll('.', ''));
  t = t.replaceAllMapped(RegExp(r'(\d)\s?%'), (m) => '${m[1]} por ciento');
  // URLs: no tiene sentido leerlas letra a letra.
  t = t.replaceAll(RegExp(r'https?://\S+'), 'enlace');
  return t.trim();
}

/// Divide el texto en fragmentos de como máximo [maxChars] caracteres,
/// respetando frases y párrafos.
List<Chunk> splitIntoChunks(String text, {int maxChars = 240}) {
  final chunks = <Chunk>[];
  final paragraphs = text.split(RegExp(r'\n{2,}'));
  for (final p in paragraphs) {
    final para = p.trim();
    if (para.isEmpty) continue;
    final pieces = <String>[];
    var current = '';
    for (final s in _sentences(para)) {
      if (current.isNotEmpty && current.length + 1 + s.length > maxChars) {
        pieces.add(current);
        current = s;
      } else {
        current = current.isEmpty ? s : '$current $s';
      }
    }
    if (current.isNotEmpty) pieces.add(current);

    // Se descartan los fragmentos sin letras ni cifras (separadores como «* * *»): algunos motores
    // fallan con ellos.
    final spoken = pieces.where(_hasSpeech).toList();
    for (var i = 0; i < spoken.length; i++) {
      chunks.add(Chunk(spoken[i], endsParagraph: i == spoken.length - 1));
    }
  }
  return chunks;
}

final _speechRe = RegExp(r'[\p{L}\p{N}]', unicode: true);
bool _hasSpeech(String s) => _speechRe.hasMatch(s);

Iterable<String> _sentences(String paragraph) sync* {
  final parts = paragraph.split(RegExp(r'(?<=[.!?…])\s+'));
  for (final part in parts) {
    final s = part.trim();
    if (s.isEmpty) continue;
    if (s.length <= 240) {
      yield s;
    } else {
      yield* _splitLong(s);
    }
  }
}

/// Parte una frase muy larga por comas / punto y coma y, en último caso, por espacios.
Iterable<String> _splitLong(String s) sync* {
  var current = '';
  for (final clause in s.split(RegExp(r'(?<=[,;:])\s+'))) {
    if (clause.length > 240) {
      if (current.isNotEmpty) {
        yield current;
        current = '';
      }
      var buf = '';
      for (final w in clause.split(' ')) {
        if (buf.isNotEmpty && buf.length + 1 + w.length > 240) {
          yield buf;
          buf = w;
        } else {
          buf = buf.isEmpty ? w : '$buf $w';
        }
      }
      if (buf.isNotEmpty) yield buf;
    } else if (current.isNotEmpty && current.length + 1 + clause.length > 240) {
      yield current;
      current = clause;
    } else {
      current = current.isEmpty ? clause : '$current $clause';
    }
  }
  if (current.isNotEmpty) yield current;
}

/// Duración aproximada de la locución, en segundos (≈15 caracteres/s a velocidad 1).
int estimateSeconds(int chars, double speed) => (chars / 15 / speed).round();
