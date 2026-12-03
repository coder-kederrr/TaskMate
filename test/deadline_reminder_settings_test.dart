import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskmate/core/services/notification_service.dart';
import 'package:taskmate/core/theme/theme_provider.dart';
import 'package:taskmate/data/models/task_model.dart';
import 'package:taskmate/presentation/providers/auth_provider.dart';
import 'package:taskmate/presentation/providers/task_provider.dart';
import 'package:taskmate/presentation/screens/settings/settings_screen.dart';

class Stage4FakeNotificationService implements NotificationService {
  bool permissionGranted;
  bool notificationsEnabled;
  bool throwOnPermissionCheck = false;
  bool throwOnPermissionRequest = false;
  bool throwOnSchedule = false;
  bool throwOnCancelAll = false;

  final Map<int, DateTime> activeSchedules = {};
  final List<String> scheduledTaskIds = [];
  int requestPermissionCalls = 0;
  int cancelAllCalls = 0;

  Stage4FakeNotificationService({
    this.permissionGranted = true,
    this.notificationsEnabled = true,
  });

  @override
  Future<bool> initialize() async => true;

  @override
  Future<bool> requestPermissions() async {
    requestPermissionCalls++;
    if (throwOnPermissionRequest) {
      throw Exception('Simulasi error requestPermissions');
    }
    if (permissionGranted) {
      notificationsEnabled = true;
    }
    return permissionGranted;
  }

  @override
  Future<bool> areNotificationsEnabled() async {
    if (throwOnPermissionCheck) {
      throw Exception('Simulasi error areNotificationsEnabled');
    }
    return notificationsEnabled;
  }

  @override
  Future<void> scheduleTaskNotification({
    required String taskId,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    if (throwOnSchedule) {
      throw Exception('Simulasi error scheduleTaskNotification');
    }
    final id = NotificationService.generateNotificationId(taskId);
    activeSchedules[id] = scheduledAt;
    scheduledTaskIds.add(taskId);
  }

  @override
  Future<void> cancelTaskNotification(String taskId) async {
    final id = NotificationService.generateNotificationId(taskId);
    activeSchedules.remove(id);
  }

  @override
  Future<void> cancelAllNotifications() async {
    if (throwOnCancelAll) {
      throw Exception('Simulasi error cancelAllNotifications');
    }
    activeSchedules.clear();
    cancelAllCalls++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DateTime fixedNow;

  TaskModel makeTask({
    required String id,
    required DateTime deadline,
    bool isCompleted = false,
  }) {
    return TaskModel(
      id: id,
      title: 'Tugas $id',
      description: 'Deskripsi $id',
      categoryId: 'cat_mobile',
      categoryName: 'Pemrograman Mobile',
      deadline: deadline,
      priority: TaskPriority.high,
      isCompleted: isCompleted,
      createdAt: fixedNow.subtract(const Duration(days: 1)),
    );
  }

  setUp(() {
    fixedNow = DateTime(2026, 12, 3, 15, 0);
    SharedPreferences.setMockInitialValues({});
  });

  group('Stage 4 - Preferensi, Startup Sync, Izin & SettingsScreen', () {
    test('1. Preferensi pengingat default aktif (true)', () async {
      final fakeService = Stage4FakeNotificationService();
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );

      expect(provider.deadlineReminderEnabled, isTrue);
      await provider.initializationDone;
      expect(provider.deadlineReminderEnabled, isTrue);
    });

    test('2. Preferensi pengingat berhasil dimuat dari SharedPreferences',
        () async {
      SharedPreferences.setMockInitialValues({
        'taskmate_deadline_reminder_enabled': false,
      });
      final fakeService = Stage4FakeNotificationService();
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );

      await provider.initializationDone;

      expect(provider.deadlineReminderEnabled, isFalse);
      expect(fakeService.activeSchedules, isEmpty);
      expect(fakeService.cancelAllCalls, equals(1));
    });

    test('3. Perubahan preferensi berhasil disimpan ke SharedPreferences',
        () async {
      final fakeService = Stage4FakeNotificationService();
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      await provider.setDeadlineReminderEnabled(false);
      var prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_deadline_reminder_enabled'), isFalse);

      await provider.setDeadlineReminderEnabled(true);
      prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_deadline_reminder_enabled'), isTrue);
    });

    test('4. Preferensi nonaktif membatalkan seluruh notifikasi aktif',
        () async {
      final savedTasks = [
        makeTask(
          id: 'task_a',
          deadline: fixedNow.add(const Duration(days: 2)),
        ).toMap(),
        makeTask(
          id: 'task_b',
          deadline: fixedNow.add(const Duration(hours: 6)),
        ).toMap(),
      ];
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode(savedTasks),
        'taskmate_deadline_reminder_enabled': true,
      });

      final fakeService = Stage4FakeNotificationService();
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      expect(fakeService.activeSchedules.length, equals(2));

      await provider.setDeadlineReminderEnabled(false);
      expect(provider.deadlineReminderEnabled, isFalse);
      expect(fakeService.activeSchedules, isEmpty);
    });

