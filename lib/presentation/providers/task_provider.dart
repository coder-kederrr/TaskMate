import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/models/task_model.dart';
import '../../data/models/category_model.dart';
import '../../data/dummy/dummy_data.dart';
import '../../data/repositories/task_repository.dart';
import '../../core/services/notification_service.dart';
import '../../core/utils/date_formatter.dart';

enum TaskStatusFilter { all, pending, completed }

enum PriorityFilter { all, high, medium, low }

enum _PendingMutationType { add, update, delete, toggle }

class _PendingTaskMutation {
  final _PendingMutationType type;
  final TaskModel? task;
  final String? taskId;

  const _PendingTaskMutation.add(TaskModel this.task)
      : type = _PendingMutationType.add,
        taskId = null;

  const _PendingTaskMutation.update(TaskModel this.task)
      : type = _PendingMutationType.update,
        taskId = null;

  const _PendingTaskMutation.delete(String this.taskId)
      : type = _PendingMutationType.delete,
        task = null;

  const _PendingTaskMutation.toggle(String this.taskId)
      : type = _PendingMutationType.toggle,
        task = null;
}

class TaskProvider extends ChangeNotifier {
  static const String _storageKey = 'taskmate_saved_tasks';
  static const String _sqliteMigratedKey = 'taskmate_sqlite_migrated_v1';
  static const String _reminderEnabledKey =
      'taskmate_deadline_reminder_enabled';
  static const String _permissionRequestedKey =
      'taskmate_notification_permission_requested';

  List<TaskModel> _tasks = [];
  List<CategoryModel> _categories = [];

  String _searchQuery = '';
  String? _selectedCategoryId;
  PriorityFilter _selectedPriority = PriorityFilter.all;
  TaskStatusFilter _statusFilter = TaskStatusFilter.all;

  final NotificationService? _notificationService;
  final TaskRepository? _taskRepository;
  final DateTime Function() _nowProvider;

  bool _deadlineReminderEnabled = true;
  bool _hasNotificationPermission = true;
  bool _isUsingSqlite = false;
  bool _isInitializing = true;
  bool _hasLocalChangesDuringInit = false;
  bool _hasLocalReminderPrefChangeDuringInit = false;
  bool _isSaving = false;
  bool _hasPendingSave = false;
  bool _isSavingReminderPref = false;
  bool _hasPendingReminderPrefSave = false;
  final List<_PendingTaskMutation> _pendingInitMutations = [];
  Future<void> _storageQueue = Future<void>.value();
  Future<void>? _activeSaveFuture;
  Future<void> _notificationQueue = Future<void>.value();
  late final Future<void> _initFuture;

  TaskProvider({
    NotificationService? notificationService,
    TaskRepository? taskRepository,
    DateTime Function()? nowProvider,
  })  : _notificationService = notificationService,
        _taskRepository = taskRepository,
        _nowProvider = nowProvider ?? DateTime.now {
    _tasks = List.from(DummyData.getTasks());
    _categories = List.from(DummyData.categories);
    _initFuture = _initPreferences();
  }

  /// Future inisialisasi penyimpanan & sinkronisasi awal (untuk pengujian).
  @visibleForTesting
  Future<void> get initializationDone => _initFuture;

  /// Future antrean operasi penyimpanan yang sedang berjalan (untuk pengujian).
  @visibleForTesting
  Future<void> get pendingStorageSync async {
    await _storageQueue;
    while (_activeSaveFuture != null) {
      await _activeSaveFuture;
    }
  }

  /// Future antrean sinkronisasi notifikasi yang sedang berjalan (untuk pengujian).
  @visibleForTesting
  Future<void> get pendingNotificationSync => _notificationQueue;

  bool get deadlineReminderEnabled => _deadlineReminderEnabled;
  bool get hasNotificationPermission => _hasNotificationPermission;
  bool get isUsingSqlite => _isUsingSqlite;

  /// Menghitung waktu pengingat berdasarkan aturan deadline:
  /// - Tugas selesai: tidak dijadwalkan (`null`).
  /// - Sisa deadline <= 1 jam atau sudah lewat: tidak dijadwalkan (`null`).
  /// - Sisa deadline > 24 jam: 24 jam sebelum deadline.
  /// - Sisa deadline > 1 jam s/d <= 24 jam: 1 jam sebelum deadline.
  static DateTime? calculateReminderTime(
    TaskModel task, {
    DateTime? now,
  }) {
    if (task.isCompleted) {
      return null;
    }

    final currentTime = now ?? DateTime.now();
    final remaining = task.deadline.difference(currentTime);

    if (remaining <= const Duration(hours: 1)) {
      return null;
    }

    if (remaining > const Duration(hours: 24)) {
      return task.deadline.subtract(const Duration(hours: 24));
    }

    return task.deadline.subtract(const Duration(hours: 1));
  }

