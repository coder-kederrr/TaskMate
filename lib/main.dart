import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app.dart';
import 'core/services/notification_service.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Set preferred orientations & transparent system overlay for modern look
  await SystemChrome.setPreferredOrientations([
    DeviceOrientation.portraitUp,
    DeviceOrientation.portraitDown,
  ]);

  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: Brightness.dark,
    ),
  );

  final notificationService = LocalNotificationService();
  try {
    await notificationService.initialize();
  } catch (e, stackTrace) {
    debugPrint(
      '[main] Gagal menginisialisasi layanan notifikasi saat startup: '
      '$e\n$stackTrace',
    );
  }

  runApp(TaskMateApp(notificationService: notificationService));
}
