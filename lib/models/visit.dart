/// What happened at the shop. Stored by [name], so never rename a value.
enum Outcome {
  orderPlaced('Order placed'),
  followUp('Follow-up needed'),
  notInterested('Not interested'),
  shopClosed('Shop closed');

  const Outcome(this.label);
  final String label;

  /// Throws [FormatException] for a value this version does not know.
  static Outcome fromName(String name) => Outcome.values.firstWhere(
        (o) => o.name == name,
        orElse: () => throw FormatException('Unknown outcome "$name"'),
      );
}

/// Where a visit is in its journey to the server.
///
/// pending -> syncing -> synced
///               \-> failed -> (after backoff) syncing -> ...
enum SyncStatus {
  pending,
  syncing,
  synced,
  failed;

  /// Throws [FormatException] for a value this version does not know.
  static SyncStatus fromName(String name) => SyncStatus.values.firstWhere(
        (s) => s.name == name,
        orElse: () => throw FormatException('Unknown sync status "$name"'),
      );
}

/// A single shop visit. Immutable; use [copyWith] to change it.
///
/// [id] is generated on the device and doubles as the idempotency key, so a
/// retried upload can never create a duplicate on the server.
class Visit {
  const Visit({
    required this.id,
    required this.shopName,
    required this.outcome,
    required this.note,
    required this.createdAt,
    this.syncStatus = SyncStatus.pending,
    this.attempts = 0,
    this.lastError,
    this.nextAttemptAt,
    this.syncedAt,
  });

  final String id;
  final String shopName;
  final Outcome outcome;
  final String note;
  final DateTime createdAt;
  final SyncStatus syncStatus;
  final int attempts;
  final String? lastError;
  final DateTime? nextAttemptAt;
  final DateTime? syncedAt;

  Visit copyWith({
    SyncStatus? syncStatus,
    int? attempts,
    String? lastError,
    DateTime? nextAttemptAt,
    DateTime? syncedAt,
    bool clearError = false,
    bool clearNextAttempt = false,
  }) {
    return Visit(
      id: id,
      shopName: shopName,
      outcome: outcome,
      note: note,
      createdAt: createdAt,
      syncStatus: syncStatus ?? this.syncStatus,
      attempts: attempts ?? this.attempts,
      lastError: clearError ? null : (lastError ?? this.lastError),
      nextAttemptAt:
          clearNextAttempt ? null : (nextAttemptAt ?? this.nextAttemptAt),
      syncedAt: syncedAt ?? this.syncedAt,
    );
  }

  /// The payload sent to the server: business fields only, no sync state.
  Map<String, Object?> toApiJson() => {
        'id': id,
        'shopName': shopName,
        'outcome': outcome.name,
        'note': note,
        'createdAt': createdAt.toUtc().toIso8601String(),
      };

  Map<String, Object?> toRow() => {
        'id': id,
        'shop_name': shopName,
        'outcome': outcome.name,
        'note': note,
        'created_at': createdAt.millisecondsSinceEpoch,
        'sync_status': syncStatus.name,
        'attempts': attempts,
        'last_error': lastError,
        'next_attempt_at': nextAttemptAt?.millisecondsSinceEpoch,
        'synced_at': syncedAt?.millisecondsSinceEpoch,
      };

  /// Reads a database row. Throws [FormatException] if the row is damaged
  /// (missing column, wrong type, unknown value), so the caller can skip that
  /// one row instead of failing the whole list.
  factory Visit.fromRow(Map<String, Object?> row) {
    T req<T>(String key) {
      final v = row[key];
      if (v is T) return v;
      throw FormatException('Column "$key" is missing or has the wrong type');
    }

    DateTime? ts(Object? v) {
      if (v == null) return null;
      if (v is int) return DateTime.fromMillisecondsSinceEpoch(v);
      throw const FormatException('Bad timestamp');
    }

    return Visit(
      id: req<String>('id'),
      shopName: req<String>('shop_name'),
      outcome: Outcome.fromName(req<String>('outcome')),
      note: (row['note'] as String?) ?? '',
      createdAt: ts(req<int>('created_at'))!,
      syncStatus: SyncStatus.fromName(req<String>('sync_status')),
      attempts: (row['attempts'] as int?) ?? 0,
      lastError: row['last_error'] as String?,
      nextAttemptAt: ts(row['next_attempt_at']),
      syncedAt: ts(row['synced_at']),
    );
  }
}
