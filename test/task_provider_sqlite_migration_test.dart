import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:taskmate/core/services/notification_service.dart';
import 'package:taskmate/data/datasources/task_database.dart';
import 'package:taskmate/data/dummy/dummy_data.dart';
import 'package:taskmate/data/models/task_model.dart';
import 'package:taskmate/data/repositories/task_repository.dart';
import 'package:taskmate/presentation/providers/task_provider.dart';

class MigrationFakeNotificationService implements NotificationService {
  bool permissionGranted;
  bool notificationsEnabled;

  final Map<int, DateTime> activeSchedules = {};
  final List<String> scheduledTaskIds = [];
  int cancelAllCalls = 0;

  MigrationFakeNotificationService({
    this.permissionGranted = true,
    this.notificationsEnabled = true,
  });

  @override
  Future<bool> initialize() async => true;

  @override
  Future<bool> requestPermissions() async {
    if (permissionGranted) {
      notificationsEnabled = true;
    }
    return permissionGranted;
  }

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
    activeSchedules.clear();
    cancelAllCalls++;
  }
}

class ConfigurableFailingTaskRepository implements TaskRepository {
  final TaskRepository delegate;
  bool failOnGetAll;
  bool failOnGetCount;
  bool failOnInsert;
  bool failOnInsertBatch;
  bool failOnUpdate;
  bool failOnDelete;

  ConfigurableFailingTaskRepository(
    this.delegate, {
    this.failOnGetAll = false,
    this.failOnGetCount = false,
    this.failOnInsert = false,
    this.failOnInsertBatch = false,
    this.failOnUpdate = false,
    this.failOnDelete = false,
  });

  @override
  Future<void> deleteTask(String taskId) async {
    if (failOnDelete) {
      throw Exception('Simulasi kegagalan deleteTask SQLite');
    }
    return delegate.deleteTask(taskId);
  }

  @override
  Future<List<TaskModel>> getAllTasks() async {
    if (failOnGetAll) {
      throw Exception('Simulasi kegagalan getAllTasks SQLite');
    }
    return delegate.getAllTasks();
  }

  @override
  Future<int> getTaskCount() async {
    if (failOnGetCount) {
      throw Exception('Simulasi kegagalan getTaskCount SQLite');
    }
    return delegate.getTaskCount();
  }

  @override
  Future<void> insertTask(TaskModel task) async {
    if (failOnInsert) {
      throw Exception('Simulasi kegagalan insertTask SQLite');
    }
    return delegate.insertTask(task);
  }

  @override
  Future<void> insertTasksBatch(
    List<TaskModel> tasks, {
    bool ignoreConflicts = false,
  }) async {
    if (failOnInsertBatch) {
      throw Exception('Simulasi kegagalan penulisan SQLite saat migrasi');
    }
    return delegate.insertTasksBatch(tasks, ignoreConflicts: ignoreConflicts);
  }

  @override
  Future<void> updateTask(TaskModel task) async {
    if (failOnUpdate) {
      throw Exception('Simulasi kegagalan updateTask SQLite');
    }
    return delegate.updateTask(task);
  }
}

class FailingInsertTaskRepository extends ConfigurableFailingTaskRepository {
  FailingInsertTaskRepository(super.delegate) : super(failOnInsertBatch: true);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;
  late TaskDatabase taskDatabase;
  late SqliteTaskRepository repository;
  late DateTime fixedNow;
  late MigrationFakeNotificationService fakeNotificationService;

  TaskModel makeTask({
    required String id,
    required String title,
    String description = 'Deskripsi migrasi',
    String categoryId = 'cat_mobile',
    String categoryName = 'Pemrograman Mobile',
    required DateTime deadline,
    TaskPriority priority = TaskPriority.high,
    bool isCompleted = false,
    DateTime? createdAt,
  }) {
    return TaskModel(
      id: id,
      title: title,
      description: description,
      categoryId: categoryId,
      categoryName: categoryName,
      deadline: deadline,
      priority: priority,
      isCompleted: isCompleted,
      createdAt: createdAt ?? fixedNow.subtract(const Duration(days: 2)),
    );
  }

