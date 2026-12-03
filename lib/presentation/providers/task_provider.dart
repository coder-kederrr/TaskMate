import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../data/models/task_model.dart';
import '../../data/models/category_model.dart';
import '../../data/dummy/dummy_data.dart';
import '../../core/services/notification_service.dart';
import '../../core/utils/date_formatter.dart';

enum TaskStatusFilter { all, pending, completed }

enum PriorityFilter { all, high, medium, low }

class TaskProvider extends ChangeNotifier {
  static const String _storageKey = 'taskmate_saved_tasks';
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
  final DateTime Function() _nowProvider;

  bool _deadlineReminderEnabled = true;
  bool _hasNotificationPermission = true;
  bool _isInitializing = true;
  bool _hasLocalChangesDuringInit = false;
  bool _hasLocalReminderPrefChangeDuringInit = false;
  bool _isSaving = false;
  bool _hasPendingSave = false;
  bool _isSavingReminderPref = false;
  bool _hasPendingReminderPrefSave = false;
  Future<void> _notificationQueue = Future<void>.value();
  late final Future<void> _initFuture;

  TaskProvider({
    NotificationService? notificationService,
    DateTime Function()? nowProvider,
  })  : _notificationService = notificationService,
        _nowProvider = nowProvider ?? DateTime.now {
    _tasks = List.from(DummyData.getTasks());
    _categories = List.from(DummyData.categories);
    _initFuture = _initPreferences();
  }

  /// Future inisialisasi SharedPreferences & sinkronisasi awal (untuk pengujian).
  @visibleForTesting
  Future<void> get initializationDone => _initFuture;

  /// Future antrean sinkronisasi notifikasi yang sedang berjalan (untuk pengujian).
  @visibleForTesting
  Future<void> get pendingNotificationSync => _notificationQueue;

  bool get deadlineReminderEnabled => _deadlineReminderEnabled;
  bool get hasNotificationPermission => _hasNotificationPermission;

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

  // Inisialisasi data dan preferensi dari SharedPreferences
  Future<void> _initPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final jsonString = prefs.getString(_storageKey);
      final savedReminderPref = prefs.getBool(_reminderEnabledKey);
      final hasRequestedPermission =
          prefs.getBool(_permissionRequestedKey) ?? false;

      if (!_hasLocalReminderPrefChangeDuringInit) {
        _deadlineReminderEnabled = savedReminderPref ?? true;
      } else {
        await _saveReminderPreference();
      }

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

  // Notifikasi perubahan lokal dan picu penyimpanan aman
  void _onTasksChanged() {
    if (_isInitializing) {
      _hasLocalChangesDuringInit = true;
    }
    notifyListeners();
    _saveTasks();
  }

  // Mekanisme antrean penyimpanan untuk menghindari race condition
  Future<void> _saveTasks() async {
    if (_isSaving) {
      _hasPendingSave = true;
      return;
    }

    _isSaving = true;
    try {
      do {
        _hasPendingSave = false;
        await _performSave();
      } while (_hasPendingSave);
    } finally {
      _isSaving = false;
    }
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
      _onTasksChanged();
      _enqueueNotificationWork(() => _syncTaskNotification(updatedTask));
    }
  }

  void addTask(TaskModel task) {
    _tasks.insert(0, task);
    _onTasksChanged();
    _enqueueNotificationWork(() => _syncTaskNotification(task));
  }

  void updateTask(TaskModel updatedTask) {
    final index = _tasks.indexWhere((t) => t.id == updatedTask.id);
    if (index != -1) {
      _tasks[index] = updatedTask;
      _onTasksChanged();
      _enqueueNotificationWork(
        () => _syncTaskNotification(updatedTask, cancelPreviousFirst: true),
      );
    }
  }

  void deleteTask(String taskId) {
    _tasks.removeWhere((t) => t.id == taskId);
    _onTasksChanged();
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
