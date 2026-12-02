import 'package:audiolibro/services/text_prep.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  numbersAndSeparatorsTests();
  group('cleanText', () {
    test('une palabras cortadas por guion y líneas del mismo párrafo', () {
      final t = cleanText('La infor-\nmación llega\nmañana.\n\nOtro párrafo.');
      expect(t, 'La información llega mañana.\n\nOtro párrafo.');
    });

    test('elimina números de página sueltos', () {
      expect(cleanText('Fin.\n\n42\n\nInicio.'), 'Fin.\n\nInicio.');
    });

    test('expande abreviaturas y sustituye URLs', () {
      final t = cleanText('El Dr. López vio https://ejemplo.com/x etc.');
      expect(t, contains('doctor López'));
      expect(t, contains('enlace'));
      expect(t, contains('etcétera'));
    });
  });

  group('splitIntoChunks', () {
    test('respeta frases y marca el final de párrafo', () {
      final c = splitIntoChunks('Hola mundo. Adiós.\n\nOtro párrafo.');
      expect(c.length, 2);
      expect(c[0].text, 'Hola mundo. Adiós.');
      expect(c[0].endsParagraph, isTrue);
      expect(c[1].text, 'Otro párrafo.');
    });

    test('ningún fragmento supera el máximo, incluso sin puntuación', () {
      final long = List.filled(200, 'palabra').join(' ');
      final c = splitIntoChunks(long, maxChars: 240);
      expect(c.every((x) => x.text.length <= 240), isTrue);
      expect(c.map((x) => x.text).join(' '), long);
    });

    test('no pierde texto con frases largas con comas', () {
      final s = '${List.filled(60, 'uno, dos').join(', ')}.';
      final c = splitIntoChunks(s);
      expect(c.every((x) => x.text.length <= 240), isTrue);
      expect(c.map((x) => x.text).join(' ').replaceAll(RegExp(r'\s+'), ' '), s);
    });
  });

  group('looksLikeChapterTitle', () {
    test('detecta títulos reales', () {
      expect(looksLikeChapterTitle('Capítulo 3'), isTrue);
      expect(looksLikeChapterTitle('CAPÍTULO IV: El regreso'), isTrue);
      expect(looksLikeChapterTitle('Prólogo'), isTrue);
    });

    test('no confunde frases normales', () {
      expect(looksLikeChapterTitle('Parte de la solución es sencilla.'), isFalse);
      expect(looksLikeChapterTitle('En este capítulo veremos algo.'), isFalse);
    });
  });
}

void numbersAndSeparatorsTests() {
  group('números y separadores', () {
    test('quita el punto de los miles y lee el porcentaje', () {
      expect(cleanText('Son 1.250.000 personas, el 45% y 3,5.'), 'Son 1250000 personas, el 45 por ciento y 3,5.');
    });

    test('descarta fragmentos sin texto', () {
      final c = splitIntoChunks('Hola.\n\n* * *\n\nAdiós.');
      expect(c.map((x) => x.text), ['Hola.', 'Adiós.']);
    });
  });
}
