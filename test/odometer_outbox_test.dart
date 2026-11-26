import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:shererp_flutter/services/odometer_outbox_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  setUp(() async {
    final db = await OdometerOutboxService.openOutboxData base(
      inMemoryDatabasePath,
      factory: databaseFactoryFfiNoIsolate,
    );
    OdometerOutboxService.useDatabase(db);
    await OdometerOutboxService.clearAll();
  });

  test(
    'new readings are queued as create ops tagged with a client_id',
    () async {
      final entry = await OdometerOutboxService.enqueue(
        tripId: 7,
        payload: {'odometer_reading': 1000, 'entry_type': 'Fuel'},
      );

      final rows = await OdometerOutboxService.entriesForTrip(7);
      expect(rows, hasLength(1));
      expect(rows.single.op, OutboxOp.create);
      expect(rows.single.targetId, isNull);
      expect(rows.single.payload['client_id'], entry.clientId);
      expect(rows.single.payload['recorded_at'], isNotNull);
    },
  );

  test(
    'repeated offline edits of one log collapse into a single update',
    () async {
      await OdometerOutboxService.enqueueUpdate(
        tripId: 7,
        logId: 42,
        payload: {'odometer_reading': 1100},
      );
      await OdometerOutboxService.enqueueUpdate(
        tripId: 7,
        logId: 42,
        payload: {'odometer_reading': 1150},
      );

      final rows = await OdometerOutboxService.entriesForTrip(7);
      expect(rows, hasLength(1));
      expect(rows.single.op, OutboxOp.update);
      expect(rows.single.targetId, '42');
      expect(rows.single.payload['odometer_reading'], 1150);
    },
  );

  test('an edit of a log that is mid-upload is queued separately', () async {
    await OdometerOutboxService.enqueueUpdate(
      tripId: 7,
      logId: 42,
      payload: {'odometer_reading': 1100},
    );
    final first = (await OdometerOutboxService.entriesForTrip(7)).single;
    await OdometerOutboxService.markSyncing(first.id);

    await OdometerOutboxService.enqueueUpdate(
      tripId: 7,
      logId: 42,
      payload: {'odometer_reading': 1150},
    );

    final rows = await OdometerOutboxService.entriesForTrip(7);
    expect(rows, hasLength(2));
    expect(rows.last.payload['odometer_reading'], 1150);
  });

  test('deleting a log drops its queued edits and is idempotent', () async {
    await OdometerOutboxService.enqueueUpdate(
      tripId: 7,
      logId: 42,
      payload: {'odometer_reading': 1100},
    );
    await OdometerOutboxService.enqueueDelete(tripId: 7, logId: 42);
    await OdometerOutboxService.enqueueDelete(tripId: 7, logId: 42);

    final rows = await OdometerOutboxService.entriesForTrip(7);
    expect(rows, hasLength(1));
    expect(rows.single.op, OutboxOp.delete);
    expect(rows.single.targetId, '42');
  });

  test('editing a log already queued for deletion is rejected', () async {
    await OdometerOutboxService.enqueueDelete(tripId: 7, logId: 42);

    expect(
      () => OdometerOutboxService.enqueueUpdate(
        tripId: 7,
        logId: 42,
        payload: {'odometer_reading': 1100},
      ),
      throwsStateError,
    );
  });

  test(
    'rows exceeding the retry budget become failed and leave the due list',
    () async {
      final entry = await OdometerOutboxService.enqueue(
        tripId: 7,
        payload: {'odometer_reading': 1000},
      );
      await OdometerOutboxService.markFailed(
        entry.id,
        error: 'boom',
        attempts: OdometerOutboxService.maxAttempts,
      );

      expect(await OdometerOutboxService.dueEntries(), isEmpty);
      final retry = await OdometerOutboxService.dueEntries(includeFailed: true);
      expect(retry.single.status, OutboxStatus.failed);
      expect(retry.single.lastError, 'boom');

      await OdometerOutboxService.markSynced(entry.id, remoteId: '99');
      expect(await OdometerOutboxService.pendingCount(), 0);
    },
  );

  test('upgrading a v1 database keeps queued readings as creates', () async {
    final dir = await Directory.systemTemp.createTemp('outbox_migration');
    addTearDown(() => dir.delete(recursive: true));
    final path = p.join(dir.path, 'v1.db');
    final factory = databaseFactoryFfiNoIsolate;

    // Schema exactly as shipped in app version 1.0.5 (outbox v1).
    final v1 = await factory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE odometer_outbox (
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              client_id TEXT NOT NULL UNIQUE,
              trip_id TEXT NOT NULL,
              payload TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'pending',
              attempts INTEGER NOT NULL DEFAULT 0,
              remote_id TEXT,
              last_error TEXT,
              created_at INTEGER NOT NULL,
              updated_at INTEGER NOT NULL
            )
          ''');
        },
      ),
    );
    await v1.insert('odometer_outbox', {
      'client_id': 'legacy-1',
      'trip_id': '7',
      'payload': '{"odometer_reading":900}',
      'status': 'pending',
      'created_at': 1,
      'updated_at': 1,
    });
    await v1.close();

    final upgraded = await OdometerOutboxService.openOutboxDatabase(
      path,
      factory: factory,
    );
    addTearDown(upgraded.close);
    OdometerOutboxService.useDatabase(upgraded);

    final rows = await OdometerOutboxService.entriesForTrip(7);
    expect(rows.single.clientId, 'legacy-1');
    expect(rows.single.op, OutboxOp.create);
    expect(rows.single.payload['odometer_reading'], 900);
  });
}
