import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_provider.dart';
import 'core/routes/app_routes.dart';
import 'core/services/notification_service.dart';
import 'data/repositories/task_repository.dart';
import 'presentation/providers/auth_provider.dart';
import 'presentation/providers/task_provider.dart';

class TaskMateApp extends StatelessWidget {
  final NotificationService? notificationService;
  final TaskRepository? taskRepository;

  const TaskMateApp({
    super.key,
    this.notificationService,
    this.taskRepository,
  });

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider(create: (_) => ThemeProvider()),
        ChangeNotifierProvider(create: (_) => AuthProvider()),
        ChangeNotifierProvider(
          create: (_) => TaskProvider(
            notificationService: notificationService,
            taskRepository: taskRepository ?? SqliteTaskRepository(),
          ),
        ),
      ],
      child: Consumer2<ThemeProvider, AuthProvider>(
        builder: (context, themeProvider, authProvider, _) {
          return MaterialApp(
            title: 'TaskMate',
            debugShowCheckedModeBanner: false,
            theme: AppTheme.lightTheme,
            darkTheme: AppTheme.darkTheme,
            themeMode: themeProvider.themeMode,
            onGenerateRoute: AppRoutes.onGenerateRoute,
            initialRoute:
                authProvider.isAuthenticated ? AppRoutes.main : AppRoutes.login,
          );
        },
      ),
    );
  }
}
