import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

/// Status of an outbox row's sync attempt.
enum OutboxStatus {
  pending, // not yet sent or eligible for retry
  syncing, // currently being uploaded (process-local)
  synced, // server accepted, kept briefly for UI ack then purged
  failed, // exceeded retry budget; needs manual retry
}

extension OutboxStatusX on OutboxStatus {
  String get value {
    switch (this) {
      case OutboxStatus.pending:
        return 'pending';
      case OutboxStatus.syncing:
        return 'syncing';
      case OutboxStatus.synced:
        return 'synced';
      case OutboxStatus.failed:
        return 'failed';
    }
  }

  static OutboxStatus fromString(String? raw) {
    switch (raw) {
      case 'syncing':
        return OutboxStatus.syncing;
      case 'synced':
        return OutboxStatus.synced;
      case 'failed':
        return OutboxStatus.failed;
      case 'pending':
      default:
        return OutboxStatus.pending;
    }
  }
}

/// What an outbox row does to the server when it syncs.
enum OutboxOp {
  create, // new reading (POST to the trip's odometer-logs)
  update, // edit of an already-synced reading (PUT /odometer-logs/{id})
  delete, // removal of an already-synced reading (DELETE /odometer-logs/{id})
}

extension OutboxOpX on OutboxOp {
  String get value => name;

  static OutboxOp fromString(String? raw) => OutboxOp.values.firstWhere(
    (op) => op.name == raw,
    orElse: () => OutboxOp.create,
  );
}

/// A single odometer change stored in the local outbox awaiting upload.
class OutboxEntry {
  OutboxEntry({
    required this.id,
    required this.clientId,
    required this.tripId,
    required this.payload,
    required this.status,
    required this.attempts,
    required this.createdAt,
    required this.updatedAt,
    this.op = OutboxOp.create,
    this.targetId,
    this.remoteId,
    this.lastError,
  });

  final int id;
  final String clientId;
  final String tripId;
  final Map<String, dynamic> payload;
  final OutboxStatus status;
  final int attempts;
  final DateTime createdAt;
  final DateTime updatedAt;
  final OutboxOp op;

  /// Server id of the log an update/delete applies to. Null for creates.
  final String? targetId;
  final String? remoteId;
  final String? lastError;

  bool get isPending =>
      status == OutboxStatus.pending || status == OutboxStatus.syncing;

  factory OutboxEntry.fromRow(Map<String, dynamic> row) {
    final payloadRaw = row['payload'] as String? ?? '{}';
    Map<String, dynamic> payload;
    try {
      final decoded = jsonDecode(payloadRaw);
      payload = decoded is Map<String, dynamic>
          ? decoded
          : Map<String, dynamic>.from(decoded as Map);
    } catch (_) {
      payload = <String, dynamic>{};
    }
    return OutboxEntry(
      id: row['id'] as int,
      clientId: row['client_id'] as String,
      tripId: row['trip_id'].toString(),
      payload: payload,
      status: OutboxStatusX.fromString(row['status'] as String?),
      op: OutboxOpX.fromString(row['op'] as String?),
      targetId: row['target_id'] as String?,
      attempts: (row['attempts'] as int?) ?? 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (row['created_at'] as int?) ?? 0,
      ),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(
        (row['updated_at'] as int?) ?? 0,
      ),
      remoteId: row['remote_id'] as String?,
      lastError: row['last_error'] as String?,
    );
  }
}

/// Local-first outbox for odometer readings. Reads/writes are guarded by
/// sqflite and survive app restarts. Sync is handled separately by
/// `OdometerSyncService`.
class OdometerOutboxService {
  OdometerOutboxService._();

  static const String _dbName = 'sher_offline.db';
  // v2: adds `op` / `target_id` so edits and deletes can be queued offline.
  static const int _dbVersion = 2;
  static const String _table = 'odometer_outbox';
  static const int maxAttempts = 6;

  static Database? _db;
  static const _uuid = Uuid();

