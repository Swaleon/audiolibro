/// Motor de síntesis de una voz.
enum Engine {
  /// Supertonic 3: modelo incluido en la app, varios hablantes.
  supertonic,

  /// Piper (VITS + espeak-ng): se descarga la primera vez; pronuncia muy bien el español.
  piper,
}

class Voice {
  const Voice(
    this.id,
    this.name,
    this.description, {
    required this.model,
    this.sid = 0,
    this.engine = Engine.supertonic,
    this.repo,
    this.sizeMb = 0,
  });

  final String id;
  final String name;
  final String description;

  /// Nombre base del modelo; varias voces pueden compartir modelo (Supertonic).
  final String model;

  /// Hablante dentro del modelo.
  final int sid;

  final Engine engine;

  /// Piper: repositorio de Hugging Face (`csukuangfj/<repo>`) del que se descarga el modelo.
  final String? repo;

  /// Piper: tamaño aproximado de la descarga, en MB.
  final int sizeMb;

  bool get needsDownload => engine == Engine.piper;
}

/// Voces disponibles. Las de Piper se descargan la primera vez que se eligen (no engordan la app).
const voices = [
  Voice('daniela', 'Daniela', 'Mujer · acento argentino (rioplatense) · muy natural',
      model: 'es_AR-daniela-high', engine: Engine.piper, repo: 'vits-piper-es_AR-daniela-high', sizeMb: 114),
  Voice('claude', 'Claude', 'Mujer · acento mexicano · muy natural',
      model: 'es_MX-claude-high', engine: Engine.piper, repo: 'vits-piper-es_MX-claude-high', sizeMb: 63),
  Voice('miro', 'Miro', 'Hombre · acento de España · muy natural',
      model: 'es_ES-miro-high', engine: Engine.piper, repo: 'vits-piper-es_ES-miro-high', sizeMb: 63),
  Voice('ald', 'Ald', 'Hombre · acento mexicano',
      model: 'es_MX-ald-medium', engine: Engine.piper, repo: 'vits-piper-es_MX-ald-medium', sizeMb: 63),
  Voice('mujer1', 'Mujer 1', 'Mujer · acento de España · incluida en la app', model: 'supertonic3', sid: 0),
  Voice('mujer3', 'Mujer 3', 'Mujer · acento de España · incluida en la app', model: 'supertonic3', sid: 2),
  Voice('hombre1', 'Hombre 1', 'Hombre · acento de España · incluida en la app', model: 'supertonic3', sid: 5),
  Voice('hombre3', 'Hombre 3', 'Hombre · acento de España · incluida en la app', model: 'supertonic3', sid: 7),
  Voice('hombre4', 'Hombre 4', 'Hombre · acento de España · incluida en la app', model: 'supertonic3', sid: 8),
];

/// Busca una voz por su id; null si ya no existe (trabajos de versiones anteriores).
Voice? findVoice(String id) {
  for (final v in voices) {
    if (v.id == id) return v;
  }
  return null;
}

class Chapter {
  const Chapter(this.title, this.text, {this.firstPage, this.lastPage});

  final String title;
  final String text;

  /// Solo para PDF (empiezan en 1).
  final int? firstPage;
  final int? lastPage;
}

enum DocKind { pdf, docx, txt }

class LoadedDoc {
  LoadedDoc({
    required this.title,
    required this.kind,
    required this.chapters,
    this.pages,
  });

  final String title;
  final DocKind kind;
  final List<Chapter> chapters;

  /// Texto de cada página (PDF). La página 1 es el índice 0.
  final List<String>? pages;

  int get pageCount => pages?.length ?? 0;

  String get fullText => chapters.map((c) => c.text).join('\n\n');

  String textForPages(int from, int to) =>
      pages!.sublist(from - 1, to).join('\n\n');

  /// Párrafos de todo el documento, en orden (separados por líneas en blanco).
  late final List<String> paragraphs = [
    for (final c in chapters) ..._splitParagraphs(c.text),
  ];

  /// Índice del primer párrafo de cada capítulo, para saltar a él en el visor.
  late final List<int> chapterParagraphStarts = () {
    final starts = <int>[];
    var n = 0;
    for (final c in chapters) {
      starts.add(n);
      n += _splitParagraphs(c.text).length;
    }
    return starts;
  }();

  static List<String> _splitParagraphs(String text) =>
      text.split(RegExp(r'\n{2,}')).map((t) => t.trim()).where((t) => t.isNotEmpty).toList();
}
