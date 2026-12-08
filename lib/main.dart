import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'app.dart';
import 'core/services/notification_service.dart';
import 'data/datasources/task_database.dart';
import 'data/repositories/task_repository.dart';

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

  final taskDatabase = TaskDatabase();
  final taskRepository = SqliteTaskRepository(taskDatabase: taskDatabase);

  runApp(
    TaskMateApp(
      notificationService: notificationService,
      taskRepository: taskRepository,
    ),
  );
}