  void _enqueueStorageWork(Future<void> Function() action) {
    if (_taskRepository == null) return;

    _storageQueue = _storageQueue.then((_) async {
      if (!_isUsingSqlite) {
        await _saveTasks();
        return;
      }

      try {
        await action();
      } catch (e, stackTrace) {
        debugPrint(
          '[TaskProvider] Gagal memproses operasi SQLite, beralih ke '
          'fallback SharedPreferences: $e\n$stackTrace',
        );
        if (_isUsingSqlite) {
          _isUsingSqlite = false;
          notifyListeners();
        }
        await _saveTasks();
      }
    });
  }

  void _enqueueNotificationWork(Future<void> Function() action) {
    if (_notificationService == null) return;

    _notificationQueue = _notificationQueue.then((_) async {
      try {
        await action();
      } catch (e, stackTrace) {
        debugPrint(
          '[TaskProvider] Gagal memproses sinkronisasi notifikasi: '
          '$e\n$stackTrace',
        );
      }
    });
  }

  Future<void> _syncTaskNotification(
    TaskModel task, {
    bool cancelPreviousFirst = false,
  }) async {
    final service = _notificationService;
    if (service == null) return;

    if (!_deadlineReminderEnabled) {
      await service.cancelTaskNotification(task.id);
      return;
    }

    final now = _nowProvider();
    final reminderTime = calculateReminderTime(task, now: now);

    if (reminderTime == null) {
      await service.cancelTaskNotification(task.id);
      return;
    }

    if (cancelPreviousFirst) {
      await service.cancelTaskNotification(task.id);
    }

    final remaining = task.deadline.difference(now);
    final isOneDayBefore = remaining > const Duration(hours: 24);
    final title = isOneDayBefore
        ? 'Pengingat Deadline Besok: ${task.title}'
        : 'Deadline 1 Jam Lagi: ${task.title}';
    final body =
        '${task.categoryName} • Tenggat ${DateFormatter.formatDateTime(task.deadline)}';

    await service.scheduleTaskNotification(
      taskId: task.id,
      title: title,
      body: body,
      scheduledAt: reminderTime,
      payload: task.id,
    );
  }

  Future<void> _cancelAllRemindersQueued() async {
    final service = _notificationService;
    if (service == null) return;

    _enqueueNotificationWork(() => service.cancelAllNotifications());
    await _notificationQueue;
  }

  /// Menyelaraskan ulang seluruh jadwal notifikasi berdasarkan daftar tugas saat ini.
  Future<void> syncAllReminders() async {
    final service = _notificationService;
    if (service == null) return;

    final snapshot = List<TaskModel>.from(_tasks);
    final reminderEnabledSnapshot = _deadlineReminderEnabled;
    _enqueueNotificationWork(() async {
      await service.cancelAllNotifications();
      if (!reminderEnabledSnapshot) return;
      for (final task in snapshot) {
        await _syncTaskNotification(task);
      }
    });
    await _notificationQueue;
  }

  // Inisialisasi data dan preferensi dari SQLite/SharedPreferences
  Future<void> _initPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedReminderPref = prefs.getBool(_reminderEnabledKey);
      final hasRequestedPermission =
          prefs.getBool(_permissionRequestedKey) ?? false;

      if (!_hasLocalReminderPrefChangeDuringInit) {
        _deadlineReminderEnabled = savedReminderPref ?? true;
      } else {
        await _saveReminderPreference();
      }

      final repository = _taskRepository;
      if (repository != null) {
        await _initWithSqliteRepository(
          repository: repository,
          prefs: prefs,
          hasRequestedPermission: hasRequestedPermission,
        );
        return;
      }

      final jsonString = prefs.getString(_storageKey);

      // Jika ada perubahan lokal saat pembacaan SharedPreferences berlangsung,
      // jangan timpa data di memori dengan data lama dari SharedPreferences.
      if (_hasLocalChangesDuringInit) {
        _isInitializing = false;
        await _saveTasks();
        notifyListeners();
        await _syncRemindersOnStartup(
          prefs: prefs,
          hasRequestedPermission: hasRequestedPermission,
        );
        return;
      }

