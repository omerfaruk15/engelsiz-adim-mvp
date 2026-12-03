import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Çevrimdışıyken biriken bildirim / teyit işlemi.
class PendingAction {
  PendingAction({
    required this.kind,
    required this.data,
    DateTime? createdAt,
    this.attempts = 0,
  }) : createdAt = createdAt ?? DateTime.now();

  /// 'report' veya 'verify'
  final String kind;
  final Map<String, dynamic> data;
  final DateTime createdAt;
  int attempts;

  Map<String, dynamic> toJson() => {
        'kind': kind,
        'data': data,
        'createdAt': createdAt.toIso8601String(),
        'attempts': attempts,
      };

  factory PendingAction.fromJson(Map<String, dynamic> json) => PendingAction(
        kind: json['kind'] as String,
        data: Map<String, dynamic>.from(json['data'] as Map),
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
        attempts: (json['attempts'] as num?)?.toInt() ?? 0,
      );
}

/// Cihazda kalıcı saklanan basit işlem kuyruğu.
class OfflineQueue {
  static const String _key = 'pending_actions_v1';
  final List<PendingAction> _items = [];

  int get length => _items.length;
  List<PendingAction> get items => List<PendingAction>.of(_items);

  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      _items.clear();
      if (raw == null || raw.isEmpty) return;
      final list = jsonDecode(raw) as List<dynamic>;
      for (final e in list) {
        try {
          _items.add(PendingAction.fromJson(Map<String, dynamic>.from(e as Map)));
        } catch (_) {}
      }
    } catch (_) {}
  }

  Future<void> save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key,
        jsonEncode(_items.map((e) => e.toJson()).toList()),
      );
    } catch (_) {}
  }

  Future<void> add(PendingAction action) async {
    _items.add(action);
    await save();
  }

  Future<void> remove(PendingAction action) async {
    _items.remove(action);
    await save();
  }
}