import 'dart:typed_data';

import 'package:anytype/src/identity.dart';
import 'package:anytype/src/store/database_opener.dart';
import 'package:anytype/src/commands/create.dart';
import 'package:anytype/src/commands/edit.dart';
import 'package:anytype/src/config.dart';
import 'package:anytype/src/store/database.dart';
import 'package:anytype/src/structured_replay.dart';
import 'package:manytype_core/manytype_core.dart';
import 'package:manytype_protocol/models.dart';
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

  /// The replayed block tree of [objectId], keyed by block id.
  Future<Map<String, Block>> blockTree(String objectId) async {
    final identity = await Identity.fromMnemonic(config.mnemonic);
    final accountPrivRaw = Uint8List(64)
      ..setRange(0, 32, identity.accountSeed)
      ..setRange(32, 64, identity.accountKeyPair.publicKey);
    final spaceKey = await deriveSpaceKey(accountPrivRaw);
    final changes = await db.getChangesForObject(objectId);
    final replayed = await replayObjectState(
      rawTreeChanges: [
        for (final change in changes) Uint8List.fromList(change.rawBytes),
      ],
      treeKey: await deriveTreeKey(spaceKey, objectId),
    );
    return {for (final block in replayed.snapshot.blocks) block.id: block};
  }

  test('puts content under the page root after the header, as the official '
      'client does', () async {
    final created = await createCommand(
      'Original text',
      db,
      config,
      checkbox: true,
    );
    final last = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Last',
    );
    final first = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'First',
      position: Block_Position.InnerFirst,
    );

    final tree = await blockTree(created.objectId);
    final rootChildren = tree[created.objectId]!.childrenIds;
    expect(rootChildren.first, 'header');
    expect(rootChildren[1], first.blockId);
    expect(rootChildren.last, last.blockId);
    expect(tree['header']!.childrenIds, ['title', 'featuredRelations']);
    // The checkbox createCommand adds sits under the root too.
    expect(
      rootChildren.where(
        (id) => tree[id]!.text.style == Block_Content_Text_Style.Checkbox,
      ),
      hasLength(1),
    );
  });

  test('moves into the header land in the page content area', () async {
    final created = await createCommand('Original text', db, config);
    final a = await insertBlockOffline(created.objectId, db, config, text: 'A');
    final b = await insertBlockOffline(created.objectId, db, config, text: 'B');

    await moveBlockOffline(
      created.objectId,
      db,
      config,
      blockId: b.blockId,
      targetId: 'header',
      position: Block_Position.InnerFirst,
    );
    var tree = await blockTree(created.objectId);
    expect(tree[created.objectId]!.childrenIds, [
      'header',
      b.blockId,
      a.blockId,
    ]);

    await moveBlockOffline(
      created.objectId,
      db,
      config,
      blockId: b.blockId,
      targetId: 'header',
      position: Block_Position.Inner,
    );
    tree = await blockTree(created.objectId);
    expect(tree[created.objectId]!.childrenIds, [
      'header',
      a.blockId,
      b.blockId,
    ]);
    expect(tree['header']!.childrenIds, ['title', 'featuredRelations']);

    expect(
      () => moveBlockOffline(
        created.objectId,
        db,
        config,
        blockId: a.blockId,
        targetId: 'title',
        position: Block_Position.Inner,
      ),
      throwsArgumentError,
    );
  });

  test('appends a plain text block without any network dependency', () async {
    final created = await createCommand('Original text', db, config);

    final result = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'A new paragraph',
    );

    final after = await replayObjectBlocks(db, config, created.objectId);
    final inserted = after!.blocks.singleWhere((b) => b.id == result.blockId);
    expect(inserted.text, 'A new paragraph');
    expect(inserted.style, Block_Content_Text_Style.Paragraph);
  });

  test('appends heading and bulleted list blocks', () async {
    final created = await createCommand('Original text', db, config);

    final heading = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Section',
      kind: NewBlockKind.heading,
    );
    final bullet = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Point',
      kind: NewBlockKind.bulleted,
    );

    final after = await replayObjectBlocks(db, config, created.objectId);
    expect(
      after!.blocks.singleWhere((b) => b.id == heading.blockId).style,
      Block_Content_Text_Style.Header2,
    );
    expect(
      after.blocks.singleWhere((b) => b.id == bullet.blockId).style,
      Block_Content_Text_Style.Marked,
    );
  });

  test('appends a checkbox block', () async {
    final created = await createCommand('Original text', db, config);

    final result = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Buy milk',
      kind: NewBlockKind.checkbox,
    );

    final after = await replayObjectBlocks(db, config, created.objectId);
    final inserted = after!.blocks.singleWhere((b) => b.id == result.blockId);
    expect(inserted.style, Block_Content_Text_Style.Checkbox);
    expect(inserted.checked, isFalse);
  });

  test('appends a checkbox that is already ticked', () async {
    final created = await createCommand('Original text', db, config);

    final result = await insertBlockOffline(
      created.objectId,
      db,
      config,
      text: 'Bought milk',
      kind: NewBlockKind.checkbox,
      checked: true,
    );

    final after = await replayObjectBlocks(db, config, created.objectId);
    expect(
      after!.blocks.singleWhere((b) => b.id == result.blockId).checked,
      isTrue,
    );
    expect(
      () => insertBlockOffline(
        created.objectId,
        db,
        config,
        text: 'Not a task',
        checked: true,
      ),
      throwsArgumentError,
    );
  });

  test(
    'appends toggle/quote/callout/numbered blocks with distinct styles',
    () async {
      final created = await createCommand('Original text', db, config);

      final toggle = await insertBlockOffline(
        created.objectId,
        db,
        config,
        text: 'Toggle me',
        kind: NewBlockKind.toggle,
      );
      final quote = await insertBlockOffline(
        created.objectId,
        db,
        config,
        text: 'A quote',
        kind: NewBlockKind.quote,
      );
      final callout = await insertBlockOffline(
        created.objectId,
        db,
        config,
        text: 'A callout',
        kind: NewBlockKind.callout,
      );
      final numbered = await insertBlockOffline(
        created.objectId,
        db,
        config,
        text: 'Item one',
        kind: NewBlockKind.numbered,
      );

      final after = await replayObjectBlocks(db, config, created.objectId);
      Block_Content_Text_Style styleOf(String id) =>
          after!.blocks.singleWhere((b) => b.id == id).style;
      expect(styleOf(toggle.blockId), Block_Content_Text_Style.Toggle);
      expect(styleOf(quote.blockId), Block_Content_Text_Style.Quote);
      expect(styleOf(callout.blockId), Block_Content_Text_Style.Callout);
      expect(styleOf(numbered.blockId), Block_Content_Text_Style.Numbered);
    },
  );

  test(
    'inserted blocks are appended after existing content, in order',
    () async {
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
      );

      final after = await replayObjectBlocks(db, config, created.objectId);
      final ids = after!.blocks.map((b) => b.id).toList();
      expect(ids.indexOf(first.blockId) < ids.indexOf(second.blockId), isTrue);
    },
  );

  test('throws for an object with no local changes', () async {
    expect(
      () => insertBlockOffline('missing-object-id', db, config, text: 'x'),
      throwsStateError,
    );
  });
}
