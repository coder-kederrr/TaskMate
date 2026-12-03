import 'package:flutter_test/flutter_test.dart';
import 'package:taskmate/core/services/notification_service.dart';

class _FakeNotificationService implements NotificationService {
  bool initialized = false;
  bool permissionGranted = true;
  bool notificationsEnabled = true;
  final Map<int, DateTime> scheduledNotifications = {};
  final List<int> cancelledIds = [];
  bool cancelledAll = false;

  @override
  Future<bool> initialize() async {
    initialized = true;
    return true;
  }

  @override
  Future<bool> requestPermissions() async => permissionGranted;

  @override
  Future<bool> areNotificationsEnabled() async => notificationsEnabled;

  @override
  Future<void> scheduleTaskNotification({
    required String taskId,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    if (!scheduledAt.isAfter(DateTime.now())) {
      await cancelTaskNotification(taskId);
      return;
    }
    final id = NotificationService.generateNotificationId(taskId);
    scheduledNotifications[id] = scheduledAt;
  }

  @override
  Future<void> cancelTaskNotification(String taskId) async {
    final id = NotificationService.generateNotificationId(taskId);
    scheduledNotifications.remove(id);
    cancelledIds.add(id);
  }

  @override
  Future<void> cancelAllNotifications() async {
    scheduledNotifications.clear();
    cancelledAll = true;
  }
}

void main() {
  group('NotificationService', () {
    test(
        'generateNotificationId bersifat deterministik dan dalam rentang 32-bit positif',
        () {
      final id1 = NotificationService.generateNotificationId('task_1');
      final id2 = NotificationService.generateNotificationId('task_1');
      final id3 = NotificationService.generateNotificationId('task_2');
      final idLong = NotificationService.generateNotificationId(
        'task_1733210000123_ujian_akhir_semester',
      );

      expect(id1, equals(id2));
      expect(id1, isNot(equals(id3)));
      expect(id1, greaterThan(0));
      expect(id1, lessThanOrEqualTo(0x7FFFFFFF));
      expect(idLong, greaterThan(0));
      expect(idLong, lessThanOrEqualTo(0x7FFFFFFF));
    });

    test(
        'FakeNotificationService dapat diinjeksi dan mengelola jadwal tanpa plugin native',
        () async {
      final service = _FakeNotificationService();
      await service.initialize();
      expect(service.initialized, isTrue);

      final futureTime = DateTime.now().add(const Duration(hours: 2));
      await service.scheduleTaskNotification(
        taskId: 'task_abc',
        title: 'Pengingat Tugas',
        body: 'Deadline segera tiba',
        scheduledAt: futureTime,
      );

      final expectedId = NotificationService.generateNotificationId('task_abc');
      expect(service.scheduledNotifications[expectedId], equals(futureTime));

      // Jadwal ulang ID yang sama tidak menduplikasi entri
      final updatedTime = DateTime.now().add(const Duration(hours: 5));
      await service.scheduleTaskNotification(
        taskId: 'task_abc',
        title: 'Pengingat Tugas',
        body: 'Deadline diperbarui',
        scheduledAt: updatedTime,
      );
      expect(service.scheduledNotifications.length, equals(1));
      expect(service.scheduledNotifications[expectedId], equals(updatedTime));

      // Waktu yang sudah lewat membatalkan jadwal dan tidak menambahkan notifikasi baru
      await service.scheduleTaskNotification(
        taskId: 'task_abc',
        title: 'Pengingat Tugas',
        body: 'Sudah lewat',
        scheduledAt: DateTime.now().subtract(const Duration(minutes: 1)),
      );
      expect(service.scheduledNotifications, isEmpty);

      // Cancel all
      await service.scheduleTaskNotification(
        taskId: 'task_xyz',
        title: 'Tugas Baru',
        body: 'Cek',
        scheduledAt: futureTime,
      );
      await service.cancelAllNotifications();
      expect(service.scheduledNotifications, isEmpty);
      expect(service.cancelledAll, isTrue);
    });
  });
}
