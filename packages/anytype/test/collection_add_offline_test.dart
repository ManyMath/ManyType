import 'package:anytype/src/commands/create.dart';
import 'package:anytype/src/commands/edit.dart';
import 'package:anytype/src/commands/list.dart';
import 'package:anytype/src/config.dart';
import 'package:anytype/src/store/database.dart';
import 'package:anytype/src/store/database_opener.dart';
import 'package:test/test.dart';

import 'web/web_db_test_helpers.dart';

void main() {
  const testMnemonic =
      'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

  late ManytypeDatabase db;
  late CliConfig config;

  setUpAll(() async {
    await configureWebTestDatabaseAssets();
  });

  setUp(() async {
    db = ManytypeDatabase.forTesting(await openDatabaseForTesting());
    config = CliConfig(mnemonic: testMnemonic, serverAddress: '127.0.0.1:1');
  });

  tearDown(() async {
    await db.close();
  });

  Future<ObjectMeta> meta(String id) async =>
      (await listCommand(db, config)).singleWhere((m) => m.id == id);

  test('adds members in order, once each, and list shows them', () async {
    final collection = (await createCommand(
      'Projects',
      db,
      config,
      asCollection: true,
    )).objectId;
    final a = (await createCommand('Trip', db, config)).objectId;
    final b = (await createCommand('Garden', db, config)).objectId;

    final first = await collectionAddOffline(
      collection,
      db,
      config,
      memberId: a,
    );
    expect(first.changeId, isNotNull);
    await collectionAddOffline(collection, db, config, memberId: b);
    final again = await collectionAddOffline(
      collection,
      db,
      config,
      memberId: a,
    );
    expect(again.changeId, isNull);

    final listed = await meta(collection);
    expect(listed.isCollection, isTrue);
    expect(listed.collectionMemberIds, [a, b]);
    expect(listed.collectionMemberCount, 2);
  });

  test('refuses an object that is not a collection', () async {
    final page = (await createCommand('Plain', db, config)).objectId;
    await expectLater(
      collectionAddOffline(page, db, config, memberId: page),
      throwsStateError,
    );
  });
}
