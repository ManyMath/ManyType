@TestOn('vm')
library;

// The v2 demo workspace: what the seed writes, that an interrupted seed
// finishes to the same result, and that v1 demo accounts are left alone.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:manytype_protocol/models.dart'
    show Block_Content_Text_Style, RelationFormat;

import 'package:manytype/src/state/accounts_providers.dart';
import 'package:manytype/src/state/demo_workspace.dart';
import 'package:manytype/src/state/objects_providers.dart';
import 'package:manytype/src/state/session_provider.dart';
import 'package:manytype/src/state/sync_controller.dart';

const _testMnemonic =
    'abandon abandon abandon abandon abandon abandon abandon abandon '
    'abandon abandon abandon about';

class _Interrupted implements Exception {
  _Interrupted(this.step);
  final String step;
}

/// One account in its own directory.
class _Account {
  _Account._(this.dir, this.container);

  final Directory dir;
  final ProviderContainer container;
  DemoSeedWriteObserver? observer;

  static Future<_Account> open() async {
    final dir = await Directory.systemTemp.createTemp('manytype_demo_test');
    AccountRegistry.testBaseDirOverride = dir.path;
    CliConfig.testConfigDirOverride = dir.path;
    late _Account account;
    final container = ProviderContainer(
      overrides: <Override>[
        nativeSyncSupportedProvider.overrideWithValue(true),
        syncRunnerProvider.overrideWithValue((_, __) async {}),
        demoSeedWriteObserverProvider.overrideWithValue(
          (step) => account.observer?.call(step),
        ),
      ],
    );
    account = _Account._(dir, container);
    await container
        .read(accountsControllerProvider)
        .createAndSelect(mnemonic: _testMnemonic, displayName: 'Demo');
    return account;
  }

  Future<ManytypeSession> session() async {
    final open = await container.read(sessionProvider.future);
    return open!;
  }

  Future<String?> seed() =>
      container.read(objectsControllerProvider).seedDemoTemplate();

  Future<List<ObjectMeta>> list() async {
    final open = await session();
    return listCommand(open.db, open.config, identityOverride: open.identity);
  }

  Future<void> close() async {
    container.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    AccountRegistry.testBaseDirOverride = null;
    CliConfig.testConfigDirOverride = null;
    await dir.delete(recursive: true);
  }
}

/// Everything the seed wrote, with object ids replaced by names so two
/// accounts can be compared.
Future<List<String>> _describe(_Account account) async {
  final open = await account.session();
  final metas = await account.list();
  final names = <String, String>{for (final m in metas) m.id: m.displayName};
  String name(String? id) => names[id] ?? '?$id';
  final lines = <String>[];
  for (final meta in metas) {
    final kind = meta.types.where((t) => t.isNotEmpty).toList()..sort();
    final details = <String>[
      for (final entry in meta.details.entries)
        if (const <String>{
          'name',
          'uniqueKey',
          'relationFormat',
          'relationKey',
          'relationOptionColor',
          demoWorkspaceMarkerKey,
        }.contains(entry.key))
          '${entry.key}=${entry.value}',
      if (meta.details['sourceObject'] != null)
        'sourceObject=${name(meta.details['sourceObject'])}',
      if (meta.details['targetObjectType'] != null)
        'targetObjectType=${name(meta.details['targetObjectType'])}',
    ]..sort();
    lines.add('object ${meta.displayName} $kind $details');
    if (meta.isCollection) {
      lines.add(
        'members ${meta.displayName}: '
        '${meta.collectionMemberIds.map(name).join(', ')}',
      );
    }
    final blocks = await replayObjectBlocks(
      open.db,
      open.config,
      meta.id,
      identityOverride: open.identity,
    );
    for (final block in blocks?.blocks ?? const <ReplayedBlockView>[]) {
      if (block.id == 'title') continue;
      final links = block.links
          .map(
            (l) =>
                '${l.start}-${l.end}:'
                '${l.isObjectLink ? name(l.objectId) : l.url}',
          )
          .join(' ');
      lines.add(
        'block ${meta.displayName} ${block.depth} ${block.style.name} '
        '${block.isDivider ? 'divider' : block.text} '
        'checked=${block.checked} $links',
      );
    }
    final relations = await replayObjectRelations(
      open.db,
      open.config,
      meta.id,
      identityOverride: open.identity,
    );
    for (final view in relations?.relations ?? const <ReplayedRelationView>[]) {
      final value = switch (view.format) {
        RelationFormat.status => '${view.statusName}/${view.statusColor}',
        RelationFormat.tag =>
          view.tagOptions.map((o) => '${o.name}/${o.color}').join(','),
        RelationFormat.object => name(view.objectIdValue),
        RelationFormat.date => '${view.dateValue}',
        _ => view.stringValue ?? '${view.stringListValue}',
      };
      lines.add('value ${meta.displayName} ${view.key}=$value');
    }
  }
  return lines..sort();
}