  setUp(() async {
    fixedNow = DateTime(2026, 12, 8, 14, 0);
    SharedPreferences.setMockInitialValues({});
    tempDir = await Directory.systemTemp.createTemp('taskmate_migration_test_');
    dbPath = p.join(tempDir.path, TaskDatabase.databaseName);
    taskDatabase = TaskDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: dbPath,
    );
    repository = SqliteTaskRepository(taskDatabase: taskDatabase);
    fakeNotificationService = MigrationFakeNotificationService();
  });

  tearDown(() async {
    await taskDatabase.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('TaskProvider SQLite Integration & Migration Tests', () {
    test(
        '1. Fresh install melakukan seeding DummyData ke SQLite dan set marker',
        () async {
      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );

      await provider.initializationDone;

      final dummyCount = DummyData.getTasks().length;
      expect(provider.totalTasksCount, equals(dummyCount));
      expect(await repository.getTaskCount(), equals(dummyCount));

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_sqlite_migrated_v1'), isTrue);
    });

    test('2. Migrasi data SharedPreferences menjaga seluruh properti TaskModel',
        () async {
      final legacyDeadline = DateTime(2026, 12, 20, 23, 59, 30);
      final legacyCreatedAt = DateTime(2026, 12, 1, 9, 15, 45);
      final legacyTask = makeTask(
        id: 'legacy_task_props',
        title: 'Makalah Sistem Terdistribusi',
        description: 'Kumpulkan format PDF beserta slide presentasi',
        categoryId: 'cat_jarkom',
        categoryName: 'Jaringan Komputer',
        deadline: legacyDeadline,
        priority: TaskPriority.low,
        isCompleted: true,
        createdAt: legacyCreatedAt,
      );

      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([legacyTask.toMap()]),
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      final dbTasks = await repository.getAllTasks();
      expect(dbTasks.length, equals(1));

      final migrated = dbTasks.single;
      expect(migrated.title, equals(legacyTask.title));
      expect(migrated.description, equals(legacyTask.description));
      expect(migrated.categoryId, equals(legacyTask.categoryId));
      expect(migrated.categoryName, equals(legacyTask.categoryName));
      expect(migrated.deadline, equals(legacyDeadline));
      expect(migrated.priority, equals(TaskPriority.low));
      expect(migrated.isCompleted, isTrue);
      expect(migrated.createdAt, equals(legacyCreatedAt));
    });

    test('3. ID task asli tidak berubah setelah migrasi ke SQLite', () async {
      final task1 = makeTask(
        id: 'task_1733001122334',
        title: 'Tugas ID Custom 1',
        deadline: fixedNow.add(const Duration(days: 3)),
      );
      final task2 = makeTask(
        id: 'task_5',
        title: 'Tugas ID Legacy 2',
        deadline: fixedNow.add(const Duration(days: 4)),
      );

      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([task1.toMap(), task2.toMap()]),
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      final idsInProvider = provider.allTasks.map((t) => t.id).toSet();
      final idsInDb = (await repository.getAllTasks()).map((t) => t.id).toSet();

      expect(idsInProvider, equals({'task_1733001122334', 'task_5'}));
      expect(idsInDb, equals({'task_1733001122334', 'task_5'}));
    });

    test('4. Marker migrasi tersimpan setelah migrasi berhasil', () async {
      final task = makeTask(
        id: 'task_marker_check',
        title: 'Uji Marker',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([task.toMap()]),
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_sqlite_migrated_v1'), isTrue);
    });

    test('5. Key lama taskmate_saved_tasks tetap tersedia sebagai backup',
        () async {
      final task = makeTask(
        id: 'task_backup_check',
        title: 'Uji Backup Key',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      final encodedLegacy = jsonEncode([task.toMap()]);
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': encodedLegacy,
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('taskmate_saved_tasks'), equals(encodedLegacy));
    });

    test('6. Restart berulang tidak menggandakan data di SQLite', () async {
      final task1 = makeTask(
        id: 'task_restart_1',
        title: 'Tugas Restart 1',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      final task2 = makeTask(
        id: 'task_restart_2',
        title: 'Tugas Restart 2',
        deadline: fixedNow.add(const Duration(days: 3)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([task1.toMap(), task2.toMap()]),
      });

      // Startup 1 (migrasi)
      final provider1 = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider1.initializationDone;
      expect(await repository.getTaskCount(), equals(2));

      // Startup 2 (sudah bermarker)
      final provider2 = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider2.initializationDone;
      expect(await repository.getTaskCount(), equals(2));
      expect(provider2.totalTasksCount, equals(2));

      // Startup 3
      final provider3 = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider3.initializationDone;
      expect(await repository.getTaskCount(), equals(2));
      expect(provider3.totalTasksCount, equals(2));
    });

    test(
        '7. Recovery ketika database sudah terisi tetapi marker belum tersimpan tidak menimpa/menggandakan data',
        () async {
      // Simulasikan DB sudah punya data hasil migrasi + edit terbaru,
      // namun aplikasi tertutup sebelum marker tersimpan.
      final dbTask = makeTask(
        id: 'task_db_latest',
        title: 'Versi Terbaru di SQLite',
        deadline: fixedNow.add(const Duration(days: 5)),
      );
      await repository.insertTask(dbTask);

      final staleLegacyTask = makeTask(
        id: 'task_db_latest',
        title: 'Versi Lama di SharedPreferences',
        deadline: fixedNow.add(const Duration(days: 1)),
      );
      final extraOldTask = makeTask(
        id: 'task_already_deleted_in_db',
        title: 'Sudah Pernah Dihapus',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([
          staleLegacyTask.toMap(),
          extraOldTask.toMap(),
        ]),
        // taskmate_sqlite_migrated_v1 sengaja tidak diset (false)
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      expect(await repository.getTaskCount(), equals(1));
      expect(provider.totalTasksCount, equals(1));
      expect(
        provider.allTasks.single.title,
        equals('Versi Terbaru di SQLite'),
      );

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_sqlite_migrated_v1'), isTrue);
    });

    test('8. JSON korup pada SharedPreferences tidak menyebabkan crash',
        () async {
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': '{corrupt-json-not-a-list!!!',
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      expect(provider.totalTasksCount, equals(DummyData.getTasks().length));
      expect(
          await repository.getTaskCount(), equals(DummyData.getTasks().length));
    });

    test('9. Kegagalan penulisan database tidak menandai migrasi sukses',
        () async {
      final legacyTask = makeTask(
        id: 'task_fail_db',
        title: 'Tugas Gagal Simpan DB',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([legacyTask.toMap()]),
      });

      final failingRepo = FailingInsertTaskRepository(repository);
      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: failingRepo,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      // Aplikasi tidak crash dan tetap menampilkan data legacy di memori
      expect(provider.totalTasksCount, equals(1));
      expect(provider.allTasks.single.id, equals('task_fail_db'));

      // Marker migrasi TIDAK boleh berubah menjadi true
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_sqlite_migrated_v1'), isNot(isTrue));
    });

    test(
        '10. Mutasi selama inisialisasi tidak menghilangkan data lama dan tidak memunculkan task yang dihapus',
        () async {
      final oldTaskKeep = makeTask(
        id: 'old_keep',
        title: 'Tugas Lama Dipertahankan',
        deadline: fixedNow.add(const Duration(days: 4)),
      );
      final oldTaskDelete = makeTask(
        id: 'old_delete',
        title: 'Tugas Lama Dihapus',
        deadline: fixedNow.add(const Duration(days: 5)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([
          oldTaskKeep.toMap(),
          oldTaskDelete.toMap(),
        ]),
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );

      // Mutasi langsung saat inisialisasi + migrasi masih berlangsung
      final newTaskDuringInit = makeTask(
        id: 'new_during_init',
        title: 'Tugas Baru Saat Init',
        deadline: fixedNow.add(const Duration(hours: 6)),
      );
      provider.addTask(newTaskDuringInit);
      provider.deleteTask(oldTaskDelete.id);

      await provider.initializationDone;
      await provider.pendingStorageSync;

      final memoryIds = provider.allTasks.map((t) => t.id).toSet();
      final dbTasks = await repository.getAllTasks();
      final dbIds = dbTasks.map((t) => t.id).toSet();

      expect(memoryIds, equals({'old_keep', 'new_during_init'}));
      expect(dbIds, equals({'old_keep', 'new_during_init'}));
      expect(dbIds.contains('old_delete'), isFalse);
    });

    test(
        '11. Operasi CRUD berurutan menghasilkan kondisi database SQLite yang benar',
        () async {
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': '[]',
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      final taskA = makeTask(
        id: 'crud_a',
        title: 'Task A',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      final taskB = makeTask(
        id: 'crud_b',
        title: 'Task B',
        deadline: fixedNow.add(const Duration(hours: 8)),
      );

      // Rangkaian operasi berurutan tanpa jeda await di antaranya
      provider.addTask(taskA);
      provider.addTask(taskB);
      provider.updateTask(
        taskA.copyWith(
          title: 'Task A Updated',
          deadline: fixedNow.add(const Duration(hours: 10)),
        ),
      );
      provider.toggleTaskStatus('crud_a');
      provider.deleteTask('crud_b');

      await provider.pendingStorageSync;
      await provider.pendingNotificationSync;

      final dbTasks = await repository.getAllTasks();
      expect(dbTasks.length, equals(1));
      expect(dbTasks.single.id, equals('crud_a'));
      expect(dbTasks.single.title, equals('Task A Updated'));
      expect(dbTasks.single.isCompleted, isTrue);

      // Pastikan taskB tidak muncul kembali & notifikasi keduanya bersih
      expect(provider.allTasks.any((t) => t.id == 'crud_b'), isFalse);
      expect(fakeNotificationService.activeSchedules, isEmpty);
    });

    test(
        '12. Preferensi notifikasi tetap tersimpan di SharedPreferences setelah migrasi SQLite',
        () async {
      final task = makeTask(
        id: 'task_pref_sqlite',
        title: 'Task Preferensi',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([task.toMap()]),
        'taskmate_deadline_reminder_enabled': true,
        'taskmate_notification_permission_requested': true,
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;

      expect(provider.deadlineReminderEnabled, isTrue);

      await provider.setDeadlineReminderEnabled(false);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('taskmate_deadline_reminder_enabled'), isFalse);
      expect(
        prefs.getBool('taskmate_notification_permission_requested'),
        isTrue,
      );
      expect(fakeNotificationService.activeSchedules, isEmpty);

      // Buat ulang provider untuk memastikan preferensi tetap konsisten dari SharedPreferences
      final providerReloaded = TaskProvider(
        notificationService: MigrationFakeNotificationService(),
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );
      await providerReloaded.initializationDone;
      expect(providerReloaded.deadlineReminderEnabled, isFalse);
    });

    test('13. Sinkronisasi notifikasi startup memakai data final dari SQLite',
        () async {
      final sqliteTaskFar = makeTask(
        id: 'sqlite_task_far',
        title: 'Task SQLite >24j',
        deadline: fixedNow.add(const Duration(hours: 30)),
      );
      final sqliteTaskSoon = makeTask(
        id: 'sqlite_task_soon',
        title: 'Task SQLite 5j',
        deadline: fixedNow.add(const Duration(hours: 5)),
      );
      final sqliteTaskDone = makeTask(
        id: 'sqlite_task_done',
        title: 'Task SQLite Selesai',
        deadline: fixedNow.add(const Duration(days: 3)),
        isCompleted: true,
      );

      await repository.insertTasksBatch([
        sqliteTaskFar,
        sqliteTaskSoon,
        sqliteTaskDone,
      ]);
      SharedPreferences.setMockInitialValues({
        'taskmate_sqlite_migrated_v1': true,
        'taskmate_deadline_reminder_enabled': true,
      });

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: repository,
        nowProvider: () => fixedNow,
      );

      // Sebelum initializationDone selesai, belum boleh menjadwalkan DummyData
      expect(fakeNotificationService.scheduledTaskIds, isEmpty);
      expect(fakeNotificationService.cancelAllCalls, equals(0));

      await provider.initializationDone;

      expect(fakeNotificationService.cancelAllCalls, equals(1));
      expect(fakeNotificationService.activeSchedules.length, equals(2));
      expect(
        fakeNotificationService.activeSchedules[
            NotificationService.generateNotificationId('sqlite_task_far')],
        equals(sqliteTaskFar.deadline.subtract(const Duration(hours: 24))),
      );
      expect(
        fakeNotificationService.activeSchedules[
            NotificationService.generateNotificationId('sqlite_task_soon')],
        equals(sqliteTaskSoon.deadline.subtract(const Duration(hours: 1))),
      );
      expect(
        fakeNotificationService.activeSchedules.containsKey(
          NotificationService.generateNotificationId('sqlite_task_done'),
        ),
        isFalse,
      );
    });

    test(
        '14. Fallback saat inisialisasi SQLite gagal tetap menyimpan CRUD ke SharedPreferences dan bertahan setelah restart',
        () async {
      final legacyTask = makeTask(
        id: 'fallback_init_keep',
        title: 'Task Awal Fallback',
        deadline: fixedNow.add(const Duration(days: 3)),
      );
      SharedPreferences.setMockInitialValues({
        'taskmate_saved_tasks': jsonEncode([legacyTask.toMap()]),
      });

      final failingRepo = ConfigurableFailingTaskRepository(
        repository,
        failOnGetCount: true,
        failOnGetAll: true,
        failOnInsertBatch: true,
      );

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: failingRepo,
        nowProvider: () => fixedNow,
      );

      // Mutasi selama init tetap harus ikut tersimpan ke SharedPreferences saat fallback
      final initAddedTask = makeTask(
        id: 'fallback_init_added',
        title: 'Task Tambah Saat Init',
        deadline: fixedNow.add(const Duration(days: 1)),
      );
      provider.addTask(initAddedTask);

      await provider.initializationDone;
      expect(provider.isUsingSqlite, isFalse);

      // Lakukan CRUD setelah masuk mode fallback
      final addedAfterInit = makeTask(
        id: 'fallback_after_init',
        title: 'Task Tambah Setelah Init',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      provider.addTask(addedAfterInit);
      provider.updateTask(
        legacyTask.copyWith(title: 'Task Awal Diubah di Fallback'),
      );
      provider.toggleTaskStatus(initAddedTask.id);
      await provider.pendingStorageSync;

      // Restart saat SQLite masih bermasalah -> baca dari SharedPreferences
      final restartedWhileFailing = TaskProvider(
        notificationService: MigrationFakeNotificationService(),
        taskRepository: failingRepo,
        nowProvider: () => fixedNow,
      );
      await restartedWhileFailing.initializationDone;

      expect(restartedWhileFailing.isUsingSqlite, isFalse);
      expect(restartedWhileFailing.totalTasksCount, equals(3));
      expect(
        restartedWhileFailing.allTasks
            .firstWhere((t) => t.id == legacyTask.id)
            .title,
        equals('Task Awal Diubah di Fallback'),
      );
      expect(
        restartedWhileFailing.allTasks
            .firstWhere((t) => t.id == initAddedTask.id)
            .isCompleted,
        isTrue,
      );
      expect(
        restartedWhileFailing.allTasks.any((t) => t.id == addedAfterInit.id),
        isTrue,
      );
    });

    test(
        '15. Kegagalan operasi SQLite saat runtime mengalihkan provider ke fallback SharedPreferences dan bertahan setelah restart',
        () async {
      final initialTask = makeTask(
        id: 'runtime_initial',
        title: 'Task Awal SQLite',
        deadline: fixedNow.add(const Duration(days: 4)),
      );
      await repository.insertTask(initialTask);

      SharedPreferences.setMockInitialValues({
        'taskmate_sqlite_migrated_v1': true,
        'taskmate_saved_tasks': jsonEncode([initialTask.toMap()]),
      });

      final flakyRepo = ConfigurableFailingTaskRepository(
        repository,
        failOnInsert: true,
      );

      final provider = TaskProvider(
        notificationService: fakeNotificationService,
        taskRepository: flakyRepo,
        nowProvider: () => fixedNow,
      );
      await provider.initializationDone;
      expect(provider.isUsingSqlite, isTrue);

      // Operasi insert SQLite gagal -> otomatis beralih ke fallback SharedPreferences
      final runtimeAdded = makeTask(
        id: 'runtime_fallback_added',
        title: 'Task Baru Saat SQLite Error',
        deadline: fixedNow.add(const Duration(days: 2)),
      );
      provider.addTask(runtimeAdded);
      await provider.pendingStorageSync;

      expect(provider.isUsingSqlite, isFalse);

      // Operasi berikutnya dalam mode fallback juga langsung tersimpan ke SharedPreferences
      provider.updateTask(
        initialTask.copyWith(title: 'Task Awal Diubah Setelah Fallback'),
      );
      await provider.pendingStorageSync;

      // Data SQLite yang sudah ada sebelumnya tidak dihapus
      expect(await repository.getTaskCount(), equals(1));

      // Restart dalam kondisi SQLite gagal -> data fallback tetap tersedia
      flakyRepo.failOnGetAll = true;
      final restartedProvider = TaskProvider(
        notificationService: MigrationFakeNotificationService(),
        taskRepository: flakyRepo,
        nowProvider: () => fixedNow,
      );
      await restartedProvider.initializationDone;

      expect(restartedProvider.isUsingSqlite, isFalse);
      expect(restartedProvider.totalTasksCount, equals(2));
      expect(
        restartedProvider.allTasks.any((t) => t.id == 'runtime_fallback_added'),
        isTrue,
      );
      expect(
        restartedProvider.allTasks
            .firstWhere((t) => t.id == 'runtime_initial')
            .title,
        equals('Task Awal Diubah Setelah Fallback'),
      );
    });
  });
}
