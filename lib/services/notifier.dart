import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import 'library.dart';

final _plugin = FlutterLocalNotificationsPlugin();
var _ready = false;

Future<void> _show(int id, String title, String body, {required bool error}) async {
  try {
    if (!_ready) {
      await _plugin.initialize(
        settings: const InitializationSettings(
          android: AndroidInitializationSettings('@drawable/ic_stat_audiolibro'),
        ),
      );
      _ready = true;
    }
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      notificationDetails: NotificationDetails(
        android: AndroidNotificationDetails(
          'audiolibro_resultado',
          'Audio terminado',
          channelDescription: 'Avisa cuando un audio termina de generarse o falla.',
          importance: Importance.high,
          priority: Priority.high,
          category: error ? AndroidNotificationCategory.error : AndroidNotificationCategory.status,
        ),
      ),
    );
  } catch (_) {
    // Una notificación que falla no debe estropear la generación.
  }
}

Future<void> notifyAudioReady(String title, double seconds) =>
    _show(4712, '¡Audio listo!', '$title · ${formatDuration(seconds)}', error: false);

Future<void> notifyGenerationPaused(String title) =>
    _show(4714, 'Generación en pausa', '$title · abre la app para continuar', error: false);

Future<void> notifyGenerationFailed(String title) =>
    _show(4713, 'No se pudo generar el audio', title, error: true);
