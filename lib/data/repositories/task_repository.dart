import 'package:sqflite/sqflite.dart';

import '../datasources/task_database.dart';
import '../models/task_model.dart';

/// Abstraksi akses penyimpanan data tugas agar tidak bergantung langsung
/// pada implementasi database konkret.
abstract class TaskRepository {
  Future<List<TaskModel>> getAllTasks();
  Future<void> insertTask(TaskModel task);
  Future<void> insertTasksBatch(
    List<TaskModel> tasks, {
    bool ignoreConflicts = false,
  });
  Future<void> updateTask(TaskModel task);
  Future<void> deleteTask(String taskId);
  Future<int> getTaskCount();
}

/// Implementasi [TaskRepository] menggunakan SQLite melalui [TaskDatabase].
class SqliteTaskRepository implements TaskRepository {
  final TaskDatabase _taskDatabase;

  SqliteTaskRepository({TaskDatabase? taskDatabase})
      : _taskDatabase = taskDatabase ?? TaskDatabase();

  @override
  Future<List<TaskModel>> getAllTasks() async {
    final db = await _taskDatabase.database;
    final rows = await db.query(
      TaskDatabase.tasksTable,
      orderBy: 'deadline ASC',
    );
    return rows
        .map((row) => TaskModel.fromMap(Map<String, dynamic>.from(row)))
        .toList();
  }

  @override
  Future<void> insertTask(TaskModel task) async {
    final db = await _taskDatabase.database;
    await db.insert(
      TaskDatabase.tasksTable,
      task.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> insertTasksBatch(
    List<TaskModel> tasks, {
    bool ignoreConflicts = false,
  }) async {
    if (tasks.isEmpty) return;

    final db = await _taskDatabase.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final task in tasks) {
        batch.insert(
          TaskDatabase.tasksTable,
          task.toMap(),
          conflictAlgorithm: ignoreConflicts
              ? ConflictAlgorithm.ignore
              : ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  @override
  Future<void> updateTask(TaskModel task) async {
    final db = await _taskDatabase.database;
    await db.update(
      TaskDatabase.tasksTable,
      task.toMap(),
      where: 'id = ?',
      whereArgs: [task.id],
    );
  }

  @override
  Future<void> deleteTask(String taskId) async {
    final db = await _taskDatabase.database;
    await db.delete(
      TaskDatabase.tasksTable,
      where: 'id = ?',
      whereArgs: [taskId],
    );
  }

  @override
  Future<int> getTaskCount() async {
    final db = await _taskDatabase.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) FROM ${TaskDatabase.tasksTable}',
    );
    return Sqflite.firstIntValue(result) ?? 0;
  }
}
