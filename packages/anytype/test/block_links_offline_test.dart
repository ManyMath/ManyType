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

  group('adjustMarksForTextEdit', () {
    Block_Content_Text_Mark mark(int from, int to) => Block_Content_Text_Mark(
      range: Range(from: from, to: to),
      type: Block_Content_Text_Mark_Type.Link,
      param: 'https://example.org',
    );
    List<List<int>> ranges(Iterable<Block_Content_Text_Mark> marks) => [
      for (final m in marks) [m.range.from, m.range.to],
    ];

    test('shifts a mark after the edit', () {
      // "see docs" -> "please see docs", link on "docs".
      expect(
        ranges(
          adjustMarksForTextEdit('see docs', 'please see docs', [mark(4, 8)]),
        ),
        [
          [11, 15],
        ],
      );
    });

    test('keeps a mark before the edit and grows one around it', () {
      expect(
        ranges(
          adjustMarksForTextEdit(
            'read the docs now',
            'read the fine docs now',
            [mark(0, 4), mark(5, 13)],
          ),
        ),
        [
          [0, 4],
          [5, 18],
        ],
      );
    });

    test('leaves text typed at either edge outside the mark', () {
      expect(ranges(adjustMarksForTextEdit('docs', 'the docs', [mark(0, 4)])), [
        [4, 8],
      ]);
      expect(
        ranges(adjustMarksForTextEdit('docs', 'docs page', [mark(0, 4)])),
        [
          [0, 4],
        ],
      );
    });

    test('drops a mark whose text was deleted', () {
      expect(adjustMarksForTextEdit('see docs', 'see ', [mark(4, 8)]), isEmpty);
    });
  });

  test('isAllowedLinkAddress takes web and mail addresses only', () {
    expect(isAllowedLinkAddress('https://example.org/a'), isTrue);
    expect(isAllowedLinkAddress('http://example.org'), isTrue);
    expect(isAllowedLinkAddress('mailto:ada@example.org'), isTrue);
    expect(isAllowedLinkAddress('javascript:alert(1)'), isFalse);
    expect(isAllowedLinkAddress('file:///etc/passwd'), isFalse);
    expect(isAllowedLinkAddress('example.org'), isFalse);
    expect(isAllowedLinkAddress('https://'), isFalse);
  });

  test('normalizeLinkAddress completes bare addresses and refuses others', () {
    final cases = <String, String?>{
      'example.org': 'https://example.org',
      ' example.org/guide ': 'https://example.org/guide',
      'https://example.org': 'https://example.org',
      'HTTP://example.org': 'HTTP://example.org',
      'https://example.org/guide': 'https://example.org/guide',
      // A full address pasted after the pre-filled prefix.
      'https://https://example.org/a': 'https://example.org/a',
      'https://http://example.org': 'http://example.org',
      'localhost:3000/notes': 'https://localhost:3000/notes',
      'example.org:8080': 'https://example.org:8080',
      'ada@example.org': 'mailto:ada@example.org',
      'mailto:ada@example.org': 'mailto:ada@example.org',
      'https://': null,
      '': null,
      '   ': null,
      'javascript:alert(1)': null,
      'JavaScript:alert(1)': null,
      'https://javascript:alert(1)': null,
      'file:///etc/passwd': null,
      'data:text/html,hi': null,
      'ftp://example.org': null,
    };
    cases.forEach((input, expected) {
      expect(normalizeLinkAddress(input), expected, reason: input);
    });
  });

  group('offline', () {
    late ManytypeDatabase db;
    late CliConfig config;
    late String objectId;
    late String blockId;

    setUpAll(() async {
      await configureWebTestDatabaseAssets();
    });

    setUp(() async {
      db = ManytypeDatabase.forTesting(await openDatabaseForTesting());
      config = CliConfig(mnemonic: testMnemonic, serverAddress: '127.0.0.1:1');
      objectId = (await createCommand('Notes', db, config)).objectId;
      blockId = (await insertBlockOffline(
        objectId,
        db,
        config,
        text: 'Read the docs today',
      )).blockId;
    });

    tearDown(() async {
      await db.close();
    });

    Future<ReplayedBlockView> block() async => (await replayObjectBlocks(
      db,
      config,
      objectId,
    ))!.blocks.singleWhere((b) => b.id == blockId);

    test('links a run of text and the link follows later edits', () async {
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 9,
        end: 13,
        url: 'https://example.org/docs',
      );
      var links = (await block()).links;
      expect(links.single.url, 'https://example.org/docs');
      expect([links.single.start, links.single.end], [9, 13]);

      await editOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        setText: 'Please read the docs today',
      );
      final edited = await block();
      links = edited.links;
      expect(
        edited.text.substring(links.single.start, links.single.end),
        'docs',
      );
    });

    test('links a run of text to another object with an Object mark', () async {
      final target = (await createCommand('Projects', db, config)).objectId;
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 9,
        end: 13,
        linkObjectId: target,
      );
      var links = (await block()).links;
      expect(links.single.isObjectLink, isTrue);
      expect(links.single.objectId, target);
      expect(links.single.url, isEmpty);

      // A web link over the same run replaces it, and unlinking clears it.
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 9,
        end: 13,
        url: 'https://example.org',
      );
      links = (await block()).links;
      expect(links.single.isObjectLink, isFalse);
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 9,
        end: 13,
        linkObjectId: target,
      );
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 9,
        end: 13,
      );
      expect((await block()).links, isEmpty);

      expect(
        () => setBlockLinkOffline(
          objectId,
          db,
          config,
          blockId: blockId,
          start: 0,
          end: 4,
          url: 'https://example.org',
          linkObjectId: target,
        ),
        throwsArgumentError,
      );
    });

    test('removes a link and refuses unsafe addresses', () async {
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 0,
        end: 4,
        url: 'mailto:ada@example.org',
      );
      await setBlockLinkOffline(
        objectId,
        db,
        config,
        blockId: blockId,
        start: 0,
        end: 4,
      );
      expect((await block()).links, isEmpty);

      expect(
        () => setBlockLinkOffline(
          objectId,
          db,
          config,
          blockId: blockId,
          start: 0,
          end: 4,
          url: 'javascript:alert(1)',
        ),
        throwsArgumentError,
      );
      expect(
        () => setBlockLinkOffline(
          objectId,
          db,
          config,
          blockId: blockId,
          start: 0,
          end: 400,
          url: 'https://example.org',
        ),
        throwsArgumentError,
      );
    });
  });
}
