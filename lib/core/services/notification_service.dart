import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tz;
import 'package:timezone/timezone.dart' as tz;

/// Abstraksi layanan notifikasi lokal agar mudah diinjeksi dan diuji
/// menggunakan fake/mock tanpa bergantung pada plugin native.
abstract class NotificationService {
  /// Menghasilkan ID integer 32-bit positif yang deterministik dari [taskId].
  ///
  /// Menggunakan algoritma FNV-1a 32-bit (UTF-8) agar hasil selalu konsisten
  /// lintas sesi dan restart aplikasi (tidak bergantung pada `String.hashCode`).
  static int generateNotificationId(String taskId) {
    const int fnvOffsetBasis = 0x811c9dc5;
    const int fnvPrime = 0x01000193;

    var hash = fnvOffsetBasis;
    for (final byte in utf8.encode(taskId)) {
      hash ^= byte;
      final low = (hash & 0xFFFF) * fnvPrime;
      final high = ((hash >> 16) & 0xFFFF) * fnvPrime;
      hash = (low + ((high & 0xFFFF) << 16)) & 0xFFFFFFFF;
    }

    // Batasi ke rentang integer 32-bit bertanda non-negatif [1, 0x7FFFFFFF].
    final positiveId = hash & 0x7FFFFFFF;
    return positiveId == 0 ? 1 : positiveId;
  }

  /// Menginisialisasi plugin notifikasi, channel Android, dan zona waktu.
  Future<bool> initialize();

  /// Meminta izin notifikasi runtime (Android 13+ / API 33+).
  Future<bool> requestPermissions();

  /// Memeriksa apakah aplikasi diizinkan menampilkan notifikasi.
  Future<bool> areNotificationsEnabled();

  /// Menjadwalkan notifikasi pengingat tugas pada [scheduledAt].
  ///
  /// Tidak akan menjadwalkan notifikasi jika [scheduledAt] sudah lewat.
  Future<void> scheduleTaskNotification({
    required String taskId,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  });

  /// Membatalkan notifikasi terjadwal untuk tugas dengan [taskId].
  Future<void> cancelTaskNotification(String taskId);

  /// Membatalkan seluruh notifikasi TaskMate yang aktif atau terjadwal.
  Future<void> cancelAllNotifications();
}

/// Implementasi [NotificationService] berbasis `flutter_local_notifications`.
class LocalNotificationService implements NotificationService {
  static const String channelId = 'taskmate_deadline_reminders';
  static const String channelName = 'Pengingat Deadline Tugas';
  static const String channelDescription =
      'Notifikasi pengingat sebelum batas waktu pengumpulan tugas kuliah';

  final FlutterLocalNotificationsPlugin _plugin;
  final void Function(NotificationResponse)? _onNotificationTap;

  bool _isInitialized = false;
  bool _isTimeZoneConfigured = false;
  Future<bool>? _initializationFuture;

  LocalNotificationService({
    FlutterLocalNotificationsPlugin? plugin,
    void Function(NotificationResponse)? onNotificationTap,
  })  : _plugin = plugin ?? FlutterLocalNotificationsPlugin(),
        _onNotificationTap = onNotificationTap;

  bool get isInitialized => _isInitialized;

  @override
  Future<bool> initialize() {
    if (_isInitialized) return Future.value(true);
    if (_initializationFuture != null) return _initializationFuture!;

    _initializationFuture = _performInitialize();
    return _initializationFuture!;
  }

