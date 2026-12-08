import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

/// Pengelola koneksi SQLite untuk database lokal TaskMate.
class TaskDatabase {
  static const String databaseName = 'taskmate.db';
  static const int databaseVersion = 1;
  static const String tasksTable = 'tasks';
  static const String deadlineIndexName = 'idx_tasks_deadline';

  final DatabaseFactory? _databaseFactory;
  final String? _customDatabasePath;

  Database? _database;
  Future<Database>? _openingFuture;

  TaskDatabase({
    DatabaseFactory? databaseFactory,
    String? databasePath,
  })  : _databaseFactory = databaseFactory,
        _customDatabasePath = databasePath;

  /// Mengembalikan instance [Database] yang sudah terbuka atau membukanya sekali.
  Future<Database> get database async {
    final current = _database;
    if (current != null && current.isOpen) {
      return current;
    }

    final pendingOpen = _openingFuture;
    if (pendingOpen != null) {
      return pendingOpen;
    }

    _openingFuture = _openDatabase();
    try {
      final db = await _openingFuture!;
      _database = db;
      return db;
    } finally {
      _openingFuture = null;
    }
  }

  Future<Database> _openDatabase() async {
    final factory = _databaseFactory ?? databaseFactory;
    final dbPath = _customDatabasePath ??
        join(await factory.getDatabasesPath(), databaseName);

    return factory.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: databaseVersion,
        onCreate: _onCreate,
      ),
    );
  }

  Future<void> _onCreate(Database db, int version) async {
    await db.execute('''
      CREATE TABLE $tasksTable (
        id TEXT PRIMARY KEY,
        title TEXT NOT NULL,
        description TEXT NOT NULL,
        categoryId TEXT NOT NULL,
        categoryName TEXT NOT NULL,
        deadline TEXT NOT NULL,
        priority TEXT NOT NULL,
        isCompleted INTEGER NOT NULL DEFAULT 0,
        createdAt TEXT NOT NULL
      )
    ''');

    await db.execute('''
      CREATE INDEX $deadlineIndexName ON $tasksTable (deadline)
    ''');
  }

  /// Menutup koneksi database jika sedang terbuka.
  Future<void> close() async {
    final pendingOpen = _openingFuture;
    if (pendingOpen != null) {
      try {
        final db = await pendingOpen;
        if (db.isOpen) {
          await db.close();
        }
      } catch (_) {}
      _database = null;
      return;
    }

    final current = _database;
    _database = null;
    if (current != null && current.isOpen) {
      await current.close();
    }
  }
}
