@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:manytype_protocol/models.dart'
    show Block_Content_Text_Style, RelationFormat;
import 'package:manyui/manyui.dart';

import 'package:manytype/src/home/object_detail.dart';
import 'package:manytype/src/state/objects_providers.dart';
import 'package:manytype/src/state/sync_controller.dart';
import 'package:manytype/src/theme.dart';

void main() {
  late Directory tempBase;
  late Map<String, List<ReplayedBlockView>> blocksById;
  late List<String> saves;
  late Completer<void> insertGate;
  late List<String> inserts;
  late List<ObjectMeta> objects;
  late ReplayedObjectRelations? relations;
  late ProviderContainer container;

  setUp(() async {
    tempBase = await Directory.systemTemp.createTemp(
      'manytype_object_detail_test',
    );
    AccountRegistry.testBaseDirOverride = tempBase.path;
    CliConfig.testConfigDirOverride = tempBase.path;
    blocksById = <String, List<ReplayedBlockView>>{};
    saves = <String>[];
    insertGate = Completer<void>();
    inserts = <String>[];
    objects = <ObjectMeta>[];
    relations = null;
    container = ProviderContainer(
      overrides: <Override>[
        objectBlocksProvider.overrideWith(
          (ref, objectId) async => ReplayedObjectBlocks(
            objectId: objectId,
            smartBlockType: 0,
            blocks: blocksById[objectId] ?? const <ReplayedBlockView>[],
          ),
        ),
        objectsProvider.overrideWith((ref, spaceId) async => objects),
        objectRelationsProvider.overrideWith(
          (ref, objectId) async => relations,
        ),
        objectBlockTextSaverProvider.overrideWithValue((
          objectId,
          blockId,
          value,
        ) async {
          saves.add('$objectId/$blockId=$value');
        }),
        objectsControllerProvider.overrideWith(
          (ref) => _GatedObjectsController(ref, insertGate.future, inserts),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    AccountRegistry.testBaseDirOverride = null;
    CliConfig.testConfigDirOverride = null;
    await tempBase.delete(recursive: true);
  });

  ReplayedBlockView title(String text) => ReplayedBlockView(
    id: 'title',
    style: Block_Content_Text_Style.Paragraph,
    text: text,
  );

  Future<void> pumpDetail(
    WidgetTester tester,
    ValueNotifier<String> selected,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MWidgetsApp(
          theme: manyTypeLightTheme(),
          home: ValueListenableBuilder<String>(
            valueListenable: selected,
            builder: (context, objectId, _) =>
                ObjectDetailView(objectId: objectId, spaceId: 'space'),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('a reused detail view saves title edits to its current object', (
    tester,
  ) async {
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    blocksById['b'] = <ReplayedBlockView>[title('Page B')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    selected.value = 'b';
    await tester.pump();
    await tester.pump();
    selected.value = 'a';
    await tester.pump();

    final field = find.byType(EditableText).first;
    expect(tester.widget<EditableText>(field).controller.text, 'Page A');
    await tester.enterText(field, 'Renamed A');
    await tester.pump();
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await tester.pump();

    expect(saves, <String>['a/title=Renamed A']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a refreshed checkbox block updates the checkbox', (
    tester,
  ) async {
    ReplayedBlockView task(bool checked) => ReplayedBlockView(
      id: 'task',
      style: Block_Content_Text_Style.Checkbox,
      text: 'Task',
      checked: checked,
    );
    blocksById['a'] = <ReplayedBlockView>[title('Page A'), task(true)];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    MCheckbox checkbox() => tester.widget<MCheckbox>(find.byType(MCheckbox));
    expect(checkbox().controller!.value, isTrue);

    blocksById['a'] = <ReplayedBlockView>[title('Page A'), task(false)];
    container.invalidate(objectBlocksProvider('a'));
    await tester.pump();
    await tester.pump();

    expect(checkbox().controller!.value, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('each run of numbered-list blocks counts from 1', (tester) async {
    ReplayedBlockView block(String id, Block_Content_Text_Style style) =>
        ReplayedBlockView(id: id, style: style, text: id);
    const paragraph = Block_Content_Text_Style.Paragraph;
    const numbered = Block_Content_Text_Style.Numbered;
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      block('intro', paragraph),
      block('one', numbered),
      block('two', numbered),
      block('three', numbered),
      block('aside', Block_Content_Text_Style.Quote),
      block('again', numbered),
      block('more', numbered),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    final markers = tester
        .widgetList<Text>(find.byType(Text))
        .map((text) => text.data)
        .whereType<String>()
        .where((data) => RegExp(r'^\d+\.$').hasMatch(data))
        .toList();
    expect(markers, <String>['1.', '2.', '3.', '1.', '2.']);
    // The number reaches screen readers through the item's own label.
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(find.bySemanticsLabel('List item 3'), findsOneWidget);
    expect(find.bySemanticsLabel('List item 2'), findsNWidgets(2));
    expect(find.bySemanticsLabel('Quote'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp(r'^\d+\.$')), findsNothing);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('headings and bulleted lists can be added and are shown', (
    tester,
  ) async {
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      const ReplayedBlockView(
        id: 'h',
        style: Block_Content_Text_Style.Header2,
        text: 'Section',
      ),
      const ReplayedBlockView(
        id: 'b',
        style: Block_Content_Text_Style.Marked,
        text: 'Point',
      ),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    expect(find.text('\u2022'), findsOneWidget);
    final semantics = tester.ensureSemantics();
    await tester.pump();
    expect(find.bySemanticsLabel('Heading'), findsOneWidget);
    expect(find.bySemanticsLabel('List item'), findsOneWidget);
    semantics.dispose();

    await tester.tap(find.text('Add block'));
    await tester.pumpAndSettle();
    final picker = tester.widget<MSelect<NewBlockKind>>(
      find.byType(MSelect<NewBlockKind>),
    );
    expect(
      picker.items.map((item) => item.label),
      containsAllInOrder(<String>['Text', 'Heading', 'Bulleted list']),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a chosen relation does not ask for a key or a format', (
    tester,
  ) async {
    objects = <ObjectMeta>[
      ObjectMeta(
        id: 'rel-done',
        name: 'Done',
        types: const <String>['ot-relation'],
        details: const <String, String>{
          'uniqueKey': 'done',
          'relationFormat': '6',
        },
      ),
    ];
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await tester.tap(find.text('Properties'));
    await tester.pumpAndSettle();

    Finder field(String label) => find.byWidgetPredicate(
      (widget) => widget is MTextField && widget.semanticLabel == label,
    );
    expect(field('Property key'), findsOneWidget);

    await tester.ensureVisible(find.byType(MSelect<ObjectMeta?>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(MSelect<ObjectMeta?>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done').last);
    await tester.pumpAndSettle();

    expect(field('Property key'), findsNothing);
    expect(find.text('Format'), findsNothing);
    expect(find.byType(MCheckbox), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('delete names what it deletes and mentions sync only if '
      'the workspace syncs', (tester) async {
    objects = <ObjectMeta>[
      ObjectMeta(id: 'a', name: 'Page A', types: const <String>['ot-page']),
    ];
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);

    final root = container;
    addTearDown(() => container = root);
    for (final canSync in <bool>[false, true]) {
      final child = ProviderContainer(
        parent: root,
        overrides: <Override>[
          nativeSyncSupportedProvider.overrideWithValue(canSync),
        ],
      );
      addTearDown(child.dispose);
      container = child;
      await pumpDetail(tester, selected);
      await tester.tap(find.bySemanticsLabel('Delete page'));
      await tester.pumpAndSettle();
      expect(find.text('Delete "Page A"?'), findsOneWidget);
      expect(find.textContaining('cannot be undone'), findsOneWidget);
      expect(
        find.textContaining('next time you sync'),
        canSync ? findsOneWidget : findsNothing,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('a relation shows its name field apart from its key and '
      'format', (tester) async {
    objects = <ObjectMeta>[
      ObjectMeta(
        id: 'a',
        name: 'Status',
        types: const <String>['ot-relation'],
        details: const <String, String>{
          'uniqueKey': 'status',
          'relationFormat': '0',
        },
      ),
    ];
    blocksById['a'] = <ReplayedBlockView>[title('Status')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    final semantics = tester.ensureSemantics();
    await pumpDetail(tester, selected);

    // The format the New relation dialog calls Text.
    expect(find.text('Text'), findsOneWidget);
    expect(find.text('Long text'), findsNothing);
    final nameField = find.byWidgetPredicate(
      (widget) =>
          widget is MTextField && widget.semanticLabel == 'Relation name',
    );
    expect(tester.getSemantics(nameField).label, 'Relation name');
    semantics.dispose();
  });

  testWidgets('narrow property rows start at the left edge', (tester) async {
    relations = const ReplayedObjectRelations(
      objectId: 'a',
      relations: <ReplayedRelationView>[
        ReplayedRelationView(
          key: 'status',
          format: RelationFormat.shorttext,
          stringValue: 'Finished',
        ),
      ],
    );
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await tester.binding.setSurfaceSize(const Size(360, 900));
    await tester.pump();
    await tester.tap(find.text('Properties'));
    await tester.pumpAndSettle();

    final left = tester.getTopLeft(find.text('Add property').first).dx;
    expect(tester.getTopLeft(find.text('Status')).dx, left);
    expect(tester.getTopLeft(find.text('Finished')).dx, left);
    expect(tester.takeException(), isNull);
  });

  test('numberedListPositions restarts after any other block', () {
    ReplayedBlockView block(Block_Content_Text_Style style) =>
        ReplayedBlockView(id: '$style', style: style, text: '');
    const n = Block_Content_Text_Style.Numbered;
    const p = Block_Content_Text_Style.Paragraph;
    const c = Block_Content_Text_Style.Checkbox;
    expect(
      numberedListPositions(<ReplayedBlockView>[
        block(n),
        block(p),
        block(n),
        block(n),
        block(c),
        block(n),
      ]),
      <int?>[1, null, 1, 2, null, 1],
    );
    expect(numberedListPositions(const <ReplayedBlockView>[]), isEmpty);
  });

  testWidgets('the add block composer shows the kind it will insert', (
    tester,
  ) async {
    // Completed inside the test zone, so inserts finish under fake async.
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    Finder newBlockField() => find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is MTextField && widget.semanticLabel == 'New block text',
      ),
      matching: find.byType(EditableText),
    );

    await tester.tap(find.text('Add block'));
    await tester.pumpAndSettle();
    await tester.enterText(newBlockField(), 'Passports');
    await tester.ensureVisible(find.byType(MSelect<NewBlockKind>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(MSelect<NewBlockKind>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Numbered list').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(inserts, <String>['numbered:Passports']);

    await tester.tap(find.text('Add block'));
    await tester.pumpAndSettle();
    final picker = tester.widget<MSelect<NewBlockKind>>(
      find.byType(MSelect<NewBlockKind>),
    );
    expect(picker.initialValue, NewBlockKind.numbered);
    await tester.enterText(newBlockField(), 'Chargers');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(inserts, <String>['numbered:Passports', 'numbered:Chargers']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a block can be removed with its button or with Backspace', (
    tester,
  ) async {
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      const ReplayedBlockView(
        id: 'kept',
        style: Block_Content_Text_Style.Paragraph,
        text: 'Kept',
      ),
      const ReplayedBlockView(
        id: 'empty',
        style: Block_Content_Text_Style.Numbered,
        text: '',
      ),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    // One button per block; the title has none.
    final removeButtons = find.byWidgetPredicate(
      (widget) => widget is MIconButton && widget.label == 'Remove block',
    );
    expect(removeButtons, findsNWidgets(2));
    await tester.tap(removeButtons.first);
    await tester.pump();
    expect(inserts, <String>['removed:a/kept']);

    // Backspace in a block that has text edits the text.
    final fields = find.byType(EditableText);
    await tester.tap(fields.at(1));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(inserts, <String>['removed:a/kept']);

    await tester.tap(fields.at(2));
    await tester.pump();
    final above = tester.widget<EditableText>(fields.at(1)).focusNode;
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pump();
    expect(inserts, <String>['removed:a/kept', 'removed:a/empty']);
    // The caret moves to the block above, not out of the document.
    expect(FocusManager.instance.primaryFocus, above);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a block insert that finishes after the page closes is ignored', (
    tester,
  ) async {
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    await tester.tap(find.text('Add block'));
    await tester.pump();
    await tester.enterText(
      find.descendant(
        of: find.byWidgetPredicate(
          (widget) =>
              widget is MTextField && widget.semanticLabel == 'New block text',
        ),
        matching: find.byType(EditableText),
      ),
      'Late block',
    );
    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(find.text('Adding...'), findsOneWidget);

    selected.value = 'b';
    await tester.pump();
    await tester.pump();
    insertGate.complete();
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}

class _GatedObjectsController extends ObjectsController {
  _GatedObjectsController(super.ref, this._gate, this._inserts);

  final Future<void> _gate;
  final List<String> _inserts;

  @override
  Future<InsertBlockResult?> insertBlock(
    String objectId, {
    required String text,
    NewBlockKind kind = NewBlockKind.text,
  }) async {
    await _gate;
    _inserts.add('${kind.name}:$text');
    return null;
  }

  @override
  Future<RemoveBlockResult?> removeBlock(
    String objectId, {
    required String blockId,
  }) async {
    _inserts.add('removed:$objectId/$blockId');
    return null;
  }
}