  Future<bool> _performInitialize() async {
    try {
      await _configureLocalTimeZone();

      const androidInitSettings =
          AndroidInitializationSettings('@mipmap/ic_launcher');
      const initializationSettings = InitializationSettings(
        android: androidInitSettings,
      );

      final initialized = await _plugin.initialize(
        settings: initializationSettings,
        onDidReceiveNotificationResponse: _onNotificationTap,
      );

      final androidPlugin = _resolveAndroidPlugin();
      if (androidPlugin != null) {
        const channel = AndroidNotificationChannel(
          channelId,
          channelName,
          description: channelDescription,
          importance: Importance.high,
        );
        await androidPlugin.createNotificationChannel(channel);
      }

      _isInitialized = initialized ?? false;
      if (!_isInitialized) {
        debugPrint(
          '[NotificationService] Plugin notifikasi mengembalikan false saat inisialisasi.',
        );
      }
      return _isInitialized;
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Gagal menginisialisasi layanan notifikasi: '
        '$e\n$stackTrace',
      );
      _isInitialized = false;
      return false;
    } finally {
      _initializationFuture = null;
    }
  }

  Future<void> _configureLocalTimeZone() async {
    if (_isTimeZoneConfigured) return;

    tz.initializeTimeZones();
    try {
      final TimezoneInfo currentTimeZone =
          await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(currentTimeZone.identifier));
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Gagal mengambil zona waktu perangkat, '
        'menggunakan fallback UTC: $e\n$stackTrace',
      );
      tz.setLocalLocation(tz.UTC);
    }
    _isTimeZoneConfigured = true;
  }

  AndroidFlutterLocalNotificationsPlugin? _resolveAndroidPlugin() {
    return _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
  }

  @override
  Future<bool> requestPermissions() async {
    try {
      final ready = await initialize();
      if (!ready) return false;

      final androidPlugin = _resolveAndroidPlugin();
      if (androidPlugin == null) return false;

      final granted = await androidPlugin.requestNotificationsPermission();
      if (granted != null) {
        return granted;
      }
      return await androidPlugin.areNotificationsEnabled() ?? false;
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Gagal meminta izin notifikasi: $e\n$stackTrace',
      );
      return false;
    }
  }

  @override
  Future<bool> areNotificationsEnabled() async {
    try {
      final ready = await initialize();
      if (!ready) return false;

      final androidPlugin = _resolveAndroidPlugin();
      if (androidPlugin == null) return false;

      return await androidPlugin.areNotificationsEnabled() ?? false;
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Gagal memeriksa izin notifikasi: $e\n$stackTrace',
      );
      return false;
    }
  }

  Future<AndroidScheduleMode> _resolveAndroidScheduleMode(
    AndroidFlutterLocalNotificationsPlugin? androidPlugin,
  ) async {
    if (androidPlugin == null) {
      return AndroidScheduleMode.inexactAllowWhileIdle;
    }

    try {
      final canScheduleExact =
          await androidPlugin.canScheduleExactNotifications();
      if (canScheduleExact == true) {
        return AndroidScheduleMode.exactAllowWhileIdle;
      }
    } catch (e) {
      debugPrint(
        '[NotificationService] Gagal memeriksa izin exact alarm, '
        'menggunakan mode inexact: $e',
      );
    }

    return AndroidScheduleMode.inexactAllowWhileIdle;
  }

  @override
  Future<void> scheduleTaskNotification({
    required String taskId,
    required String title,
    required String body,
    required DateTime scheduledAt,
    String? payload,
  }) async {
    final notificationId = NotificationService.generateNotificationId(taskId);

    // Jangan menjadwalkan notifikasi untuk waktu yang sudah lewat.
    if (!scheduledAt.isAfter(DateTime.now())) {
      await cancelTaskNotification(taskId);
      return;
    }

    final ready = await initialize();
    if (!ready) {
      debugPrint(
        '[NotificationService] Penjadwalan dibatalkan untuk task $taskId '
        'karena layanan notifikasi belum terinisialisasi.',
      );
      return;
    }

    final tzScheduledDate = tz.TZDateTime.from(scheduledAt, tz.local);
    if (!tzScheduledDate.isAfter(tz.TZDateTime.now(tz.local))) {
      await cancelTaskNotification(taskId);
      return;
    }

    const androidDetails = AndroidNotificationDetails(
      channelId,
      channelName,
      channelDescription: channelDescription,
      importance: Importance.high,
      priority: Priority.high,
    );
    const notificationDetails = NotificationDetails(android: androidDetails);

    final androidPlugin = _resolveAndroidPlugin();
    final scheduleMode = await _resolveAndroidScheduleMode(androidPlugin);

    try {
      // Batalkan jadwal sebelumnya dengan ID yang sama untuk mencegah duplikasi.
      await _plugin.cancel(id: notificationId);

      await _plugin.zonedSchedule(
        id: notificationId,
        title: title,
        body: body,
        scheduledDate: tzScheduledDate,
        notificationDetails: notificationDetails,
        androidScheduleMode: scheduleMode,
        payload: payload ?? taskId,
      );
    } on PlatformException catch (e, stackTrace) {
      if (scheduleMode == AndroidScheduleMode.exactAllowWhileIdle) {
        debugPrint(
          '[NotificationService] Exact alarm gagal untuk task $taskId '
          '(${e.code}), beralih ke inexactAllowWhileIdle.',
        );
        try {
          await _plugin.zonedSchedule(
            id: notificationId,
            title: title,
            body: body,
            scheduledDate: tzScheduledDate,
            notificationDetails: notificationDetails,
            androidScheduleMode: AndroidScheduleMode.inexactAllowWhileIdle,
            payload: payload ?? taskId,
          );
          return;
        } catch (fallbackError, fallbackStack) {
          debugPrint(
            '[NotificationService] Fallback inexact alarm gagal untuk task '
            '$taskId: $fallbackError\n$fallbackStack',
          );
          return;
        }
      }
      debugPrint(
        '[NotificationService] Gagal menjadwalkan notifikasi untuk task '
        '$taskId: $e\n$stackTrace',
      );
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Error tak terduga saat menjadwalkan task '
        '$taskId: $e\n$stackTrace',
      );
    }
  }

  @override
  Future<void> cancelTaskNotification(String taskId) async {
    try {
      final notificationId = NotificationService.generateNotificationId(taskId);
      await _plugin.cancel(id: notificationId);
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Gagal membatalkan notifikasi untuk task '
        '$taskId: $e\n$stackTrace',
      );
    }
  }

  @override
  Future<void> cancelAllNotifications() async {
    try {
      await _plugin.cancelAll();
    } catch (e, stackTrace) {
      debugPrint(
        '[NotificationService] Gagal membatalkan seluruh notifikasi: '
        '$e\n$stackTrace',
      );
    }
  }
}