      if (jsonString != null && jsonString.trim().isNotEmpty) {
        final List<dynamic> decodedList =
            jsonDecode(jsonString) as List<dynamic>;
        final loadedTasks = decodedList.map((item) {
          return TaskModel.fromMap(Map<String, dynamic>.from(item as Map));
        }).toList();

        // Validasi kembali sebelum menimpa data di memori
        if (_hasLocalChangesDuringInit) {
          _isInitializing = false;
          await _saveTasks();
          notifyListeners();
          await _syncRemindersOnStartup(
            prefs: prefs,
            hasRequestedPermission: hasRequestedPermission,
          );
          return;
        }

        _tasks = loadedTasks;
        _isInitializing = false;
        notifyListeners();
      } else {
        // Belum ada data tersimpan, gunakan DummyData dan simpan via antrean _saveTasks()
        _tasks = List.from(DummyData.getTasks());
        _isInitializing = false;
        await _saveTasks();
        notifyListeners();
      }

      await _syncRemindersOnStartup(
        prefs: prefs,
        hasRequestedPermission: hasRequestedPermission,
      );
    } catch (e) {
      debugPrint('Gagal memuat tugas dari SharedPreferences: $e');
      _isInitializing = false;
      // Tangani kesalahan dengan aman
      if (!_hasLocalChangesDuringInit) {
        _tasks = List.from(DummyData.getTasks());
        notifyListeners();
      }
    }
  }

  List<TaskModel>? _decodeTasksFromPrefs(SharedPreferences prefs) {
    final rawJson = prefs.getString(_storageKey);
    if (rawJson == null || rawJson.trim().isEmpty) {
      return null;
    }

    try {
      final List<dynamic> decodedList = jsonDecode(rawJson) as List<dynamic>;
      return decodedList.map((item) {
        return TaskModel.fromMap(Map<String, dynamic>.from(item as Map));
      }).toList();
    } catch (e) {
      debugPrint(
          '[TaskProvider] JSON tugas lama rusak saat migrasi SQLite: $e');
      return null;
    }
  }

  Future<void> _initWithSqliteRepository({
    required TaskRepository repository,
    required SharedPreferences prefs,
    required bool hasRequestedPermission,
  }) async {
    List<TaskModel> loadedTasks = [];
    final isMigrated = prefs.getBool(_sqliteMigratedKey) ?? false;
    final legacyRawJson = prefs.getString(_storageKey);
    final hasLegacyBackup =
        legacyRawJson != null && legacyRawJson.trim().isNotEmpty;

    if (isMigrated) {
      try {
        loadedTasks = await repository.getAllTasks();
        _isUsingSqlite = true;
      } catch (e, stackTrace) {
        _isUsingSqlite = false;
        debugPrint(
          '[TaskProvider] Gagal membaca tugas dari SQLite, gunakan fallback '
          'SharedPreferences: $e\n$stackTrace',
        );
        loadedTasks = _decodeTasksFromPrefs(prefs) ??
            List<TaskModel>.from(DummyData.getTasks());
      }
    } else {
      final legacyTasks = _decodeTasksFromPrefs(prefs);

      try {
        final existingCount = await repository.getTaskCount();
        if (existingCount > 0) {
          // Database sudah berisi data (misal app sempat tertutup sebelum marker tersimpan).
          // Jangan menimpa data database dengan JSON lama.
          loadedTasks = await repository.getAllTasks();
          await prefs.setBool(_sqliteMigratedKey, true);
          _isUsingSqlite = true;
        } else {
          final initialTasks =
              legacyTasks ?? List<TaskModel>.from(DummyData.getTasks());

          await repository.insertTasksBatch(
            initialTasks,
            ignoreConflicts: true,
          );
          await prefs.setBool(_sqliteMigratedKey, true);
          loadedTasks = await repository.getAllTasks();
          _isUsingSqlite = true;
        }
      } catch (e, stackTrace) {
        _isUsingSqlite = false;
        // Kegagalan penulisan/pembacaan DB: JANGAN tandai migrasi sebagai sukses.
        debugPrint(
          '[TaskProvider] Migrasi SQLite gagal, gunakan fallback SharedPreferences: '
          '$e\n$stackTrace',
        );
        loadedTasks = legacyTasks != null
            ? List<TaskModel>.from(legacyTasks)
            : List<TaskModel>.from(DummyData.getTasks());
      }
    }

    // Terapkan mutasi yang terjadi selama inisialisasi di atas data final
    // sehingga data lama tidak tertimpa dan mutasi baru tersimpan sesuai mode aktif.
    final hadPendingMutations = _pendingInitMutations.isNotEmpty;
    if (hadPendingMutations) {
      final mutations = List<_PendingTaskMutation>.from(_pendingInitMutations);
      _pendingInitMutations.clear();

      for (final mutation in mutations) {
        switch (mutation.type) {
          case _PendingMutationType.add:
            final task = mutation.task!;
            loadedTasks.removeWhere((t) => t.id == task.id);
            loadedTasks.insert(0, task);
            if (_isUsingSqlite) {
              _enqueueStorageWork(() => repository.insertTask(task));
            }
            break;
          case _PendingMutationType.update:
            final updatedTask = mutation.task!;
            final idx = loadedTasks.indexWhere((t) => t.id == updatedTask.id);
            if (idx != -1) {
              loadedTasks[idx] = updatedTask;
              if (_isUsingSqlite) {
                _enqueueStorageWork(() => repository.updateTask(updatedTask));
              }
            }
            break;
          case _PendingMutationType.delete:
            final taskId = mutation.taskId!;
            loadedTasks.removeWhere((t) => t.id == taskId);
            if (_isUsingSqlite) {
              _enqueueStorageWork(() => repository.deleteTask(taskId));
            }
            break;
          case _PendingMutationType.toggle:
            final taskId = mutation.taskId!;
            final idx = loadedTasks.indexWhere((t) => t.id == taskId);
            if (idx != -1) {
              final toggled = loadedTasks[idx].copyWith(
                isCompleted: !loadedTasks[idx].isCompleted,
              );
              loadedTasks[idx] = toggled;
              if (_isUsingSqlite) {
                _enqueueStorageWork(() => repository.updateTask(toggled));
              }
            }
            break;
        }
      }
    }

    loadedTasks.sort((a, b) => a.deadline.compareTo(b.deadline));
    _tasks = loadedTasks;
    _isInitializing = false;
    notifyListeners();

    if (_isUsingSqlite) {
      await _storageQueue;
    } else if (hadPendingMutations || !hasLegacyBackup) {
      await _saveTasks();
    }

    await _syncRemindersOnStartup(
      prefs: prefs,
      hasRequestedPermission: hasRequestedPermission,
    );
  }

  Future<void> _syncRemindersOnStartup({
    required SharedPreferences prefs,
    required bool hasRequestedPermission,
  }) async {
    final service = _notificationService;
    if (service == null) return;

    if (!_deadlineReminderEnabled) {
      await _cancelAllRemindersQueued();
      return;
    }

    var notificationsAllowed = false;
    try {
      final alreadyEnabled = await service.areNotificationsEnabled();
      if (alreadyEnabled) {
        notificationsAllowed = true;
      } else if (!hasRequestedPermission) {
        notificationsAllowed = await service.requestPermissions();
        await prefs.setBool(_permissionRequestedKey, true);
      }
    } catch (e, stackTrace) {
      debugPrint(
        '[TaskProvider] Gagal memeriksa izin notifikasi saat startup: '
        '$e\n$stackTrace',
      );
      notificationsAllowed = false;
    }

    _hasNotificationPermission = notificationsAllowed;

    if (!notificationsAllowed) {
      if (_deadlineReminderEnabled) {
        _deadlineReminderEnabled = false;
        await _saveReminderPreference();
        notifyListeners();
      }
      await _cancelAllRemindersQueued();
      return;
    }

    await syncAllReminders();
  }

  Future<void> _saveReminderPreference() async {
    if (_isSavingReminderPref) {
      _hasPendingReminderPrefSave = true;
      return;
    }

    _isSavingReminderPref = true;
    try {
      do {
        _hasPendingReminderPrefSave = false;
        final snapshot = _deadlineReminderEnabled;
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool(_reminderEnabledKey, snapshot);
        } catch (e) {
          debugPrint(
            '[TaskProvider] Gagal menyimpan preferensi pengingat: $e',
          );
        }
      } while (_hasPendingReminderPrefSave);
    } finally {
      _isSavingReminderPref = false;
    }
  }

  /// Mengubah status aktif/nonaktif pengingat deadline dan menyimpannya ke SharedPreferences.
  ///
  /// Mengembalikan status akhir pengingat (`true` jika aktif dan diizinkan).
  Future<bool> setDeadlineReminderEnabled(bool enabled) async {
    if (_isInitializing) {
      _hasLocalReminderPrefChangeDuringInit = true;
    }

    if (!enabled) {
      _deadlineReminderEnabled = false;
      notifyListeners();
      await _saveReminderPreference();
      await _cancelAllRemindersQueued();
      return false;
    }

    final service = _notificationService;
    if (service != null) {
      var allowed = false;
      try {
        allowed = await service.areNotificationsEnabled();
        if (!allowed) {
          allowed = await service.requestPermissions();
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool(_permissionRequestedKey, true);
          } catch (e) {
            debugPrint(
              '[TaskProvider] Gagal menyimpan status permintaan izin: $e',
            );
          }
        }
      } catch (e, stackTrace) {
        debugPrint(
          '[TaskProvider] Gagal meminta izin notifikasi: $e\n$stackTrace',
        );
        allowed = false;
      }

      _hasNotificationPermission = allowed;
      if (!allowed) {
        _deadlineReminderEnabled = false;
        notifyListeners();
        await _saveReminderPreference();
        await _cancelAllRemindersQueued();
        return false;
      }
    }

    _deadlineReminderEnabled = true;
    notifyListeners();
    await _saveReminderPreference();
    await syncAllReminders();
    return true;
  }

  // Notifikasi perubahan lokal dan picu penyimpanan aman (mode fallback SharedPreferences)
  void _onTasksChanged({bool persistViaLegacyStorage = true}) {
    if (_isInitializing) {
      _hasLocalChangesDuringInit = true;
    }
    notifyListeners();
    if (persistViaLegacyStorage &&
        (_taskRepository == null || !_isUsingSqlite)) {
      _saveTasks();
    }
  }

  void _persistMutation({
    required _PendingTaskMutation pendingMutation,
    required Future<void> Function(TaskRepository repository) sqliteAction,
  }) {
    final repository = _taskRepository;
    if (repository != null && (_isInitializing || _isUsingSqlite)) {
      if (_isInitializing) {
        _pendingInitMutations.add(pendingMutation);
      } else {
        _enqueueStorageWork(() => sqliteAction(repository));
      }
      _onTasksChanged(persistViaLegacyStorage: false);
    } else {
      _onTasksChanged();
    }
  }

  // Mekanisme antrean penyimpanan untuk menghindari race condition
  Future<void> _saveTasks() {
    if (_isSaving) {
      _hasPendingSave = true;
      return _activeSaveFuture ?? Future<void>.value();
    }

    _isSaving = true;
    final future = () async {
      try {
        do {
          _hasPendingSave = false;
          await _performSave();
        } while (_hasPendingSave);
      } finally {
        _isSaving = false;
        _activeSaveFuture = null;
      }
    }();
    _activeSaveFuture = future;
    return future;
  }

  Future<void> _performSave() async {
    try {
      final snapshot = List<TaskModel>.from(_tasks);
      final encoded = jsonEncode(snapshot.map((t) => t.toMap()).toList());
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_storageKey, encoded);
    } catch (e) {
      debugPrint('Gagal menyimpan tugas ke SharedPreferences: $e');
    }
  }

  // Getters
  List<TaskModel> get allTasks => List.unmodifiable(_tasks);
  List<CategoryModel> get categories => List.unmodifiable(_categories);
  String get searchQuery => _searchQuery;
  String? get selectedCategoryId => _selectedCategoryId;
  PriorityFilter get selectedPriority => _selectedPriority;
  TaskStatusFilter get statusFilter => _statusFilter;

  List<TaskModel> get filteredTasks {
    return _tasks.where((task) {
      // Search filter (judul, deskripsi, mata kuliah / kategori)
      final trimmedQuery = _searchQuery.trim().toLowerCase();
      if (trimmedQuery.isNotEmpty) {
        final matchesTitle = task.title.toLowerCase().contains(trimmedQuery);
        final matchesDesc =
            task.description.toLowerCase().contains(trimmedQuery);
        final matchesCat =
            task.categoryName.toLowerCase().contains(trimmedQuery);
        if (!matchesTitle && !matchesDesc && !matchesCat) return false;
      }

      // Category filter
      if (_selectedCategoryId != null && _selectedCategoryId != 'all') {
        if (task.categoryId != _selectedCategoryId) return false;
      }

      // Priority filter
      switch (_selectedPriority) {
        case PriorityFilter.high:
          if (task.priority != TaskPriority.high) return false;
          break;
        case PriorityFilter.medium:
          if (task.priority != TaskPriority.medium) return false;
          break;
        case PriorityFilter.low:
          if (task.priority != TaskPriority.low) return false;
          break;
        case PriorityFilter.all:
          break;
      }

      // Status filter
      switch (_statusFilter) {
        case TaskStatusFilter.pending:
          if (task.isCompleted) return false;
          break;
        case TaskStatusFilter.completed:
          if (!task.isCompleted) return false;
          break;
        case TaskStatusFilter.all:
          break;
      }

      return true;
    }).toList()
      ..sort((a, b) => a.deadline.compareTo(b.deadline));
  }

  List<TaskModel> get upcomingTasks {
    final list = _tasks.where((t) => !t.isCompleted).toList();
    list.sort((a, b) => a.deadline.compareTo(b.deadline));
    return list;
  }

  int get totalTasksCount => _tasks.length;
  int get completedTasksCount => _tasks.where((t) => t.isCompleted).length;
  int get pendingTasksCount => _tasks.where((t) => !t.isCompleted).length;
  int get highPriorityCount => _tasks
      .where((t) => !t.isCompleted && t.priority == TaskPriority.high)
      .length;
  int get dueSoonCount => _tasks
      .where((t) => !t.isCompleted && DateFormatter.isDueSoon(t.deadline))
      .length;

  double get completionRate {
    if (_tasks.isEmpty) return 0.0;
    return completedTasksCount / totalTasksCount;
  }

  int getCategoryTaskCount(String categoryId) {
    return _tasks.where((t) => t.categoryId == categoryId).length;
  }

  // Actions
  void toggleTaskStatus(String taskId) {
    final index = _tasks.indexWhere((t) => t.id == taskId);
    if (index != -1) {
      final updatedTask = _tasks[index].copyWith(
        isCompleted: !_tasks[index].isCompleted,
      );
      _tasks[index] = updatedTask;

      _persistMutation(
        pendingMutation: _PendingTaskMutation.toggle(taskId),
        sqliteAction: (repository) => repository.updateTask(updatedTask),
      );

      _enqueueNotificationWork(() => _syncTaskNotification(updatedTask));
    }
  }

  void addTask(TaskModel task) {
    _tasks.insert(0, task);

    _persistMutation(
      pendingMutation: _PendingTaskMutation.add(task),
      sqliteAction: (repository) => repository.insertTask(task),
    );

    _enqueueNotificationWork(() => _syncTaskNotification(task));
  }

  void updateTask(TaskModel updatedTask) {
    final index = _tasks.indexWhere((t) => t.id == updatedTask.id);
    if (index != -1) {
      _tasks[index] = updatedTask;

      _persistMutation(
        pendingMutation: _PendingTaskMutation.update(updatedTask),
        sqliteAction: (repository) => repository.updateTask(updatedTask),
      );

      _enqueueNotificationWork(
        () => _syncTaskNotification(updatedTask, cancelPreviousFirst: true),
      );
    }
  }

  void deleteTask(String taskId) {
    _tasks.removeWhere((t) => t.id == taskId);

    _persistMutation(
      pendingMutation: _PendingTaskMutation.delete(taskId),
      sqliteAction: (repository) => repository.deleteTask(taskId),
    );

    _enqueueNotificationWork(
      () => _notificationService!.cancelTaskNotification(taskId),
    );
  }

  void setSearchQuery(String query) {
    _searchQuery = query;
    notifyListeners();
  }

  void setCategoryFilter(String? categoryId) {
    _selectedCategoryId = categoryId;
    notifyListeners();
  }

  void setPriorityFilter(PriorityFilter priority) {
    _selectedPriority = priority;
    notifyListeners();
  }

  void setStatusFilter(TaskStatusFilter filter) {
    _statusFilter = filter;
    notifyListeners();
  }

  void resetFilters() {
    _searchQuery = '';
    _selectedCategoryId = null;
    _selectedPriority = PriorityFilter.all;
    _statusFilter = TaskStatusFilter.all;
    notifyListeners();
  }
}
