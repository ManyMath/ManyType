import 'package:anytype/src/commands/create.dart';
import 'package:anytype/src/commands/edit.dart';
import 'package:anytype/src/config.dart';
import 'package:anytype/src/store/database.dart';
import 'package:anytype/src/store/database_opener.dart';
import 'package:anytype/src/structured_replay.dart';
import 'package:manytype_protocol/models.dart';
import 'package:test/test.dart';

import 'web/web_db_test_helpers.dart';

void main() {
  const testMnemonic =
      'abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about';

  late ManytypeDatabase db;
  late CliConfig config;
  late String objectId;

  setUpAll(() async {
    await configureWebTestDatabaseAssets();
  });

  setUp(() async {
    db = ManytypeDatabase.forTesting(await openDatabaseForTesting());
    config = CliConfig(mnemonic: testMnemonic, serverAddress: '127.0.0.1:1');
    objectId = (await createCommand('Garden', db, config)).objectId;
  });

  tearDown(() async {
    await db.close();
  });

  Future<String> add(
    String text, {
    NewBlockKind kind = NewBlockKind.text,
    String targetId = 'header',
    Block_Position position = Block_Position.Inner,
  }) async => (await insertBlockOffline(
    objectId,
    db,
    config,
    text: text,
    kind: kind,
    targetId: targetId,
    position: position,
  )).blockId;

  Future<List<ReplayedBlockView>> body() async => (await replayObjectBlocks(
    db,
    config,
    objectId,
  ))!.blocks.where((block) => block.id != 'title').toList();

  Future<List<String>> texts() async => [
    for (final block in await body()) block.text,
  ];

  test('inserts before and after a block, not only at the end', () async {
    final a = await add('A');
    await add('C');
    await add('B', targetId: a, position: Block_Position.Bottom);
    await add('Start', targetId: a, position: Block_Position.Top);

    expect(await texts(), <String>['Start', 'A', 'B', 'C']);
  });

  test('uses a block id the caller chose, once', () async {
    final id = newBlockId(NewBlockKind.checkbox);
    expect(id, startsWith('cb-'));
    final result = await insertBlockOffline(
      objectId,
      db,
      config,
      text: 'Chosen',
      kind: NewBlockKind.checkbox,
      blockId: id,
    );
    expect(result.blockId, id);
    expect((await body()).single.id, id);
    expect(
      () =>
          insertBlockOffline(objectId, db, config, text: 'Again', blockId: id),
      throwsArgumentError,
    );
  });

  test('nests blocks inside a toggle and reports parent and depth', () async {
    final toggle = await add('Seeds', kind: NewBlockKind.toggle);
    await add('After');
    await add('Beans', targetId: toggle);
    await add('Peas', targetId: toggle, position: Block_Position.InnerFirst);

    final blocks = await body();
    expect(
      [for (final b in blocks) b.text],
      ['Seeds', 'Peas', 'Beans', 'After'],
    );
    expect([for (final b in blocks) b.depth], [0, 1, 1, 0]);
    expect(blocks[1].parentId, toggle);
    expect(blocks[2].parentId, toggle);
    expect(blocks[0].parentId, isNull);
    expect(blocks[3].parentId, isNull);
  });

  test('moves a block before or after another', () async {
    final a = await add('A');
    final b = await add('B');
    final c = await add('C');

    await moveBlockOffline(
      objectId,
      db,
      config,
      blockId: c,
      targetId: a,
      position: Block_Position.Top,
    );
    expect(await texts(), ['C', 'A', 'B']);

    await moveBlockOffline(
      objectId,
      db,
      config,
      blockId: c,
      targetId: b,
      position: Block_Position.Bottom,
    );
    expect(await texts(), ['A', 'B', 'C']);
  });

  test('moving a toggle takes its children along', () async {
    final first = await add('First');
    final toggle = await add('Seeds', kind: NewBlockKind.toggle);
    await add('Beans', targetId: toggle);

    await moveBlockOffline(
      objectId,
      db,
      config,
      blockId: toggle,
      targetId: first,
      position: Block_Position.Top,
    );

    final blocks = await body();
    expect([for (final b in blocks) b.text], ['Seeds', 'Beans', 'First']);
    expect(blocks[1].parentId, toggle);
  });

  test('refuses to move a block into itself or a scaffold block', () async {
    final toggle = await add('Seeds', kind: NewBlockKind.toggle);
    final child = await add('Beans', targetId: toggle);

    expect(
      () => moveBlockOffline(
        objectId,
        db,
        config,
        blockId: toggle,
        targetId: child,
        position: Block_Position.Bottom,
      ),
      throwsArgumentError,
    );
    expect(
      () => moveBlockOffline(
        objectId,
        db,
        config,
        blockId: 'title',
        targetId: toggle,
        position: Block_Position.Bottom,
      ),
      throwsArgumentError,
    );
    expect(
      () => add('X', targetId: 'title', position: Block_Position.Top),
      throwsArgumentError,
    );
  });

  test('removing a toggle removes the blocks inside it', () async {
    final toggle = await add('Seeds', kind: NewBlockKind.toggle);
    final child = await add('Beans', targetId: toggle);
    await add('After');

    final result = await removeBlockOffline(
      objectId,
      db,
      config,
      blockId: toggle,
    );

    expect(result.removedIds, [toggle, child]);
    expect(await texts(), ['After']);
  });

  test('adds code blocks and dividers as standard blocks', () async {
    await add('print(1)\nprint(2)', kind: NewBlockKind.code);
    await add('', kind: NewBlockKind.divider);

    final blocks = await body();
    expect(blocks[0].style, Block_Content_Text_Style.Code);
    expect(blocks[0].text, 'print(1)\nprint(2)');
    expect(blocks[0].isDivider, isFalse);
    expect(blocks[1].isDivider, isTrue);
  });

  group('orderedContentBlocks', () {
    Block text(String id, String value, [List<String> children = const []]) =>
        Block(
          id: id,
          text: Block_Content_Text(text: value),
          childrenIds: children,
        );

    test('reads content under the root as the official client writes it', () {
      final blocks = [
        Block(
          id: 'obj',
          smartblock: Block_Content_Smartblock(),
          childrenIds: ['header', 'a', 'b'],
        ),
        Block(
          id: 'header',
          layout: Block_Content_Layout(
            style: Block_Content_Layout_Style.Header,
          ),
          childrenIds: ['title'],
        ),
        text('b', 'Second'),
        text('title', 'Name'),
        text('a', 'First', ['a1']),
        text('a1', 'Nested'),
      ];

      final ordered = orderedContentBlocks(blocks, 'obj');
      expect([for (final b in ordered) b.id], ['title', 'a', 'a1', 'b']);
      expect(ordered[2].parentId, 'a');
      expect(ordered[2].depth, 1);
    });

    test('keeps text blocks no walk reaches at the end', () {
      final blocks = [
        Block(id: 'obj', smartblock: Block_Content_Smartblock()),
        text('loose', 'Still here'),
      ];

      expect(
        [for (final b in orderedContentBlocks(blocks, 'obj')) b.text],
        ['Still here'],
      );
    });
  });
}
