import 'package:anytype/src/store/database_opener.dart';
import 'package:anytype/src/commands/create.dart';
import 'package:anytype/src/commands/edit.dart';
import 'package:anytype/src/config.dart';
import 'package:anytype/src/store/database.dart';
import 'package:anytype/src/structured_replay.dart';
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
    config = CliConfig(
      mnemonic: testMnemonic,
      serverAddress: '127.0.0.1:33020',
    );
  });

  tearDown(() async {
    await db.close();
  });

  test('removes one block and keeps the others in order', () async {
    final created = await createCommand('Original text', db, config);
    final first = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'First',
    );
    final second = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Second',
      kind: NewBlockKind.numbered,
    );
    final third = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Third',
    );

    final result = await removeBlockOffline(
      created.objectId,
      db,
      config,
      blockId: second.blockId,
    );
    expect(result.blockId, second.blockId);

    final after = await replayObjectBlocks(db, config, created.objectId);
    final ids = after!.blocks.map((b) => b.id).toList();
    expect(ids, isNot(contains(second.blockId)));
    expect(ids.indexOf(first.blockId), lessThan(ids.indexOf(third.blockId)));
    expect(ids, contains('title'));
  });

  test('refuses to remove the title or structural blocks', () async {
    final created = await createCommand('Original text', db, config);
    for (final id in <String>['title', 'header', 'featuredRelations']) {
      await expectLater(
        removeBlockOffline(created.objectId, db, config, blockId: id),
        throwsArgumentError,
      );
    }
  });
}