    test(
        '5. Preferensi aktif kembali menjadwalkan ulang hanya tugas yang relevan',
        () async {
      final taskValidFar = makeTask(
        id: 'task_far',
        deadline: fixedNow.add(const Duration(hours: 30)),
      );
      final taskValidSoon = makeTask(
        id: 'task_soon',
        deadline: fixedNow.add(const Duration(hours: 5)),
      );
      final taskCompleted = makeTask(
        id: 'task_done',
        deadline: fixedNow.add(const Duration(days: 3)),
        isCompleted: true,
      );
      final taskTooClose = makeTask(
        id: 'task_close',
        deadline: fixedNow.add(const Duration(minutes: 45)),
      );

      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([
          taskValidFar.toMap(),
          taskValidSoon.toMap(),
          taskCompleted.toMap(),
          taskTooClose.toMap(),
        ]),
        'taskmate_deadline_reminder_enabled': false,
      });

      final fakeService = Stage4FakeNotificationService();
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;
      expect(fakeService.activeSchedules, isEmpty);

      final result = await provider.setDeadlineReminderEnabled(true);
      expect(result, isTrue);
      expect(fakeService.activeSchedules.length, equals(2));
      expect(
        fakeService.activeSchedules[
            NotificationService.generateNotificationId('task_far')],
        equals(taskValidFar.deadline.subtract(const Duration(hours: 24))),
      );
      expect(
        fakeService.activeSchedules[
            NotificationService.generateNotificationId('task_soon')],
        equals(taskValidSoon.deadline.subtract(const Duration(hours: 1))),
      );
    });

    test(
        '6. Sinkronisasi startup hanya dilakukan setelah task selesai dimuat dari SharedPreferences',
        () async {
      final savedTask = makeTask(
        id: 'only_saved_task',
        deadline: fixedNow.add(const Duration(days: 4)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([savedTask.toMap()]),
        'taskmate_deadline_reminder_enabled': true,
      });

      final fakeService = Stage4FakeNotificationService();
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );

      // Sebelum initializationDone selesai, belum boleh menjadwalkan DummyData
      expect(fakeService.scheduledTaskIds, isEmpty);
      expect(fakeService.cancelAllCalls, equals(0));

      await provider.initializationDone;

      expect(fakeService.cancelAllCalls, equals(1));
      expect(fakeService.scheduledTaskIds, equals(['only_saved_task']));
      expect(fakeService.activeSchedules.length, equals(1));
    });

    test('7. Kegagalan izin atau plugin tidak membuat aplikasi crash',
        () async {
      final savedTask = makeTask(
        id: 'task_perm_fail',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([savedTask.toMap()]),
        'taskmate_deadline_reminder_enabled': true,
      });

      // Kasus A: pengecekan/permintaan izin melempar exception
      final throwingService = Stage4FakeNotificationService(
        permissionGranted: false,
        notificationsEnabled: false,
      )..throwOnPermissionCheck = true;

      final provider = TaskProvider(
        notificationService: throwingService,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      expect(provider.deadlineReminderEnabled, isFalse);
      expect(throwingService.activeSchedules, isEmpty);

      // Kasus B: izin ditolak (tanpa throw) saat user mencoba mengaktifkan kembali
      final deniedService = Stage4FakeNotificationService(
        permissionGranted: false,
        notificationsEnabled: false,
      );
      final provider2 = TaskProvider(
        notificationService: deniedService,
        nowProvider: () => fixedNow,
      );
      await provider2.initializationDone;

      expect(provider2.deadlineReminderEnabled, isFalse);
      final enabledResult = await provider2.setDeadlineReminderEnabled(true);
      expect(enabledResult, isFalse);
      expect(provider2.deadlineReminderEnabled, isFalse);
    });

    test('8. Tidak ada duplikasi jadwal saat startup berulang', () async {
      final savedTask = makeTask(
        id: 'task_restart',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([savedTask.toMap()]),
        'taskmate_deadline_reminder_enabled': true,
      });

      final fakeService = Stage4FakeNotificationService();

      // Simulasi startup 1
      final provider1 = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );
      await provider1.initializationDone;
      expect(fakeService.activeSchedules.length, equals(1));

      // Simulasi startup 2 (aplikasi dibuka ulang dengan service/store yang sama)
      final provider2 = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );
      await provider2.initializationDone;
      expect(fakeService.activeSchedules.length, equals(1));
      expect(fakeService.cancelAllCalls, equals(2));
    });

    test('9. Pengaturan tetap konsisten setelah TaskProvider dibuat ulang',
        () async {
      final fakeService1 = Stage4FakeNotificationService();
      final provider1 = TaskProvider(
        notificationService: fakeService1,
        nowProvider: () => fixedNow,
      );
      await provider1.initializationDone;

      // Ubah ke nonaktif
      await provider1.setDeadlineReminderEnabled(false);
      expect(provider1.deadlineReminderEnabled, isFalse);

      // Buat ulang TaskProvider dengan SharedPreferences yang sama
      final fakeService2 = Stage4FakeNotificationService();
      final provider2 = TaskProvider(
        notificationService: fakeService2,
        nowProvider: () => fixedNow,
      );
      await provider2.initializationDone;
      expect(provider2.deadlineReminderEnabled, isFalse);
      expect(fakeService2.activeSchedules, isEmpty);

      // Ubah kembali ke aktif pada instance kedua, lalu buat instance ketiga
      await provider2.setDeadlineReminderEnabled(true);
      expect(provider2.deadlineReminderEnabled, isTrue);

      final fakeService3 = Stage4FakeNotificationService();
      final provider3 = TaskProvider(
        notificationService: fakeService3,
        nowProvider: () => fixedNow,
      );
      await provider3.initializationDone;
      expect(provider3.deadlineReminderEnabled, isTrue);
      expect(fakeService3.activeSchedules, isNotEmpty);
    });

    testWidgets(
        'SettingsScreen menampilkan label/subtitle baru dan menangani penolakan izin dengan feedback jelas',
        (tester) async {
      final savedTask = makeTask(
        id: 'task_ui',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([savedTask.toMap()]),
        'taskmate_deadline_reminder_enabled': true,
      });

      final fakeService = Stage4FakeNotificationService(
        permissionGranted: true,
        notificationsEnabled: true,
      );
      final taskProvider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );
      await taskProvider.initializationDone;

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(create: (_) => AuthProvider()),
            ChangeNotifierProvider<TaskProvider>.value(value: taskProvider),
          ],
          child: const MaterialApp(
            home: SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pengingat Deadline'), findsOneWidget);
      expect(
        find.text(
          'H-1, atau 1 jam sebelum deadline jika waktu tersisa kurang dari 24 jam.',
        ),
        findsOneWidget,
      );

      final switchFinder = find.widgetWithText(
        SwitchListTile,
        'Pengingat Deadline',
      );
      expect(switchFinder, findsOneWidget);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);

      // Matikan pengingat melalui UI switch
      await tester.tap(switchFinder);
      await tester.pumpAndSettle();

      expect(taskProvider.deadlineReminderEnabled, isFalse);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
      expect(fakeService.activeSchedules, isEmpty);
      expect(find.text('Pengingat deadline dinonaktifkan'), findsOneWidget);

      // Simulasikan izin ditolak saat mencoba mengaktifkan kembali
      fakeService.notificationsEnabled = false;
      fakeService.permissionGranted = false;

      await tester.tap(switchFinder);
      await tester.pumpAndSettle();

      expect(taskProvider.deadlineReminderEnabled, isFalse);
      expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
      expect(
        find.textContaining('Izin notifikasi ditolak'),
        findsOneWidget,
      );
    });

    test(
        '10. Perubahan task selama inisialisasi berlangsung tetap menjaga perubahan lokal dan menjalankan sinkronisasi startup',
        () async {
      final oldSavedTask = makeTask(
        id: 'old_saved_task',
        deadline: fixedNow.add(const Duration(days: 5)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([oldSavedTask.toMap()]),
        'taskmate_deadline_reminder_enabled': true,
      });

      final fakeService = Stage4FakeNotificationService(
        permissionGranted: true,
        notificationsEnabled: true,
      );
      final provider = TaskProvider(
        notificationService: fakeService,
        nowProvider: () => fixedNow,
      );

      // Tambah task secara lokal sebelum _initPreferences() selesai
      final localTask = makeTask(
        id: 'local_during_init',
        deadline: fixedNow.add(const Duration(hours: 6)),
      );
      provider.addTask(localTask);

      await provider.initializationDone;
      await provider.pendingNotificationSync;

      // Data lokal tetap terjaga (tidak tertimpa data lama dari SharedPreferences)
      expect(
        provider.allTasks.any((t) => t.id == 'local_during_init'),
        isTrue,
      );
      expect(
        provider.allTasks.any((t) => t.id == 'old_saved_task'),
        isFalse,
      );

      // _syncRemindersOnStartup tetap dijalankan (cancelAll + schedule tanpa duplikasi)
      expect(fakeService.cancelAllCalls, equals(1));
      final localNotifId =
          NotificationService.generateNotificationId('local_during_init');
      expect(fakeService.activeSchedules.containsKey(localNotifId), isTrue);
      expect(
        fakeService.activeSchedules[localNotifId],
        equals(localTask.deadline.subtract(const Duration(hours: 1))),
      );
    });
  });
}
