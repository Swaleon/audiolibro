import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:just_audio_background/just_audio_background.dart';

import 'screens/setup_screen.dart';
import 'services/generation_service.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await JustAudioBackground.init(
    androidNotificationChannelId: 'com.hector.audiolibro.playback',
    androidNotificationChannelName: 'Reproducción de audiolibros',
    androidNotificationIcon: 'drawable/ic_stat_audiolibro',
    androidNotificationOngoing: true,
    notificationColor: const Color(0xFF0E7A6E),
    fastForwardInterval: const Duration(seconds: 15),
    rewindInterval: const Duration(seconds: 15),
  );
  initGenerationService();
  runApp(const AudiolibroApp());
}

class AudiolibroApp extends StatelessWidget {
  const AudiolibroApp({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF00796B),
          brightness: b,
        );
    return MaterialApp(
      title: 'Audiolibro',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      locale: const Locale('es'),
      supportedLocales: const [Locale('es'), Locale('en')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: const SetupScreen(),
    );
  }
}
