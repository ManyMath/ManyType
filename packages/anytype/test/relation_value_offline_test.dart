import 'package:anytype/src/commands/create.dart';
import 'package:anytype/src/commands/edit.dart';
import 'package:anytype/src/config.dart';
import 'package:anytype/src/store/database.dart';
import 'package:anytype/src/store/database_opener.dart';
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
    config = CliConfig(mnemonic: testMnemonic, serverAddress: '127.0.0.1:1');
  });

  tearDown(() async {
    await db.close();
  });

  test('a property value can be changed and removed', () async {
    final page = await createCommand('Book', db, config);
    await editRelationOffline(
      page.objectId,
      db,
      config,
      relationKey: 'shelf',
      stringValue: 'Top',
    );
    await editRelationOffline(
      page.objectId,
      db,
      config,
      relationKey: 'shelf',
      stringValue: 'Bottom',
    );
    var relations = await replayObjectRelations(db, config, page.objectId);
    expect(
      relations!.relations.singleWhere((r) => r.key == 'shelf').stringValue,
      'Bottom',
    );

    await removeRelationValueOffline(
      page.objectId,
      db,
      config,
      relationKey: 'shelf',
    );
    relations = await replayObjectRelations(db, config, page.objectId);
    expect(relations!.relations.where((r) => r.key == 'shelf'), isEmpty);
  });

  test('built-in metadata cannot be removed as a property', () async {
    final page = await createCommand('Book', db, config);
    expect(
      () => removeRelationValueOffline(
        page.objectId,
        db,
        config,
        relationKey: 'name',
      ),
      throwsArgumentError,
    );
  });

  test('a status option can be renamed and recolored', () async {
    await createCommand(
      'Stage',
      db,
      config,
      asRelation: true,
      format: 'status',
    );
    final option = await createCommand(
      'Draft',
      db,
      config,
      asRelationOption: true,
      forRelation: 'stage',
      color: 'grey',
    );
    final page = await createCommand('Essay', db, config);
    await editRelationOffline(
      page.objectId,
      db,
      config,
      relationKey: 'stage',
      status: option.objectId,
    );

    await editRelationOptionOffline(
      option.objectId,
      db,
      config,
      name: 'Review',
      color: 'yellow',
    );

    final relations = await replayObjectRelations(db, config, page.objectId);
    final view = relations!.relations.singleWhere((r) => r.key == 'stage');
    expect(view.statusName, 'Review');
    expect(view.statusColor, 'yellow');
  });

  test('option edits check the name and the color', () async {
    await createCommand(
      'Stage',
      db,
      config,
      asRelation: true,
      format: 'status',
    );
    final option = await createCommand(
      'Draft',
      db,
      config,
      asRelationOption: true,
      forRelation: 'stage',
      color: 'grey',
    );
    expect(
      () => editRelationOptionOffline(option.objectId, db, config, name: ' '),
      throwsArgumentError,
    );
    expect(
      () => editRelationOptionOffline(
        option.objectId,
        db,
        config,
        color: 'plaid',
      ),
      throwsArgumentError,
    );
    expect(
      () => editRelationOptionOffline(option.objectId, db, config),
      throwsArgumentError,
    );
  });
}