  /// Broadcasts whenever the outbox changes. UI can listen to refresh badges.
  static final StreamController<void> _changes =
      StreamController<void>.broadcast();
  static Stream<void> get changes => _changes.stream;

  static Future<Database> _open() async {
    if (_db != null) return _db!;
    final dir = await getApplicationDocumentsDirectory();
    _db = await openOutboxDatabase(p.join(dir.path, _dbName));
    return _db!;
  }

  /// Opens (creating or migrating) the outbox database at [path]. Exposed so
  /// tests can point the service at an in-memory database via [useDatabase].
  static Future<Database> openOutboxDatabase(
    String path, {
    DatabaseFactory? factory,
  }) {
    final options = OpenDatabaseOptions(
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE $_table (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            client_id TEXT NOT NULL UNIQUE,
            trip_id TEXT NOT NULL,
            payload TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'pending',
            op TEXT NOT NULL DEFAULT 'create',
            target_id TEXT,
            attempts INTEGER NOT NULL DEFAULT 0,
            remote_id TEXT,
            last_error TEXT,
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_${_table}_status ON $_table(status)',
        );
        await db.execute('CREATE INDEX idx_${_table}_trip ON $_table(trip_id)');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          // Existing rows are all new readings, so `create` is correct.
          await db.execute(
            "ALTER TABLE $_table ADD COLUMN op TEXT NOT NULL DEFAULT 'create'",
          );
          await db.execute('ALTER TABLE $_table ADD COLUMN target_id TEXT');
        }
      },
    );
    return (factory ?? databaseFactory).openDatabase(path, options: options);
  }

  /// Replaces the database used by the service. Intended for tests only.
  static void useDatabase(Database db) => _db = db;

  /// Enqueue a new odometer reading for trip [tripId]. The reading is queued
  /// immediately and will be uploaded by [OdometerSyncService] as soon as
  /// connectivity is available. Returns the persisted [OutboxEntry].
  static Future<OutboxEntry> enqueue({
    required dynamic tripId,
    required Map<String, dynamic> payload,
  }) async {
    final db = await _open();
    final clientId = _uuid.v4();
    final now = DateTime.now().millisecondsSinceEpoch;

    // Tag the payload with the device-generated client_id so the server can
    // dedupe on retries.
    final taggedPayload = <String, dynamic>{
      ...payload,
      'client_id': clientId,
      'recorded_at':
          payload['recorded_at'] ?? DateTime.now().toUtc().toIso8601String(),
    };

    final id = await db.insert(_table, {
      'client_id': clientId,
      'trip_id': tripId.toString(),
      'payload': jsonEncode(taggedPayload),
      'status': OutboxStatus.pending.value,
      'op': OutboxOp.create.value,
      'attempts': 0,
      'created_at': now,
      'updated_at': now,
    });

    _notify();

    return OutboxEntry(
      id: id,
      clientId: clientId,
      tripId: tripId.toString(),
      payload: taggedPayload,
      status: OutboxStatus.pending,
      attempts: 0,
      createdAt: DateTime.fromMillisecondsSinceEpoch(now),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(now),
    );
  }

  /// Queue an edit of the already-synced log [logId]. Repeated offline edits
  /// of the same log collapse into one row so only the latest values upload.
  static Future<void> enqueueUpdate({
    required dynamic tripId,
    required dynamic logId,
    required Map<String, dynamic> payload,
  }) async {
    final db = await _open();
    final targetId = logId.toString();
    final now = DateTime.now().millisecondsSinceEpoch;

    final existing = await _changesFor(db, targetId);
    // A row that is mid-upload must not be rewritten: the worker deletes it
    // by id on success, which would silently drop the newer values.
    final reusable = existing
        .where(
          (e) => e.op == OutboxOp.update && e.status != OutboxStatus.syncing,
        )
        .toList();
    if (existing.any((e) => e.op == OutboxOp.delete)) {
      throw StateError('This reading is already queued for deletion.');
    }

    if (reusable.isNotEmpty) {
      final row = reusable.first;
      final oldPhoto = row.payload['photo_path'];
      if (oldPhoto is String && oldPhoto != payload['photo_path']) {
        // Keep the earlier photo when this edit did not attach a new one.
        if (payload['photo_path'] == null) {
          payload = {...payload, 'photo_path': oldPhoto};
        } else {
          await discardPhoto(oldPhoto);
        }
      }
      await db.update(
        _table,
        {
          'payload': jsonEncode(payload),
          'status': OutboxStatus.pending.value,
          'attempts': 0,
          'last_error': null,
          'updated_at': now,
        },
        where: 'id = ?',
        whereArgs: [row.id],
      );
    } else {
      await db.insert(_table, {
        'client_id': _uuid.v4(),
        'trip_id': tripId.toString(),
        'payload': jsonEncode(payload),
        'status': OutboxStatus.pending.value,
        'op': OutboxOp.update.value,
        'target_id': targetId,
        'attempts': 0,
        'created_at': now,
        'updated_at': now,
      });
    }
    _notify();
  }

  /// Queue deletion of the already-synced log [logId]. Any edits still
  /// waiting for that log are dropped, since they would be wasted uploads.
  static Future<void> enqueueDelete({
    required dynamic tripId,
    required dynamic logId,
  }) async {
    final db = await _open();
    final targetId = logId.toString();
    final now = DateTime.now().millisecondsSinceEpoch;

    final existing = await _changesFor(db, targetId);
    for (final e in existing) {
      if (e.op == OutboxOp.update && e.status != OutboxStatus.syncing) {
        await _deleteRow(db, e.id);
      }
    }
    if (!existing.any((e) => e.op == OutboxOp.delete)) {
      await db.insert(_table, {
        'client_id': _uuid.v4(),
        'trip_id': tripId.toString(),
        'payload': '{}',
        'status': OutboxStatus.pending.value,
        'op': OutboxOp.delete.value,
        'target_id': targetId,
        'attempts': 0,
        'created_at': now,
        'updated_at': now,
      });
    }
    _notify();
  }

  static Future<List<OutboxEntry>> _changesFor(
    Database db,
    String targetId,
  ) async {
    final rows = await db.query(
      _table,
      where: 'target_id = ? AND status != ?',
      whereArgs: [targetId, OutboxStatus.synced.value],
      orderBy: 'created_at ASC',
    );
    return rows.map(OutboxEntry.fromRow).toList();
  }

  /// All pending or failed entries for [tripId]. Used to render unsynced
  /// readings alongside server-synced rows.
  static Future<List<OutboxEntry>> entriesForTrip(dynamic tripId) async {
    final db = await _open();
    final rows = await db.query(
      _table,
      where: 'trip_id = ? AND status != ?',
      whereArgs: [tripId.toString(), OutboxStatus.synced.value],
      orderBy: 'created_at ASC',
    );
    return rows.map(OutboxEntry.fromRow).toList();
  }

  /// All pending or failed entries across every trip. Used by the trip
  /// list to surface per-trip unsynced reading counts in one query.
  static Future<List<OutboxEntry>> allPendingEntries() async {
    final db = await _open();
    final rows = await db.query(
      _table,
      where: 'status != ?',
      whereArgs: [OutboxStatus.synced.value],
      orderBy: 'created_at ASC',
    );
    return rows.map(OutboxEntry.fromRow).toList();
  }

  /// Count of rows still waiting (pending/syncing/failed). Used for badges.
  static Future<int> pendingCount() async {
    final db = await _open();
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM $_table WHERE status != ?',
      [OutboxStatus.synced.value],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  /// Rows the sync worker should attempt. Failed rows are skipped unless
  /// [includeFailed] is true (manual retry).
  static Future<List<OutboxEntry>> dueEntries({
    bool includeFailed = false,
    int limit = 50,
  }) async {
    final db = await _open();
    final where = includeFailed ? 'status IN (?, ?, ?)' : 'status IN (?, ?)';
    final args = includeFailed
        ? [
            OutboxStatus.pending.value,
            OutboxStatus.syncing.value,
            OutboxStatus.failed.value,
          ]
        : [OutboxStatus.pending.value, OutboxStatus.syncing.value];
    final rows = await db.query(
      _table,
      where: where,
      whereArgs: args,
      orderBy: 'created_at ASC',
      limit: limit,
    );
    return rows.map(OutboxEntry.fromRow).toList();
  }

  static Future<void> markSyncing(int id) async {
    final db = await _open();
    await db.update(
      _table,
      {
        'status': OutboxStatus.syncing.value,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notify();
  }

  static Future<void> markSynced(int id, {String? remoteId}) async {
    final db = await _open();
    await db.update(
      _table,
      {
        'status': OutboxStatus.synced.value,
        'remote_id': remoteId,
        'last_error': null,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    // Synced rows are not interesting for the queue; purge immediately so the
    // outbox table stays small and the badge counts stay correct.
    await db.delete(_table, where: 'id = ?', whereArgs: [id]);
    _notify();
  }

  static Future<void> markFailed(
    int id, {
    required String error,
    required int attempts,
  }) async {
    final db = await _open();
    final exceeded = attempts >= maxAttempts;
    await db.update(
      _table,
      {
        'status': exceeded
            ? OutboxStatus.failed.value
            : OutboxStatus.pending.value,
        'attempts': attempts,
        'last_error': error,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notify();
  }

  /// Manually reset a failed entry so the sync worker will pick it up again.
  static Future<void> resetFailed(int id) async {
    final db = await _open();
    await db.update(
      _table,
      {
        'status': OutboxStatus.pending.value,
        'attempts': 0,
        'last_error': null,
        'updated_at': DateTime.now().millisecondsSinceEpoch,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _notify();
  }

  static Future<void> delete(int id) async {
    final db = await _open();
    await _deleteRow(db, id);
    _notify();
  }

  static Future<void> _deleteRow(Database db, int id) async {
    // Best-effort: remove any attached photo so we don't leak files.
    final rows = await db.query(
      _table,
      columns: ['payload'],
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      final raw = rows.first['payload'] as String? ?? '{}';
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map && decoded['photo_path'] is String) {
          await discardPhoto(decoded['photo_path'] as String);
        }
      } catch (_) {}
    }
    await db.delete(_table, where: 'id = ?', whereArgs: [id]);
  }

  /// Used by tests; wipes the entire outbox.
  static Future<void> clearAll() async {
    final db = await _open();
    await db.delete(_table);
    _notify();
  }

  // ─── Photo attachments ───────────────────────────────────────────────────
  //
  // Photos of the odometer reading are stored in a dedicated subdirectory
  // under the app's documents folder (which survives cache eviction and app
  // upgrades). Each outbox row references the absolute path via its
  // `photo_path` payload key. After successful upload the file is removed.

  static const String _photoDir = 'odometer_photos';

  static Future<Directory> _ensurePhotoDir() async {
    final docs = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docs.path, _photoDir));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Copies [sourcePath] (typically returned by `ImagePicker`) into the
  /// persistent photo directory and returns the new absolute path. Safe to
  /// call from the entry editor; the file is preserved even if the original
  /// cache file is evicted before the outbox row is uploaded.
  static Future<String> savePhoto(String sourcePath) async {
    final dir = await _ensurePhotoDir();
    final ext = p.extension(sourcePath).isEmpty
        ? '.jpg'
        : p.extension(sourcePath);
    final target = p.join(dir.path, '${_uuid.v4()}$ext');
    await File(sourcePath).copy(target);
    return target;
  }

  /// Removes a previously-saved photo (e.g. when the driver discards an
  /// in-progress entry).
  static Future<void> discardPhoto(String? path) async {
    if (path == null || path.isEmpty) return;
    try {
      final file = File(path);
      if (await file.exists()) await file.delete();
    } catch (_) {
      // Best-effort cleanup only; do not surface errors.
    }
  }

  static void _notify() {
    if (!_changes.isClosed) _changes.add(null);
  }
}
