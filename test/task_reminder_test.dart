import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:taskmate/core/services/notification_service.dart';
import 'package:taskmate/data/models/task_model.dart';
import 'package:taskmate/presentation/providers/task_provider.dart';

class ScheduledRecord {
  final String taskId;
  final String title;
  final String body;
  final DateTime scheduledAt;
  final String? payload;

  ScheduledRecord({
    required this.taskId,
    required this.title,
    required this.body,
    required this.scheduledAt,
    this.payload,
  });
}

class FakeNotificationService implements NotificationService {
  bool shouldThrowOnSchedule = false;
  bool shouldThrowOnCancel = false;

  final Map<int, ScheduledRecord> activeSchedules = {};
  final List<ScheduledRecord> scheduleHistory = [];
  final List<String> cancelledTaskIds = [];
  int cancelAllCount = 0;

  @override
  Future<bool> initialize() async => true;

  @override
  Future<bool> requestPermissions() async => true;

  @override
  Future<bool> areNotificationsEnabled() async => true;

  @override
  Future<void> scheduleTaskNotification({
    required String taskId,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    if (shouldThrowOnSchedule) {
      throw Exception('Simulasi kegagalan schedule notification');
    }

    final id = NotificationService.generateNotificationId(taskId);
    final record = ScheduledRecord(
      taskId: taskId,
      title: title,
      body: body,
      scheduledAt: scheduledAt,
      payload: payload,
    );
    activeSchedules[id] = record;
    scheduleHistory.add(record);
  }

  @override
  Future<void> cancelTaskNotification(String taskId) async {
    if (shouldThrowOnCancel) {
      throw Exception('Simulasi kegagalan cancel notification');
    }

    final id = NotificationService.generateNotificationId(taskId);
    activeSchedules.remove(id);
    cancelledTaskIds.add(taskId);
  }

  @override
  Future<void> cancelAllNotifications() async {
    activeSchedules.clear();
    cancelAllCount++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late DateTime fixedNow;
  late FakeNotificationService fakeNotificationService;
  late TaskProvider taskProvider;

  TaskModel buildTask({
    required String id,
    required DateTime deadline,
    bool isCompleted = false,
    String title = 'Tugas Uji',
  }) {
    return TaskModel(
      id: id,
      title: title,
      description: 'Deskripsi uji',
      categoryId: 'cat_mobile',
      categoryName: 'Pemrograman Mobile',
      deadline: deadline,
      priority: TaskPriority.high,
      isCompleted: isCompleted,
      createdAt: fixedNow.subtract(const Duration(days: 1)),
    );
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'taskmate_saved_tasks': '[]',
    });
    fixedNow = DateTime(2026, 12, 3, 15, 0);
    fakeNotificationService = FakeNotificationService();
    taskProvider = TaskProvider(
      notificationService: fakeNotificationService,
      nowProvider: () => fixedNow,
    );
    await taskProvider.initializationDone;
  });

  group('TaskProvider Deadline Reminder Integration Tests', () {
    test(
        '1. Tambah task dengan deadline lebih dari 24 jam menjadwalkan 24 jam sebelum deadline',
        () async {
      final deadline = fixedNow.add(const Duration(hours: 30));
      final task = buildTask(id: 'task_gt_24h', deadline: deadline);

      taskProvider.addTask(task);
      await taskProvider.pendingNotificationSync;

      final notifId = NotificationService.generateNotificationId(task.id);
      expect(
          fakeNotificationService.activeSchedules.containsKey(notifId), isTrue);
      expect(
        fakeNotificationService.activeSchedules[notifId]!.scheduledAt,
        equals(deadline.subtract(const Duration(hours: 24))),
      );
    });

    test(
        '2. Tambah task dengan deadline 1-24 jam menjadwalkan 1 jam sebelum deadline',
        () async {
      // Kasus di dalam rentang (> 1 jam dan <= 24 jam), termasuk tepat 24 jam
      final deadlineExact24h = fixedNow.add(const Duration(hours: 24));
      final taskExact24h =
          buildTask(id: 'task_24h', deadline: deadlineExact24h);

      final deadline5h = fixedNow.add(const Duration(hours: 5));
      final task5h = buildTask(id: 'task_5h', deadline: deadline5h);

      taskProvider.addTask(taskExact24h);
      taskProvider.addTask(task5h);
      await taskProvider.pendingNotificationSync;

      final id24 = NotificationService.generateNotificationId(taskExact24h.id);
      final id5 = NotificationService.generateNotificationId(task5h.id);

      expect(
        fakeNotificationService.activeSchedules[id24]!.scheduledAt,
        equals(deadlineExact24h.subtract(const Duration(hours: 1))),
      );
      expect(
        fakeNotificationService.activeSchedules[id5]!.scheduledAt,
        equals(deadline5h.subtract(const Duration(hours: 1))),
      );
    });

    test(
        '3. Tambah task dengan deadline <= 1 jam tidak menjadwalkan notifikasi',
        () async {
      final taskExact1h = buildTask(
        id: 'task_1h',
        deadline: fixedNow.add(const Duration(hours: 1)),
      );
      final task30m = buildTask(
        id: 'task_30m',
        deadline: fixedNow.add(const Duration(minutes: 30)),
      );

      taskProvider.addTask(taskExact1h);
      taskProvider.addTask(task30m);
      await taskProvider.pendingNotificationSync;

      expect(fakeNotificationService.activeSchedules, isEmpty);
      expect(fakeNotificationService.scheduleHistory, isEmpty);
      expect(
        fakeNotificationService.cancelledTaskIds,
        containsAll(['task_1h', 'task_30m']),
      );
    });

    test(
        '4. Tambah task dengan deadline sudah lewat tidak menjadwalkan notifikasi',
        () async {
      final taskOverdue = buildTask(
        id: 'task_overdue',
        deadline: fixedNow.subtract(const Duration(hours: 2)),
      );

      taskProvider.addTask(taskOverdue);
      await taskProvider.pendingNotificationSync;

      expect(fakeNotificationService.activeSchedules, isEmpty);
      expect(fakeNotificationService.scheduleHistory, isEmpty);
      expect(
          fakeNotificationService.cancelledTaskIds, contains('task_overdue'));
    });

    test(
        '5. Edit deadline membatalkan jadwal lama dan menggantinya dengan jadwal baru',
        () async {
      final initialDeadline = fixedNow.add(const Duration(days: 2));
      final task = buildTask(id: 'task_edit', deadline: initialDeadline);

      taskProvider.addTask(task);
      await taskProvider.pendingNotificationSync;

      final notifId = NotificationService.generateNotificationId(task.id);
      expect(
        fakeNotificationService.activeSchedules[notifId]!.scheduledAt,
        equals(initialDeadline.subtract(const Duration(hours: 24))),
      );

      // Ubah deadline menjadi 6 jam lagi -> harus batal jadwal lama & jadwalkan 1 jam sebelum deadline baru
      final newDeadline = fixedNow.add(const Duration(hours: 6));
      taskProvider.updateTask(task.copyWith(deadline: newDeadline));
      await taskProvider.pendingNotificationSync;

      expect(fakeNotificationService.cancelledTaskIds, contains(task.id));
      expect(fakeNotificationService.activeSchedules.length, equals(1));
      expect(
        fakeNotificationService.activeSchedules[notifId]!.scheduledAt,
        equals(newDeadline.subtract(const Duration(hours: 1))),
      );
    });

    test('6. Hapus task membatalkan notifikasi yang terkait', () async {
      final task = buildTask(
        id: 'task_delete',
        deadline: fixedNow.add(const Duration(days: 3)),
      );

      taskProvider.addTask(task);
      await taskProvider.pendingNotificationSync;
      expect(fakeNotificationService.activeSchedules.length, equals(1));

      taskProvider.deleteTask(task.id);
      await taskProvider.pendingNotificationSync;

      expect(fakeNotificationService.activeSchedules, isEmpty);
      expect(fakeNotificationService.cancelledTaskIds, contains(task.id));
      expect(
        taskProvider.allTasks.any((t) => t.id == task.id),
        isFalse,
      );
    });

    test('7. Tandai task selesai membatalkan notifikasi aktif', () async {
      final task = buildTask(
        id: 'task_complete',
        deadline: fixedNow.add(const Duration(days: 2)),
      );

      taskProvider.addTask(task);
      await taskProvider.pendingNotificationSync;
      expect(fakeNotificationService.activeSchedules.length, equals(1));

      taskProvider.toggleTaskStatus(task.id);
      await taskProvider.pendingNotificationSync;

      expect(fakeNotificationService.activeSchedules, isEmpty);
      expect(fakeNotificationService.cancelledTaskIds, contains(task.id));
      expect(
        taskProvider.allTasks.firstWhere((t) => t.id == task.id).isCompleted,
        isTrue,
      );
    });

    test(
        '8. Tandai task selesai menjadi belum selesai menjadwalkan ulang sesuai sisa deadline',
        () async {
      final deadline = fixedNow.add(const Duration(hours: 10));
      final task = buildTask(
        id: 'task_reopen',
        deadline: deadline,
        isCompleted: true,
      );

      taskProvider.addTask(task);
      await taskProvider.pendingNotificationSync;
      expect(fakeNotificationService.activeSchedules, isEmpty);

      // Ubah status dari selesai menjadi belum selesai
      taskProvider.toggleTaskStatus(task.id);
      await taskProvider.pendingNotificationSync;

      final notifId = NotificationService.generateNotificationId(task.id);
      expect(
          fakeNotificationService.activeSchedules.containsKey(notifId), isTrue);
      expect(
        fakeNotificationService.activeSchedules[notifId]!.scheduledAt,
        equals(deadline.subtract(const Duration(hours: 1))),
      );
    });

    test(
        '9. Kegagalan layanan notifikasi tidak menggagalkan operasi CRUD task dan penyimpanan',
        () async {
      fakeNotificationService.shouldThrowOnSchedule = true;
      fakeNotificationService.shouldThrowOnCancel = true;

      final initialCount = taskProvider.totalTasksCount;
      final task = buildTask(
        id: 'task_resilient',
        deadline: fixedNow.add(const Duration(days: 2)),
        title: 'Task Tetap Tersimpan',
      );

      // Add harus tetap berhasil walau schedule throw
      taskProvider.addTask(task);
      await taskProvider.pendingNotificationSync;
      expect(taskProvider.totalTasksCount, equals(initialCount + 1));
      expect(
        taskProvider.allTasks.any((t) => t.id == task.id),
        isTrue,
      );

      // Update harus tetap berhasil walau cancel & schedule throw
      const updatedTitle = 'Task Terupdate Walau Notif Error';
      taskProvider.updateTask(task.copyWith(title: updatedTitle));
      await taskProvider.pendingNotificationSync;
      expect(
        taskProvider.allTasks.firstWhere((t) => t.id == task.id).title,
        equals(updatedTitle),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('taskmate_saved_tasks'), contains(updatedTitle));

      // Toggle harus tetap berhasil walau cancel throw
      taskProvider.toggleTaskStatus(task.id);
      await taskProvider.pendingNotificationSync;
      expect(
        taskProvider.allTasks.firstWhere((t) => t.id == task.id).isCompleted,
        isTrue,
      );

      // Delete harus tetap berhasil walau cancel throw
      taskProvider.deleteTask(task.id);
      await taskProvider.pendingNotificationSync;
      expect(taskProvider.totalTasksCount, equals(initialCount));
      expect(
        taskProvider.allTasks.any((t) => t.id == task.id),
        isFalse,
      );
    });

    test(
        '10. Tidak ada penjadwalan ganda saat task diupdate atau di-toggle berulang kali',
        () async {
      final task = buildTask(
        id: 'task_no_dup',
        deadline: fixedNow.add(const Duration(days: 3)),
      );

      taskProvider.addTask(task);
      taskProvider.updateTask(
        task.copyWith(deadline: fixedNow.add(const Duration(days: 4))),
      );
      taskProvider.updateTask(
        task.copyWith(deadline: fixedNow.add(const Duration(hours: 12))),
      );
      taskProvider.toggleTaskStatus(task.id); // selesai
      taskProvider.toggleTaskStatus(task.id); // belum selesai

      await taskProvider.pendingNotificationSync;

      final notifId = NotificationService.generateNotificationId(task.id);
      expect(fakeNotificationService.activeSchedules.length, equals(1));
      expect(
          fakeNotificationService.activeSchedules.containsKey(notifId), isTrue);
      expect(
        fakeNotificationService.activeSchedules[notifId]!.scheduledAt,
        equals(fixedNow.add(const Duration(hours: 11))),
      );
    });
  });
}
