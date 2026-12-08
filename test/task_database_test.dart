import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:taskmate/data/datasources/task_database.dart';
import 'package:taskmate/data/models/task_model.dart';
import 'package:taskmate/data/repositories/task_repository.dart';

void main() {
  sqfliteFfiInit();

  late Directory tempDir;
  late String dbPath;
  late TaskDatabase taskDatabase;
  late SqliteTaskRepository repository;

  TaskModel makeTask({
    required String id,
    String title = 'Tugas Uji SQLite',
    String description = 'Deskripsi tugas uji',
    String categoryId = 'cat_mobile',
    String categoryName = 'Pemrograman Mobile',
    DateTime? deadline,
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
      deadline: deadline ?? DateTime(2026, 12, 15, 23, 59),
      priority: priority,
      isCompleted: isCompleted,
      createdAt: createdAt ?? DateTime(2026, 12, 8, 10, 0),
    );
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('taskmate_sqlite_test_');
    dbPath = p.join(tempDir.path, TaskDatabase.databaseName);
    taskDatabase = TaskDatabase(
      databaseFactory: databaseFactoryFfi,
      databasePath: dbPath,
    );
    repository = SqliteTaskRepository(taskDatabase: taskDatabase);
  });

  tearDown(() async {
    await taskDatabase.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('TaskDatabase & SqliteTaskRepository Tests', () {
    test('1. Database berhasil dibuat dan membuka instance tunggal yang sama',
        () async {
      final results = await Future.wait([
        taskDatabase.database,
        taskDatabase.database,
      ]);

      expect(results[0].isOpen, isTrue);
      expect(identical(results[0], results[1]), isTrue);
      expect(await File(dbPath).exists(), isTrue);
    });

    test('2. Tabel tasks dan index deadline tersedia setelah inisialisasi',
        () async {
      final db = await taskDatabase.database;

      final tables = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?",
        [TaskDatabase.tasksTable],
      );
      expect(tables.length, equals(1));
      expect(tables.first['name'], equals(TaskDatabase.tasksTable));

      final indexes = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type = 'index' AND name = ?",
        [TaskDatabase.deadlineIndexName],
      );
      expect(indexes.length, equals(1));
      expect(indexes.first['name'], equals(TaskDatabase.deadlineIndexName));
    });

    test('3. Insert satu task berhasil', () async {
      final task = makeTask(id: 'task_single_1');
      await repository.insertTask(task);

      final count = await repository.getTaskCount();
      expect(count, equals(1));

      final tasks = await repository.getAllTasks();
      expect(tasks.length, equals(1));
      expect(tasks.first.id, equals('task_single_1'));
    });

    test('4. Insert beberapa task sekaligus (batch) berhasil', () async {
      final batchTasks = [
        makeTask(
          id: 'task_batch_2',
          deadline: DateTime(2026, 12, 20, 12, 0),
        ),
        makeTask(
          id: 'task_batch_1',
          deadline: DateTime(2026, 12, 10, 8, 0),
        ),
        makeTask(
          id: 'task_batch_3',
          deadline: DateTime(2026, 12, 25, 18, 0),
        ),
      ];

      await repository.insertTasksBatch(batchTasks);

      final count = await repository.getTaskCount();
      expect(count, equals(3));
    });

    test('5. Get all tasks mengembalikan data yang benar dan terurut deadline',
        () async {
      final taskLater = makeTask(
        id: 'task_later',
        title: 'Tugas Akhir',
        deadline: DateTime(2026, 12, 22, 10, 0),
      );
      final taskEarlier = makeTask(
        id: 'task_earlier',
        title: 'Tugas Awal',
        deadline: DateTime(2026, 12, 12, 10, 0),
      );

      await repository.insertTasksBatch([taskLater, taskEarlier]);
      final tasks = await repository.getAllTasks();

      expect(tasks.length, equals(2));
      expect(tasks[0].id, equals('task_earlier'));
      expect(tasks[1].id, equals('task_later'));
    });

    test('6. Update task berhasil memperbarui seluruh kolom yang diubah',
        () async {
      final original = makeTask(
        id: 'task_update_1',
        title: 'Judul Awal',
        priority: TaskPriority.low,
        isCompleted: false,
      );
      await repository.insertTask(original);

      final updatedDeadline = DateTime(2026, 12, 28, 17, 30);
      final updated = original.copyWith(
        title: 'Judul Diperbarui',
        description: 'Deskripsi Baru',
        categoryId: 'cat_db',
        categoryName: 'Basis Data Lanjut',
        deadline: updatedDeadline,
        priority: TaskPriority.high,
        isCompleted: true,
      );

      await repository.updateTask(updated);

      final tasks = await repository.getAllTasks();
      expect(tasks.length, equals(1));
      final loaded = tasks.first;
      expect(loaded.title, equals('Judul Diperbarui'));
      expect(loaded.description, equals('Deskripsi Baru'));
      expect(loaded.categoryId, equals('cat_db'));
      expect(loaded.categoryName, equals('Basis Data Lanjut'));
      expect(loaded.deadline, equals(updatedDeadline));
      expect(loaded.priority, equals(TaskPriority.high));
      expect(loaded.isCompleted, isTrue);
    });

    test('7. Delete task berhasil menghapus task target saja', () async {
      await repository.insertTasksBatch([
        makeTask(id: 'task_keep'),
        makeTask(id: 'task_remove'),
      ]);

      await repository.deleteTask('task_remove');

      final tasks = await repository.getAllTasks();
      expect(tasks.length, equals(1));
      expect(tasks.first.id, equals('task_keep'));
    });

    test('8. Get task count menghasilkan jumlah yang akurat setelah mutasi',
        () async {
      expect(await repository.getTaskCount(), equals(0));

      await repository.insertTask(makeTask(id: 't1'));
      expect(await repository.getTaskCount(), equals(1));

      await repository.insertTasksBatch([
        makeTask(id: 't2'),
        makeTask(id: 't3'),
      ]);
      expect(await repository.getTaskCount(), equals(3));

      await repository.deleteTask('t2');
      expect(await repository.getTaskCount(), equals(2));
    });

    test(
        '9. Semua properti TaskModel tetap terjaga (id, deadline, priority, isCompleted, createdAt)',
        () async {
      final deadline = DateTime(2026, 12, 31, 23, 59, 45);
      final createdAt = DateTime(2026, 12, 1, 7, 15, 30);

      final task = TaskModel(
        id: 'task_exact_props',
        title: 'Uji Integritas Atribut',
        description: 'Memastikan semua field tersimpan presisi di SQLite',
        categoryId: 'cat_rpl',
        categoryName: 'Rekayasa Perangkat Lunak',
        deadline: deadline,
        priority: TaskPriority.medium,
        isCompleted: true,
        createdAt: createdAt,
      );

      await repository.insertTask(task);
      final loaded = (await repository.getAllTasks()).single;

      expect(loaded.id, equals(task.id));
      expect(loaded.title, equals(task.title));
      expect(loaded.description, equals(task.description));
      expect(loaded.categoryId, equals(task.categoryId));
      expect(loaded.categoryName, equals(task.categoryName));
      expect(loaded.deadline, equals(deadline));
      expect(loaded.priority, equals(TaskPriority.medium));
      expect(loaded.isCompleted, isTrue);
      expect(loaded.createdAt, equals(createdAt));
    });

    test('10. Data tidak hilang ketika database ditutup lalu dibuka kembali',
        () async {
      final savedTask = makeTask(
        id: 'task_persist_reopen',
        title: 'Tugas Persisten SQLite',
        deadline: DateTime(2026, 12, 19, 14, 0),
        priority: TaskPriority.low,
        isCompleted: true,
      );

      await repository.insertTask(savedTask);
      await taskDatabase.close();

      // Buka instance baru ke file database yang sama
      final reopenedDatabase = TaskDatabase(
        databaseFactory: databaseFactoryFfi,
        databasePath: dbPath,
      );
      final reopenedRepo = SqliteTaskRepository(taskDatabase: reopenedDatabase);

      try {
        expect(await reopenedRepo.getTaskCount(), equals(1));
        final loadedTasks = await reopenedRepo.getAllTasks();
        expect(loadedTasks.length, equals(1));
        expect(loadedTasks.first.id, equals(savedTask.id));
        expect(loadedTasks.first.title, equals(savedTask.title));
        expect(loadedTasks.first.deadline, equals(savedTask.deadline));
        expect(loadedTasks.first.priority, equals(TaskPriority.low));
        expect(loadedTasks.first.isCompleted, isTrue);
        expect(loadedTasks.first.createdAt, equals(savedTask.createdAt));
      } finally {
        await reopenedDatabase.close();
      }
    });
  });
}
