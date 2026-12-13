// Writes and reads the block kinds the ManyType editor adds (lists, toggles
// with nested blocks, code, dividers, text links and moves) for the phase 66
// harness, which checks them against the official client.
//
//   dart run tool/phase66_block_kinds.dart author --object-id <id> --prefix <p>
//   dart run tool/phase66_block_kinds.dart read --object-id <id>
//
// Both print JSON. `author` writes offline; the harness syncs afterwards.
import 'dart:convert';
import 'dart:io';

import 'package:anytype/anytype.dart';
import 'package:args/args.dart';
import 'package:manytype_protocol/models.dart' show Block_Position;

const linkUrl = 'https://example.org/phase66';
const linkWord = 'example';

Future<void> main(List<String> argv) async {
  final parser = ArgParser()
    ..addCommand(
      'author',
      ArgParser()
        ..addOption('object-id', mandatory: true)
        ..addOption('prefix', mandatory: true),
    )
    ..addCommand('read', ArgParser()..addOption('object-id', mandatory: true));
  final results = parser.parse(argv);
  final command = results.command;
  if (command == null) {
    stderr.writeln('usage: phase66_block_kinds.dart <author|read> ...');
    exitCode = 64;
    return;
  }

  final config = await CliConfig.load();
  final db = ManytypeDatabase(CliConfig.dbPath);
  try {
    final objectId = command['object-id'] as String;
    switch (command.name) {
      case 'author':
        stdout.writeln(
          jsonEncode(
            await _author(db, config, objectId, command['prefix'] as String),
          ),
        );
      case 'read':
        stdout.writeln(jsonEncode(await _read(db, config, objectId)));
    }
  } finally {
    await db.close();
  }
}

Future<Map<String, Object?>> _author(
  ManytypeDatabase db,
  CliConfig config,
  String objectId,
  String prefix,
) async {
  Future<String> insert(
    String text,
    NewBlockKind kind, {
    String? targetId,
    Block_Position position = Block_Position.Inner,
  }) async {
    final result = targetId == null
        ? await insertBlockOffline(objectId, db, config, text: text, kind: kind)
        : await insertBlockOffline(
            objectId,
            db,
            config,
            text: text,
            kind: kind,
            targetId: targetId,
            position: position,
          );
    return result.blockId;
  }

  final bulleted = await insert('$prefix bulleted', NewBlockKind.bulleted);
  final numbered = await insert('$prefix numbered', NewBlockKind.numbered);
  final toggle = await insert('$prefix toggle', NewBlockKind.toggle);
  final nested = await insert(
    '$prefix inside toggle',
    NewBlockKind.text,
    targetId: toggle,
    position: Block_Position.Inner,
  );
  final code = await insert('$prefix code', NewBlockKind.code);
  final divider = await insert('', NewBlockKind.divider);
  final linkText = '$prefix see $linkWord';
  final linked = await insert(linkText, NewBlockKind.text);
  final start = linkText.indexOf(linkWord);
  await setBlockLinkOffline(
    objectId,
    db,
    config,
    blockId: linked,
    start: start,
    end: start + linkWord.length,
    url: linkUrl,
  );
  // Move the code block to the top of the content, before the bulleted item.
  await moveBlockOffline(
    objectId,
    db,
    config,
    blockId: code,
    targetId: bulleted,
    position: Block_Position.Top,
  );
  return {
    'object_id': objectId,
    'bulleted': bulleted,
    'numbered': numbered,
    'toggle': toggle,
    'nested': nested,
    'code': code,
    'divider': divider,
    'linked': linked,
    'link_text': linkText,
    'link_start': start,
    'link_end': start + linkWord.length,
    'link_url': linkUrl,
    'expected_order': [
      code,
      bulleted,
      numbered,
      toggle,
      nested,
      divider,
      linked
    ],
  };
}

Future<Map<String, Object?>> _read(
  ManytypeDatabase db,
  CliConfig config,
  String objectId,
) async {
  final replayed = await replayObjectBlocks(db, config, objectId);
  if (replayed == null) {
    return {'object_id': objectId, 'found': false, 'blocks': []};
  }
  return {
    'object_id': objectId,
    'found': true,
    'blocks': [
      for (final block in replayed.blocks)
        {
          'id': block.id,
          'style': block.style.name,
          'text': block.text,
          'checked': block.checked,
          'parent_id': block.parentId,
          'depth': block.depth,
          'is_divider': block.isDivider,
          'links': [
            for (final link in block.links)
              {'start': link.start, 'end': link.end, 'url': link.url},
          ],
        },
    ],
  };
}
