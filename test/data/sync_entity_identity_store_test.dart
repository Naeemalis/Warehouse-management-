import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:naeemsoft_wms/data/sync_entity_identity_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  const store = SyncEntityIdentityStore();

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  setUp(() async {
    database = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE sync_entity_identity (
              entity_type TEXT NOT NULL,
              origin_device_id TEXT NOT NULL,
              local_id TEXT NOT NULL,
              sync_uid TEXT NOT NULL UNIQUE,
              central_id TEXT,
              created_at TEXT NOT NULL,
              PRIMARY KEY (entity_type, origin_device_id, local_id)
            )
          ''');
        },
      ),
    );
  });

  tearDown(() async => database.close());

  test('creates one stable identity and returns it on retry', () async {
    late String first;
    await database.transaction((txn) async {
      first = await store.ensureLocalIdentity(
        transaction: txn,
        entityType: 'document',
        originDeviceId: 'device-A-identity-0001',
        localId: '17',
      );
    });
    final second = await database.transaction((txn) => store.ensureLocalIdentity(
      transaction: txn,
      entityType: 'document',
      originDeviceId: 'device-A-identity-0001',
      localId: '17',
    ));

    expect(first, matches(RegExp(r'^[a-f0-9]{32}$')));
    expect(second, first);
    expect(await database.rawQuery('SELECT * FROM sync_entity_identity'), hasLength(1));
  });

  test('does not let a retry silently replace an existing identity', () async {
    await database.transaction((txn) => store.ensureLocalIdentity(
      transaction: txn,
      entityType: 'document',
      originDeviceId: 'device-A-identity-0001',
      localId: '17',
    ));

    await expectLater(
      database.transaction((txn) => store.ensureLocalIdentity(
        transaction: txn,
        entityType: 'document',
        originDeviceId: 'device-A-identity-0001',
        localId: '17',
        syncUid: '00112233445566778899aabbccddeeff',
      )),
      throwsStateError,
    );
  });

  test('resolves local IDs by stable identity, never by a foreign integer ID', () async {
    const uid = '00112233445566778899aabbccddeeff';
    await database.transaction((txn) => store.ensureLocalIdentity(
      transaction: txn,
      entityType: 'document',
      originDeviceId: 'device-B-identity-0002',
      localId: '901',
      syncUid: uid,
    ));

    expect(await store.findLocalId(
      database: database,
      entityType: 'document',
      syncUid: uid,
    ), '901');
    expect(await store.findLocalId(
      database: database,
      entityType: 'product',
      syncUid: uid,
    ), isNull);
  });

  test('binds a central ID once and rejects collisions or rebinding', () async {
    const firstUid = '00112233445566778899aabbccddeeff';
    const secondUid = 'ffeeddccbbaa99887766554433221100';
    await database.transaction((txn) async {
      await store.ensureLocalIdentity(
        transaction: txn,
        entityType: 'document',
        originDeviceId: 'device-A-identity-0001',
        localId: '1',
        syncUid: firstUid,
      );
      await store.ensureLocalIdentity(
        transaction: txn,
        entityType: 'document',
        originDeviceId: 'device-B-identity-0002',
        localId: '1',
        syncUid: secondUid,
      );
      await store.bindCentralId(
        transaction: txn,
        entityType: 'document',
        syncUid: firstUid,
        centralId: '501',
      );
    });

    expect(await store.findSyncUidByCentralId(
      database: database,
      entityType: 'document',
      centralId: '501',
    ), firstUid);

    await expectLater(
      database.transaction((txn) => store.bindCentralId(
        transaction: txn,
        entityType: 'document',
        syncUid: secondUid,
        centralId: '501',
      )),
      throwsStateError,
    );
    await expectLater(
      database.transaction((txn) => store.bindCentralId(
        transaction: txn,
        entityType: 'document',
        syncUid: firstUid,
        centralId: '502',
      )),
      throwsStateError,
    );
  });
}
