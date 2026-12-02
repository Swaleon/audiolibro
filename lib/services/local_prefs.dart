import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Pequeño almacén clave-valor en un archivo JSON.
///
/// No se usa `shared_preferences` a propósito: en Android guarda su instancia en un registro
/// nativo **global del proceso** que se vacía cuando se destruye cualquier motor de Flutter.
/// El servicio de generación en segundo plano crea y destruye su propio motor, así que, tras
/// generar un audio, `SharedPreferences.getInstance()` fallaba con
/// «No instance with no name has been registered» hasta reiniciar la app.
class LocalPrefs {
  LocalPrefs._(this._file, this._data);

  static LocalPrefs? _instance;

  final File _file;
  final Map<String, dynamic> _data;
  Future<void> _writing = Future.value();

  static Future<LocalPrefs> instance() async {
    final cached = _instance;
    if (cached != null) return cached;
    final dir = await getApplicationSupportDirectory();
    final file = File(p.join(dir.path, 'prefs.json'));
    var data = <String, dynamic>{};
    try {
      if (file.existsSync()) {
        data = Map<String, dynamic>.from(jsonDecode(await file.readAsString()) as Map);
      }
    } catch (_) {
      // Archivo corrupto: se empieza de cero.
    }
    return _instance ??= LocalPrefs._(file, data);
  }

  int? getInt(String key) => _data[key] as int?;
  bool? getBool(String key) => _data[key] as bool?;
  String? getString(String key) => _data[key] as String?;

  Future<void> setInt(String key, int value) => _set(key, value);
  Future<void> setBool(String key, bool value) => _set(key, value);
  Future<void> setString(String key, String value) => _set(key, value);

  Future<void> remove(String key) async {
    if (_data.remove(key) != null) await _save();
  }

  /// Las escrituras se encadenan para que dos guardados seguidos no se pisen.
  Future<void> _set(String key, Object value) {
    _data[key] = value;
    return _save();
  }

  Future<void> _save() {
    return _writing = _writing.then((_) async {
      try {
        final tmp = File('${_file.path}.tmp');
        await tmp.writeAsString(jsonEncode(_data), flush: true);
        await tmp.rename(_file.path);
      } catch (_) {
        // Guardar un ajuste nunca debe romper la app.
      }
    });
  }
}
