import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// Filtro bicuadrático (forma directa II transpuesta).
class _Biquad {
  _Biquad(this.b0, this.b1, this.b2, this.a1, this.a2);

  final double b0, b1, b2, a1, a2;
  double _z1 = 0, _z2 = 0;

  double process(double x) {
    final y = b0 * x + _z1;
    _z1 = b1 * x - a1 * y + _z2;
    _z2 = b2 * x - a2 * y;
    return y;
  }

  /// Receta RBJ (bilineal) para un paso alto o paso bajo de 2.º orden.
  factory _Biquad.make(bool highPass, double hz, int rate, double q) {
    final w0 = 2 * math.pi * hz / rate;
    final c = math.cos(w0);
    final alpha = math.sin(w0) / (2 * q);
    final a0 = 1 + alpha;
    final b = highPass ? (1 + c) / 2 : (1 - c) / 2;
    final b1 = highPass ? -(1 + c) : (1 - c);
    return _Biquad(b / a0, b1 / a0, b / a0, -2 * c / a0, (1 - alpha) / a0);
  }
}

/// Paso alto (quita retumbos) + paso bajo de 4.º orden (recorta el siseo agudo y hace de
/// filtro antialiasing cuando se reduce la frecuencia de muestreo).
class _Chain {
  _Chain(int rate, double lpHz)
      : _hp = _Biquad.make(true, 70, rate, math.sqrt1_2),
        _lp1 = _Biquad.make(false, lpHz, rate, 0.5412),
        _lp2 = _Biquad.make(false, lpHz, rate, 1.3066);

  final _Biquad _hp, _lp1, _lp2;

  double process(double x) => _lp2.process(_lp1.process(_hp.process(x)));
}

/// Resultado de [cleanPcm16]: frecuencia de muestreo y tamaño (en bytes) del audio escrito.
typedef CleanResult = ({int rate, int bytes});

/// Limpia un archivo PCM de 16 bit mono y escribe el resultado en [outPath].
///
/// 1. Paso alto a 70 Hz y paso bajo a ~9,5 kHz, donde vive el siseo de la síntesis.
/// 2. Si la frecuencia es de 32 kHz o más (Supertonic sale a 44,1 kHz) se reduce a la mitad:
///    el habla no necesita más y los archivos pesan la mitad.
/// 3. Puerta suave: en los tramos cercanos al suelo de ruido (pausas) baja hasta [gateDb] dB;
///    el suelo se mide en el propio archivo. Ataque rápido y relajación lenta para no cortar
///    consonantes ni «bombear».
/// 4. Normaliza la sonoridad a [targetRmsDb] dBFS, sin pasar de -0,5 dBFS de pico.
///
/// Trabaja en dos pasadas leyendo de disco por bloques, así que no carga el audio en memoria
/// y sirve para libros de varias horas.
CleanResult cleanPcm16(String inPath, String outPath, int rate,
    {double targetRmsDb = -20, double gateDb = -10}) {
  final factor = rate >= 32000 ? 2 : 1;
  final outRate = rate ~/ factor;
  final lpHz = math.min(9500.0, outRate * 0.43);
  final fl = (rate * 0.010).round(); // tramos de 10 ms
  final buf = Uint8List(fl * 300 * 2);

  // ---- Pasada 1: suelo de ruido, sonoridad y pico (sobre la señal ya filtrada)
  final frameRms = <double>[];
  var sumLoud = 0.0, nLoud = 0, peak = 0.0;
  final loudThr = math.pow(10, -45 / 20).toDouble();
  var input = File(inPath).openSync();
  try {
    final chain = _Chain(rate, lpHz);
    var acc = 0.0, inFrame = 0;
    for (var n = input.readIntoSync(buf); n > 1; n = input.readIntoSync(buf)) {
      final s = Int16List.view(buf.buffer, 0, n ~/ 2);
      for (var i = 0; i < s.length; i++) {
        final y = chain.process(s[i] / 32768.0);
        acc += y * y;
        if (++inFrame == fl) {
          frameRms.add(math.sqrt(acc / fl));
          acc = 0;
          inFrame = 0;
        }
        final a = y.abs();
        if (a > peak) peak = a;
        if (a > loudThr) {
          sumLoud += y * y;
          nLoud++;
        }
      }
    }
    if (inFrame > 0) frameRms.add(math.sqrt(acc / inFrame));
  } finally {
    input.closeSync();
  }

  final live = frameRms.where((r) => r > 1e-4).toList()..sort();
  if (live.isEmpty || nLoud == 0) {
    File(inPath).copySync(outPath); // silencio total: nada que limpiar
    return (rate: rate, bytes: File(outPath).lengthSync());
  }
  final thr = live[(live.length * .12).floor()] * 2.2;
  final gmin = math.pow(10, gateDb / 20).toDouble();
  var gain = math.pow(10, targetRmsDb / 20) / math.max(math.sqrt(sumLoud / nLoud), 1e-6);
  gain = math.min(gain, 15.85); // como mucho +24 dB
  gain = math.min(gain, 0.95 / math.max(peak, 1e-6));

  // ---- Pasada 2: filtrar, aplicar la puerta suave y la ganancia, diezmar y escribir
  final atk = 1 - math.exp(-1 / 2.0), rel = 1 - math.exp(-1 / 10.0);
  var written = 0;
  input = File(inPath).openSync();
  final out = File(outPath).openSync(mode: FileMode.write);
  try {
    final chain = _Chain(rate, lpHz);
    final frame = Float64List(fl);
    final outBuf = Int16List(buf.length ~/ 2);
    var inFrame = 0, outN = 0, phase = 0;
    var prev = 1.0, cur = 1.0;

    void flushFrame(int len) {
      var acc = 0.0;
      for (var i = 0; i < len; i++) {
        acc += frame[i] * frame[i];
      }
      final r = math.sqrt(acc / len);
      final x = math.min(1.0, r / thr);
      final target = gmin + (1 - gmin) * x * x;
      cur += (target - cur) * (target > cur ? atk : rel);
      for (var i = 0; i < len; i++) {
        if (phase++ % factor != 0) continue; // diezmado: una de cada [factor] muestras
        final g = prev + (cur - prev) * (i + 1) / len; // sin saltos entre tramos
        final v = (frame[i] * g * gain).clamp(-.99, .99);
        outBuf[outN++] = (v * 32767).round();
      }
      prev = cur;
      if (outN + fl > outBuf.length) {
        out.writeFromSync(outBuf.buffer.asUint8List(0, outN * 2));
        written += outN * 2;
        outN = 0;
      }
    }

    for (var n = input.readIntoSync(buf); n > 1; n = input.readIntoSync(buf)) {
      final s = Int16List.view(buf.buffer, 0, n ~/ 2);
      for (var i = 0; i < s.length; i++) {
        frame[inFrame++] = chain.process(s[i] / 32768.0);
        if (inFrame == fl) {
          flushFrame(fl);
          inFrame = 0;
        }
      }
    }
    if (inFrame > 0) flushFrame(inFrame);
    if (outN > 0) {
      out.writeFromSync(outBuf.buffer.asUint8List(0, outN * 2));
      written += outN * 2;
    }
  } finally {
    input.closeSync();
    out.closeSync();
  }
  return (rate: outRate, bytes: written);
}