void main() {
  late _Account account;

  setUp(() async {
    account = await _Account.open();
  });

  tearDown(() async {
    await account.close();
  });

  test('the v2 seed writes the tour, types, properties, collections, '
      'template and links', () async {
    final watch = Stopwatch()..start();
    final landingId = await account.seed();
    // ignore: avoid_print
    print('v2 demo seed took ${watch.elapsedMilliseconds} ms on the VM');
    expect(landingId, isNotNull);

    final metas = await account.list();
    ObjectMeta named(String name) =>
        metas.singleWhere((m) => m.displayName == name);
    final open = await account.session();
    Future<List<ReplayedBlockView>> blocksOf(String name) async =>
        (await replayObjectBlocks(
          open.db,
          open.config,
          named(name).id,
          identityOverride: open.identity,
        ))!.blocks.where((b) => b.id != 'title').toList();
    Future<Map<String, ReplayedRelationView>> valuesOf(String name) async => {
      for (final view in (await replayObjectRelations(
        open.db,
        open.config,
        named(name).id,
        identityOverride: open.identity,
      ))!.relations)
        view.key: view,
    };

    // It lands on Start here, which carries the completion marker.
    final start = named('Start here');
    expect(landingId, start.id);
    expect(start.details[demoWorkspaceMarkerKey], demoWorkspaceMarkerValue);
    expect(
      metas.where((m) => m.details[demoWorkspaceMarkerKey] != null),
      hasLength(1),
    );

    // Types and properties.
    final types = metas.where(isTypeObject).map((m) => m.displayName);
    expect(types, containsAll(<String>['Project', 'Book', 'Meeting note']));
    final relations = {
      for (final m in metas.where(isRelationObject))
        m.details['uniqueKey']: double.parse(
          m.details['relationFormat']!,
        ).toInt(),
    };
    expect(relations, <String, int>{
      'status': RelationFormat.status.value,
      'tags': RelationFormat.tag.value,
      'due-date': RelationFormat.date.value,
      'author': RelationFormat.longtext.value,
      'reading-status': RelationFormat.status.value,
      'project': RelationFormat.object.value,
    });
    final statusOptions = {
      for (final m in metas.where(
        (m) =>
            m.types.contains('ot-relationOption') &&
            m.details['relationKey'] == 'status',
      ))
        m.displayName: m.details['relationOptionColor'],
    };
    expect(statusOptions, <String, String>{
      'Planning': 'yellow',
      'Active': 'blue',
      'Done': 'lime',
    });

    // Collections of typed objects, in order.
    List<String> members(String name) => named(name).collectionMemberIds
        .map((id) => metas.singleWhere((m) => m.id == id).displayName)
        .toList();
    expect(members('Projects'), <String>[
      'Run my own sync server',
      'Weekend on the coast',
      'Learn to bake bread',
      'Fix the garden fence',
    ]);
    expect(members('Reading list'), <String>[
      'The Patient Loaf',
      'Small Rooms, Good Light',
      'A Field Guide to Coastal Birds',
      'The Long Way Round the Lake',
    ]);
    expect(named('Run my own sync server').types, <String>['project']);
    expect(friendlyObjectType(named('The Patient Loaf')), 'Book');

    final server = await valuesOf('Run my own sync server');
    expect(server['status']!.statusName, 'Active');
    expect(server['status']!.statusColor, 'blue');
    expect(server['tags']!.tagOptions.map((o) => o.name), <String>[
      'Self-hosting',
    ]);
    final bread = await valuesOf('Learn to bake bread');
    expect(bread['tags']!.tagOptions.map((o) => o.name), <String>[
      'Learning',
      'Home',
    ]);
    final trip = await valuesOf('Weekend on the coast');
    expect(
      trip['due-date']!.dateValue,
      DateTime.utc(2027, 5, 14).millisecondsSinceEpoch ~/ 1000,
    );
    final loaf = await valuesOf('The Patient Loaf');
    expect(loaf['author']!.stringValue, 'Mara Linden');
    expect(loaf['reading-status']!.statusName, 'Reading');
    // The bookkeeping details stay out of the property list.
    expect(
      (await valuesOf('Start here')).keys,
      isNot(contains('_manytypeGuestDemo')),
    );

    // A template, and a note made from it with its lines filled in.
    final template = named('Meeting notes');
    expect(template.types, contains('ot-template'));
    expect(isPageObject(template), isFalse);
    final note = named('Weekly check-in');
    expect(note.details['sourceObject'], template.id);
    expect(note.types, contains('meeting-note'));
    expect(friendlyObjectType(note), 'Meeting note');
    final noteBlocks = await blocksOf('Weekly check-in');
    expect(noteBlocks.where((b) => !b.isDivider && b.text.isEmpty), isEmpty);
    expect(noteBlocks.map((b) => b.text), <String>[
      'Agenda',
      'Budget for the coast weekend',
      'Who books the room',
      'Decisions',
      'Keep it to two nights and travel by train',
      'Action items',
      'Book the train tickets',
      'Look up tide times',
    ]);
    expect(
      noteBlocks.singleWhere((b) => b.text == 'Book the train tickets').checked,
      isTrue,
    );
    expect(
      (await valuesOf('Weekly check-in'))['project']!.objectIdValue,
      named('Weekend on the coast').id,
    );

    // Links between objects, including ones to objects made later.
    final startBlocks = await blocksOf('Start here');
    final collectionsLine = startBlocks.singleWhere(
      (b) => b.text.startsWith('A collection is'),
    );
    expect(collectionsLine.links.map((l) => l.objectId), <String>[
      named('Projects').id,
      named('Reading list').id,
    ]);
    final dataToggle = startBlocks.singleWhere(
      (b) => b.text == 'Where is my data?',
    );
    expect(dataToggle.style, Block_Content_Text_Style.Toggle);
    final nested = startBlocks.singleWhere((b) => b.parentId == dataToggle.id);
    expect(nested.links.single.objectId, named('Run my own sync server').id);
    expect(startBlocks.where((b) => b.isDivider), hasLength(1));
    expect(
      startBlocks.where((b) => b.style == Block_Content_Text_Style.Header2),
      hasLength(5),
    );

    // Every command on the self-hosting page is in the server's runbook or
    // its service file, character for character.
    final deploy =
        '${Directory.current.path}/../../rust/manytype_server/deploy';
    final shipped =
        '${File('$deploy/RUNBOOK.md').readAsStringSync()}\n'
        '${File('$deploy/manytype-server.service').readAsStringSync()}';
    final code = (await blocksOf(
      'Run my own sync server',
    )).where((b) => b.style == Block_Content_Text_Style.Code).toList();
    expect(code, hasLength(9));
    for (final block in code) {
      for (final line in block.text.split('\n')) {
        expect(shipped, contains(line), reason: line);
      }
    }
    for (final command in <String>[
      'cargo build',
      'check-config',
      ' serve ',
      ' backup ',
      ' restore ',
    ]) {
      expect(
        code.any((b) => b.text.contains(command)),
        isTrue,
        reason: command,
      );
    }

    // A second run finds it finished and writes nothing.
    final steps = <String>[];
    account.observer = steps.add;
    expect(await account.seed(), landingId);
    expect(steps, isEmpty);
  });

  test('an interrupted v2 seed finishes on the next launch with the same '
      'result', () async {
    final steps = <String>[];
    account.observer = steps.add;
    await account.seed();
    final expected = await _describe(account);
    await account.close();

    // Stop before the first write of each kind, and in the places where a
    // half-made object is hardest to recognise.
    final stops = <int>{};
    final seen = <String>{};
    for (var i = 0; i < steps.length; i++) {
      final kind = steps[i].split(' ').first;
      if (seen.add(kind)) stops.add(i);
    }
    stops
      ..add(steps.indexOf('fill meeting-check-in'))
      ..add(steps.indexOf('create meeting-check-in'))
      ..add(steps.lastIndexOf('block project-sync-server'))
      ..add(steps.length ~/ 2)
      ..add(steps.length - 1);
    expect(stops, isNot(contains(-1)));

    for (final stop in stops.toList()..sort()) {
      account = await _Account.open();
      var count = 0;
      account.observer = (step) {
        if (count++ == stop) throw _Interrupted(step);
      };
      await expectLater(account.seed(), throwsA(isA<_Interrupted>()));
      final metas = await account.list();
      expect(
        metas.where((m) => m.details[demoWorkspaceMarkerKey] != null),
        isEmpty,
        reason: 'stopped at ${steps[stop]}',
      );

      final resumed = <String>[];
      account.observer = resumed.add;
      final landingId = await account.seed();
      expect(
        await _describe(account),
        expected,
        reason: 'stopped at write $stop, ${steps[stop]}',
      );
      // A part stopped half way was rolled back and is redone; the parts
      // before it are not.
      expect(
        resumed.length,
        greaterThanOrEqualTo(steps.length - stop),
        reason: 'stopped at ${steps[stop]}',
      );
      if (stop > steps.indexOf('create start-here')) {
        expect(
          resumed.length,
          lessThan(steps.length),
          reason: 'the resumed run redid the schema, stopped at ${steps[stop]}',
        );
      }
      expect(
        (await account.list()).singleWhere((m) => m.id == landingId).name,
        'Start here',
      );
      await account.close();
    }
    account = await _Account.open();
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('an account with the finished v1 page gets nothing new', () async {
    final controller = account.container.read(objectsControllerProvider);
    final page = await controller.create(demoTemplatePageTitle);
    await controller.insertBlock(page!.objectId, text: demoTemplateIntroText);
    await controller.editRelation(
      page.objectId,
      relationKey: demoTemplateMarkerKey,
      stringValue: demoTemplateMarkerValue,
    );
    // The owner has since renamed it and written their own page.
    await controller.editBlock(
      page.objectId,
      blockId: 'title',
      setText: 'My notes',
    );
    await controller.create('Shopping');
    final before = await _describe(account);

    final steps = <String>[];
    account.observer = steps.add;
    expect(await account.seed(), page.objectId);

    expect(steps, isEmpty);
    expect(await _describe(account), before);
    final metas = await account.list();
    expect(metas.where(isTypeObject), isEmpty);
    expect(metas.where((m) => m.displayName == 'Start here'), isEmpty);
  });

  test('a v1 seed that stopped part way is finished as v1', () async {
    final controller = account.container.read(objectsControllerProvider);
    final partial = await controller.create(demoTemplatePageTitle);

    expect(await account.seed(), partial!.objectId);

    final metas = await account.list();
    expect(
      metas
          .singleWhere((m) => m.id == partial.objectId)
          .details[demoTemplateMarkerKey],
      demoTemplateMarkerValue,
    );
    expect(metas.where((m) => m.displayName == 'Start here'), isEmpty);
  });
}
