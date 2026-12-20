@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart'
    show LogicalKeyboardKey, TextInputAction, TextInputType;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:manytype_protocol/models.dart'
    show Block_Content_Text_Style, Block_Position, RelationFormat;
import 'package:manyui/manyui.dart';

import 'package:manytype/src/home/link_opener.dart';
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
  late List<String> opened;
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
    opened = <String>[];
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
        linkOpenerProvider.overrideWithValue((url) async {
          opened.add(url);
          return true;
        }),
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
          (ref) => _GatedObjectsController(
            ref,
            insertGate.future,
            inserts,
            blocksById: blocksById,
          ),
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

  ObjectMeta option(String id, String name, String key) => ObjectMeta(
    id: id,
    name: name,
    types: const <String>['ot-relationOption'],
    details: <String, String>{'relationKey': key, 'color': 'grey'},
  );

  Finder iconLabelled(String label) => find.byWidgetPredicate(
    (widget) => widget is MIconButton && widget.label == label,
  );

  Future<void> openProperties(WidgetTester tester) async {
    await tester.tap(find.text('Properties'));
    await tester.pumpAndSettle();
  }

  testWidgets('a property value can be edited and removed', (tester) async {
    relations = const ReplayedObjectRelations(
      objectId: 'a',
      relations: <ReplayedRelationView>[
        ReplayedRelationView(
          key: 'shelf',
          format: RelationFormat.shorttext,
          stringValue: 'Top',
        ),
      ],
    );
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await openProperties(tester);

    await tester.tap(iconLabelled('Edit Shelf'));
    await tester.pumpAndSettle();
    final input = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is MTextField && widget.semanticLabel == 'Property value',
      ),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(input.first).controller.text, 'Top');
    await tester.enterText(input.first, 'Bottom');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(inserts, <String>['set:shelf=Bottom']);
    expect(find.text('Save'), findsNothing);

    await tester.tap(iconLabelled('Remove Shelf'));
    await tester.pumpAndSettle();
    expect(inserts.last, 'unset:shelf');
    expect(tester.takeException(), isNull);
  });

  testWidgets('adding a property never writes over one the page has', (
    tester,
  ) async {
    relations = const ReplayedObjectRelations(
      objectId: 'a',
      relations: <ReplayedRelationView>[
        ReplayedRelationView(
          key: 'shelf',
          format: RelationFormat.shorttext,
          stringValue: 'Top',
        ),
      ],
    );
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await openProperties(tester);

    Finder input(String label) => find.descendant(
      of: find.byWidgetPredicate(
        (widget) => widget is MTextField && widget.semanticLabel == label,
      ),
      matching: find.byType(EditableText),
    );
    await tester.enterText(input('Property key'), 'shelf');
    await tester.enterText(input('Property value').last, 'Bottom');
    await tester.ensureVisible(find.text('Add property').last);
    await tester.tap(find.text('Add property').last);
    await tester.pumpAndSettle();

    expect(inserts, isEmpty);
    expect(find.text('This page already has Shelf.'), findsOneWidget);
  });

  testWidgets('a status value is chosen from the relation options', (
    tester,
  ) async {
    objects = <ObjectMeta>[
      option('o1', 'Draft', 'stage'),
      option('o2', 'Review', 'stage'),
      option('x', 'Elsewhere', 'other'),
    ];
    relations = const ReplayedObjectRelations(
      objectId: 'a',
      relations: <ReplayedRelationView>[
        ReplayedRelationView(
          key: 'stage',
          format: RelationFormat.status,
          statusOptionId: 'o1',
          statusName: 'Draft',
        ),
      ],
    );
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await openProperties(tester);

    await tester.tap(iconLabelled('Edit Stage'));
    await tester.pumpAndSettle();
    final picker = find.byWidgetPredicate(
      (widget) =>
          widget is MSelect<String?> &&
          widget.semanticLabel == 'Property status value',
    );
    await tester.ensureVisible(picker);
    await tester.pumpAndSettle();
    await tester.tap(picker);
    await tester.pumpAndSettle();
    expect(find.text('Elsewhere'), findsNothing);
    await tester.tap(find.text('Review').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(inserts, <String>['set:stage=o2']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tag values are checked from the options, and a new option '
      'can be added and picked at once', (tester) async {
    objects = <ObjectMeta>[
      option('t1', 'Urgent', 'labels'),
      option('t2', 'Later', 'labels'),
    ];
    relations = const ReplayedObjectRelations(
      objectId: 'a',
      relations: <ReplayedRelationView>[
        ReplayedRelationView(
          key: 'labels',
          format: RelationFormat.tag,
          tagOptions: <ReplayedTagOption>[
            ReplayedTagOption(optionId: 't1', name: 'Urgent'),
          ],
        ),
      ],
    );
    blocksById['a'] = <ReplayedBlockView>[title('Page A')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await openProperties(tester);

    await tester.tap(iconLabelled('Edit Labels'));
    await tester.pumpAndSettle();
    MCheckbox box(String name) => tester.widget<MCheckbox>(
      find.byWidgetPredicate(
        (widget) => widget is MCheckbox && widget.semanticLabel == name,
      ),
    );
    expect(box('Urgent').initialValue, isTrue);
    expect(box('Later').initialValue, isFalse);
    await tester.tap(
      find.byWidgetPredicate(
        (widget) => widget is MCheckbox && widget.semanticLabel == 'Later',
      ),
    );
    await tester.pumpAndSettle();

    final newOption = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is MTextField && widget.semanticLabel == 'New option name',
      ),
      matching: find.byType(EditableText),
    );
    await tester.enterText(newOption.first, 'Someday');
    await tester.tap(find.text('Add option').first);
    await tester.pumpAndSettle();
    expect(inserts, <String>['option:labels=Someday']);

    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(inserts.last, 'set:labels=t1+t2+opt-new');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a status relation page edits its options', (tester) async {
    objects = <ObjectMeta>[
      ObjectMeta(
        id: 'a',
        name: 'Stage',
        types: const <String>['ot-relation'],
        details: <String, String>{
          'uniqueKey': 'stage',
          'relationFormat': '${RelationFormat.status.value}',
        },
      ),
      option('o1', 'Draft', 'stage'),
    ];
    blocksById['a'] = <ReplayedBlockView>[title('Stage')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    expect(find.text('Options'), findsOneWidget);
    final name = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is MTextField && widget.semanticLabel == 'Option name',
      ),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(name).controller.text, 'Draft');
    await tester.enterText(name, 'Outline');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(inserts, <String>['option-edit:o1=Outline']);

    await tester.tap(iconLabelled('Remove Draft'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove').last);
    await tester.pumpAndSettle();
    expect(inserts.last, 'option-delete:o1');

    final newOption = find.descendant(
      of: find.byWidgetPredicate(
        (widget) =>
            widget is MTextField && widget.semanticLabel == 'New option name',
      ),
      matching: find.byType(EditableText),
    );
    await tester.enterText(newOption, 'Final');
    await tester.tap(find.text('Add option'));
    await tester.pumpAndSettle();
    expect(inserts.last, 'option:stage=Final');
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

  testWidgets('a type lists its objects without repeating the type', (
    tester,
  ) async {
    objects = <ObjectMeta>[
      ObjectMeta(
        id: 'type',
        name: 'Project',
        types: const <String>['ot-objectType'],
        details: const <String, String>{'uniqueKey': 'ot-project'},
      ),
      ObjectMeta(
        id: 'page',
        name: 'Fix the fence',
        types: const <String>['ot-project'],
      ),
    ];
    blocksById['type'] = <ReplayedBlockView>[title('Project')];
    final selected = ValueNotifier<String>('type');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    expect(find.text('Objects of this type'), findsOneWidget);
    expect(find.text('Fix the fence'), findsOneWidget);
    // Every row would carry the same page icon, which says nothing.
    expect(
      find.descendant(of: find.byType(MListTile), matching: find.byType(MIcon)),
      findsNothing,
    );
    // Only the title says Project; the row under it does not.
    expect(
      find.descendant(
        of: find.byType(MListTile),
        matching: find.text('Project'),
      ),
      findsNothing,
    );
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
    expect(inserts.where((i) => !i.startsWith('at:')), <String>[
      'numbered:Passports',
    ]);

    await tester.tap(find.text('Add block'));
    await tester.pumpAndSettle();
    final picker = tester.widget<MSelect<NewBlockKind>>(
      find.byType(MSelect<NewBlockKind>),
    );
    expect(picker.initialValue, NewBlockKind.numbered);
    await tester.enterText(newBlockField(), 'Chargers');
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();

    expect(inserts.where((i) => !i.startsWith('at:')), <String>[
      'numbered:Passports',
      'numbered:Chargers',
    ]);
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

  ReplayedBlockView para(
    String id,
    String text, {
    Block_Content_Text_Style style = Block_Content_Text_Style.Paragraph,
    String? parentId,
    int depth = 0,
    List<ReplayedLink> links = const <ReplayedLink>[],
  }) => ReplayedBlockView(
    id: id,
    style: style,
    text: text,
    parentId: parentId,
    depth: depth,
    links: links,
  );

  Finder fieldLabelled(String label) => find.descendant(
    of: find.byWidgetPredicate(
      (widget) => widget is MTextField && widget.semanticLabel == label,
    ),
    matching: find.byType(EditableText),
  );

  Finder iconButton(String label) => find.byWidgetPredicate(
    (widget) => widget is MIconButton && widget.label == label,
  );

  EditableText editable(WidgetTester tester, String text) => tester
      .widgetList<EditableText>(find.byType(EditableText))
      .firstWhere((field) => field.controller.text == text);

  testWidgets('a toggle shows and hides the blocks inside it', (tester) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('t', 'Seeds', style: Block_Content_Text_Style.Toggle),
      para('c', 'Beans', parentId: 't', depth: 1),
      para('e', 'Empty', style: Block_Content_Text_Style.Toggle),
      para('after', 'After'),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    expect(find.text('Beans'), findsNothing);
    await tester.tap(iconButton('Expand "Seeds"'));
    await tester.pumpAndSettle();
    expect(find.text('Beans'), findsOneWidget);
    // Nested under the toggle's text, past its button.
    expect(
      tester.getTopLeft(find.text('Beans')).dx,
      closeTo(tester.getTopLeft(find.text('Seeds')).dx, 4),
    );
    await tester.tap(iconButton('Collapse "Seeds"'));
    await tester.pumpAndSettle();
    expect(find.text('Beans'), findsNothing);

    // An open toggle with nothing inside offers to add a block there.
    await tester.tap(iconButton('Expand "Empty"'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add a block inside'));
    await tester.pumpAndSettle();
    expect(inserts, <String>['text:', 'at:Inner:e']);
    expect(FocusManager.instance.primaryFocus, editable(tester, '').focusNode);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Enter starts a block below of a sensible kind', (tester) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('p', 'Hello world'),
      para('n', 'Prune', style: Block_Content_Text_Style.Numbered),
      para('x', '', style: Block_Content_Text_Style.Marked),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    // Enter in the middle of a paragraph splits it at the caret.
    await tester.tap(fieldLabelled('Text').first);
    await tester.pump();
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'Hello world',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(saves, <String>['a/p=Hello']);
    expect(inserts, <String>['text: world', 'at:Bottom:p']);
    final created = editable(tester, ' world');
    expect(FocusManager.instance.primaryFocus, created.focusNode);
    expect(
      created.controller.selection,
      const TextSelection.collapsed(offset: 0),
    );

    // A list item continues the list.
    inserts.clear();
    await tester.tap(fieldLabelled('List item 1'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inserts, <String>['numbered:', 'at:Bottom:n']);

    // Enter on an empty list item ends the list instead, and the caret
    // stays in it.
    inserts.clear();
    await tester.tap(fieldLabelled('List item'));
    await tester.pump();
    final item = FocusManager.instance.primaryFocus;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inserts, <String>['style:x=Paragraph']);
    expect(fieldLabelled('List item'), findsNothing);
    expect(FocusManager.instance.primaryFocus, item);

    // Shift+Enter is a line break, not a new block. Body blocks take
    // multi-line input (a textarea on the web) for it; the title does not.
    expect(
      tester.widget<EditableText>(fieldLabelled('Text').first).keyboardType,
      TextInputType.multiline,
    );
    expect(
      tester.widget<EditableText>(fieldLabelled('Page title')).keyboardType,
      TextInputType.text,
    );
    inserts.clear();
    await tester.tap(fieldLabelled('Text').first);
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pumpAndSettle();
    expect(inserts, isEmpty);

    // Enter in the title starts a block at the top of the page.
    await tester.tap(fieldLabelled('Page title'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inserts, <String>['text:', 'at:Top:p']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a block from Enter takes typing before its write finishes', (
    tester,
  ) async {
    // Made inside the test zone, so completing it resolves under fake async.
    insertGate = Completer<void>();
    blocksById['a'] = <ReplayedBlockView>[title('Page A'), para('p', 'One')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    await tester.tap(fieldLabelled('Text'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    // The write is still waiting on the gate, and the block is there.
    expect(inserts, isEmpty);
    expect(fieldLabelled('Text'), findsNWidgets(2));
    final created = tester.widgetList<EditableText>(fieldLabelled('Text')).last;
    expect(FocusManager.instance.primaryFocus, created.focusNode);
    tester.testTextInput.enterText('Two');
    await tester.pump();

    insertGate.complete();
    await tester.pumpAndSettle();
    expect(inserts.first, 'text:');
    // The replayed block is the same field, still focused, still typed in.
    expect(fieldLabelled('Text'), findsNWidgets(2));
    expect(FocusManager.instance.primaryFocus, created.focusNode);
    expect(editable(tester, 'Two').focusNode, created.focusNode);
    expect(tester.takeException(), isNull);
  });

  test('withPendingBlocks places a block where its write will', () {
    final blocks = <ReplayedBlockView>[
      para('a', 'A'),
      para('t', 'T', style: Block_Content_Text_Style.Toggle),
      para('c', 'C', parentId: 't', depth: 1),
      para('z', 'Z'),
    ];
    PendingBlock at(String id, String target, Block_Position position) =>
        PendingBlock(
          id: id,
          kind: NewBlockKind.text,
          text: '',
          targetId: target,
          position: position,
        );
    List<String> ids(List<PendingBlock> pending) => <String>[
      for (final b in withPendingBlocks(blocks, pending)) b.id,
    ];

    expect(ids([at('n', 't', Block_Position.Bottom)]), [
      'a',
      't',
      'c',
      'n',
      'z',
    ]);
    expect(ids([at('n', 't', Block_Position.Top)]), ['a', 'n', 't', 'c', 'z']);
    expect(ids([at('n', 't', Block_Position.InnerFirst)]), [
      'a',
      't',
      'n',
      'c',
      'z',
    ]);
    expect(ids([at('n', 'header', Block_Position.Inner)]), [
      'a',
      't',
      'c',
      'z',
      'n',
    ]);
    final inside = withPendingBlocks(blocks, [
      at('n', 't', Block_Position.Inner),
    ]);
    expect(inside[3].id, 'n');
    expect(inside[3].parentId, 't');
    expect(inside[3].depth, 1);
  });

  testWidgets('Enter in an open toggle starts the first block inside it', (
    tester,
  ) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('t', 'Seeds', style: Block_Content_Text_Style.Toggle),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    await tester.tap(fieldLabelled('Toggle'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inserts, <String>['toggle:', 'at:Bottom:t']);

    inserts.clear();
    await tester.tap(iconButton('Expand "Seeds"'));
    await tester.pumpAndSettle();
    await tester.tap(fieldLabelled('Toggle').first);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inserts, <String>['text:', 'at:InnerFirst:t']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('blocks move with their buttons and with Ctrl+Shift+arrows', (
    tester,
  ) async {
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('one', 'One'),
      para('two', 'Two'),
      para('three', 'Three'),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    MIconButton button(String label, int index) =>
        tester.widget<MIconButton>(iconButton(label).at(index));
    // The first block cannot move up and the last cannot move down.
    expect(button('Move block up', 0).onPressed, isNull);
    expect(button('Move block down', 2).onPressed, isNull);

    await tester.tap(iconButton('Move block down').first);
    await tester.pumpAndSettle();
    expect(inserts, <String>['moved:one:Bottom:two']);
    expect(
      tester.getTopLeft(find.text('Two')).dy,
      lessThan(tester.getTopLeft(find.text('One')).dy),
    );

    // The caret stays in the moved block.
    inserts.clear();
    await tester.tap(find.text('Three'));
    await tester.pump();
    final three = editable(tester, 'Three').focusNode;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(inserts, <String>['moved:three:Top:one']);
    expect(FocusManager.instance.primaryFocus, three);
    expect(tester.takeException(), isNull);
  });

  testWidgets('code blocks keep Enter for new lines and dividers take '
      'keyboard focus', (tester) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('code', 'print(1)', style: Block_Content_Text_Style.Code),
      const ReplayedBlockView(
        id: 'div',
        style: Block_Content_Text_Style.Paragraph,
        text: '',
        isDivider: true,
      ),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    final code = tester.widget<EditableText>(fieldLabelled('Code'));
    expect(
      code.style.fontFamily,
      MTheme.of(
        tester.element(fieldLabelled('Code')),
      ).typography.code.fontFamily,
    );
    await tester.tap(fieldLabelled('Code'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(inserts, isEmpty);
    // Ctrl+Enter leaves the code block for a new one below.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(inserts, <String>['text:', 'at:Bottom:code']);

    // The divider is one focusable line; Backspace removes it.
    inserts.clear();
    final line = find.descendant(
      of: find.bySemanticsLabel('Divider'),
      matching: find.byType(MDivider),
    );
    expect(tester.getSize(line).width, greaterThan(100));
    await tester.tap(find.bySemanticsLabel('Divider'));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.pumpAndSettle();
    expect(inserts, <String>['removed:a/div']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the composer adds a divider without asking for text', (
    tester,
  ) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[title('Page A'), para('p', 'One')];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    await tester.tap(find.text('Add block'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(MSelect<NewBlockKind>));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(MSelect<NewBlockKind>));
    await tester.pumpAndSettle();
    // The menu scrolls; Divider is last.
    await tester.ensureVisible(find.text('Divider').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Divider').last);
    await tester.pumpAndSettle();
    expect(fieldLabelled('New block text'), findsNothing);
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(inserts, <String>['divider:', 'at:Bottom:p']);
    // The composer opens on text again after a divider.
    await tester.tap(find.text('Add block'));
    await tester.pumpAndSettle();
    expect(fieldLabelled('New block text'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a link in block text reads as just the link', (tester) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para(
        'p',
        'Read the docs',
        links: const <ReplayedLink>[
          ReplayedLink(start: 9, end: 13, url: 'https://example.org/docs'),
        ],
      ),
      para('q', 'No links here'),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    final semantics = tester.ensureSemantics();

    // A block with a link keeps the same width for its text as one without.
    final fields = find.byWidgetPredicate(
      (widget) => widget is MTextField && widget.semanticLabel == 'Text',
    );
    expect(
      tester.getSize(fields.at(0)).width,
      tester.getSize(fields.at(1)).width,
    );

    Finder removeButton() => find.byWidgetPredicate(
      (w) => w is MIconButton && w.label == 'Remove link from docs',
    );
    bool removeShown() => tester
        .widget<Visibility>(
          find.ancestor(of: removeButton(), matching: find.byType(Visibility)),
        )
        .visible;

    // Reading: the link row holds only the link, and the remove button
    // waits with the other block controls, hidden until the block is
    // hovered or focused but still in the semantics tree.
    final linkRow = find.ancestor(
      of: find.text('Open docs'),
      matching: find.byType(Wrap),
    );
    expect(
      find.descendant(of: linkRow, matching: find.byType(MIconButton)),
      findsNothing,
    );
    expect(removeShown(), isFalse);
    expect(find.bySemanticsLabel('Remove link from docs'), findsOneWidget);

    await tester.tap(find.text('Open docs'));
    await tester.pumpAndSettle();
    expect(opened, <String>['https://example.org/docs']);

    // Editing: focus in the block shows the control beside the others.
    await tester.tap(fieldLabelled('Text').first);
    await tester.pump();
    expect(removeShown(), isTrue);
    await tester.tap(removeButton());
    await tester.pumpAndSettle();
    expect(inserts, <String>['link:p:9-13=null']);
    semantics.dispose();
    expect(tester.takeException(), isNull);
  });

  testWidgets('on a phone the remove-link control shows only while editing', (
    tester,
  ) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para(
        'p',
        'Read the docs',
        links: const <ReplayedLink>[
          ReplayedLink(start: 9, end: 13, url: 'https://example.org/docs'),
        ],
      ),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await tester.binding.setSurfaceSize(const Size(390, 900));
    await tester.pumpAndSettle();

    Finder removeButton() => find.byWidgetPredicate(
      (w) => w is MIconButton && w.label == 'Remove link from docs',
    );
    expect(find.text('Open docs'), findsOneWidget);
    expect(removeButton(), findsNothing);
    await tester.tap(fieldLabelled('Text'));
    await tester.pump();
    expect(removeButton(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl+K in a link offers to remove it', (tester) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para(
        'p',
        'Read the docs',
        links: const <ReplayedLink>[
          ReplayedLink(start: 9, end: 13, url: 'https://example.org/docs'),
        ],
      ),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    final field = fieldLabelled('Text');
    await tester.tap(field);
    await tester.pump();
    final editable = tester.state<EditableTextState>(field);
    editable.widget.controller.selection = const TextSelection.collapsed(
      offset: 11,
    );
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.text('Remove the link from "docs"?'), findsOneWidget);
    await tester.tap(find.text('Remove link'));
    await tester.pumpAndSettle();
    expect(inserts, <String>['link:p:9-13=null']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a page with no summary does not open on a wide gap', (
    tester,
  ) async {
    objects = <ObjectMeta>[
      ObjectMeta(id: 'a', name: 'Page A', types: const <String>['ot-page']),
    ];
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('p', 'First line'),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);
    await tester.pumpAndSettle();

    Finder box(String label) => find.byWidgetPredicate(
      (widget) => widget is MTextField && widget.semanticLabel == label,
    );
    final titleBottom = tester.getBottomLeft(box('Page title')).dy;
    final firstTop = tester.getTopLeft(box('Text')).dy;
    expect(firstTop - titleBottom, lessThanOrEqualTo(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Ctrl+K links the selected text to a web address', (
    tester,
  ) async {
    insertGate = Completer<void>()..complete();
    blocksById['a'] = <ReplayedBlockView>[
      title('Page A'),
      para('p', 'Read the docs'),
    ];
    final selected = ValueNotifier<String>('a');
    addTearDown(selected.dispose);
    await pumpDetail(tester, selected);

    Finder linkButton() => find.byWidgetPredicate(
      (w) => w is MIconButton && w.label == 'Link selected text',
    );
    final field = find
        .descendant(
          of: find.byType(MTextField),
          matching: find.byType(EditableText),
        )
        .at(1);
    await tester.tap(field);
    await tester.pump();
    // Nothing selected yet, so there is nothing to link.
    expect(linkButton(), findsNothing);
    tester.state<EditableTextState>(field).widget.controller.selection =
        const TextSelection(baseOffset: 9, extentOffset: 13);
    await tester.pump();
    expect(linkButton(), findsOneWidget);

    Future<void> linkWith(String address) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(find.text('Link "docs"'), findsOneWidget);
      // The address field takes the keyboard straight away.
      expect(
        tester
            .widget<EditableText>(fieldLabelled('Address'))
            .focusNode
            .hasFocus,
        isTrue,
      );
      await tester.enterText(fieldLabelled('Address'), address);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    Future<void> reselect() async {
      await tester.tap(field);
      await tester.pump();
      tester.state<EditableTextState>(field).widget.controller.selection =
          const TextSelection(baseOffset: 9, extentOffset: 13);
      await tester.pump();
    }

    // A script address is refused before anything is written.
    await linkWith('javascript:alert(1)');
    expect(inserts, isEmpty);
    expect(
      find.text(
        'Could not link that address. Use a web address such as '
        'example.org or an email address.',
      ),
      findsOneWidget,
    );

    await reselect();
    await linkWith('https://example.org/docs');
    expect(inserts, <String>['link:p:9-13=https://example.org/docs']);

    // A bare domain, typed over the pre-filled prefix, becomes https.
    inserts.clear();
    await reselect();
    await linkWith('example.org/docs');
    expect(inserts, <String>['link:p:9-13=https://example.org/docs']);
    expect(tester.takeException(), isNull);
  });

  test('hiddenBlockIds hides everything inside a collapsed toggle', () {
    final blocks = <ReplayedBlockView>[
      para('t', 'T', style: Block_Content_Text_Style.Toggle),
      para('a', 'A', parentId: 't', depth: 1),
      para(
        'u',
        'U',
        style: Block_Content_Text_Style.Toggle,
        parentId: 't',
        depth: 1,
      ),
      para('b', 'B', parentId: 'u', depth: 2),
      para('c', 'C'),
    ];
    expect(hiddenBlockIds(blocks, const <String>{}), {'a', 'u', 'b'});
    expect(hiddenBlockIds(blocks, const <String>{'t'}), {'b'});
    expect(hiddenBlockIds(blocks, const <String>{'t', 'u'}), isEmpty);
  });

  test('numberedListPositions counts per parent', () {
    const n = Block_Content_Text_Style.Numbered;
    final blocks = <ReplayedBlockView>[
      para('1', '', style: n),
      para('1a', '', style: n, parentId: '1', depth: 1),
      para('1b', '', style: n, parentId: '1', depth: 1),
      para('2', '', style: n),
    ];
    expect(numberedListPositions(blocks), <int?>[1, 1, 2, 2]);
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
  _GatedObjectsController(
    this._container,
    this._gate,
    this._inserts, {
    this.blocksById,
  }) : super(_container);

  final Ref _container;
  final Future<void> _gate;
  final List<String> _inserts;

  /// When set, inserts and moves also change these blocks, as the real
  /// replay would, and the block view refreshes.
  final Map<String, List<ReplayedBlockView>>? blocksById;
  var _nextId = 0;

  @override
  Future<InsertBlockResult?> insertBlock(
    String objectId, {
    required String text,
    NewBlockKind kind = NewBlockKind.text,
    String targetId = 'header',
    Block_Position position = Block_Position.Inner,
    String? blockId,
  }) async {
    await _gate;
    _inserts.add('${kind.name}:$text');
    _inserts.add('at:${position.name}:$targetId');
    final blocks = blocksById?[objectId];
    if (blocks == null) return null;
    final id = blockId ?? 'new-${++_nextId}';
    final target = blocks.indexWhere((b) => b.id == targetId);
    final style = switch (kind) {
      NewBlockKind.numbered => Block_Content_Text_Style.Numbered,
      NewBlockKind.bulleted => Block_Content_Text_Style.Marked,
      NewBlockKind.checkbox => Block_Content_Text_Style.Checkbox,
      NewBlockKind.toggle => Block_Content_Text_Style.Toggle,
      NewBlockKind.code => Block_Content_Text_Style.Code,
      _ => Block_Content_Text_Style.Paragraph,
    };
    ReplayedBlockView make(String? parentId, int depth) => ReplayedBlockView(
      id: id,
      style: style,
      text: text,
      parentId: parentId,
      depth: depth,
      isDivider: kind == NewBlockKind.divider,
      checked: kind == NewBlockKind.checkbox ? false : null,
    );
    if (target < 0) {
      blocks.add(make(null, 0));
    } else {
      final t = blocks[target];
      var end = target + 1;
      while (end < blocks.length && blocks[end].depth > t.depth) {
        end++;
      }
      switch (position) {
        case Block_Position.Top:
          blocks.insert(target, make(t.parentId, t.depth));
        case Block_Position.InnerFirst:
          blocks.insert(target + 1, make(t.id, t.depth + 1));
        case Block_Position.Inner:
          blocks.insert(end, make(t.id, t.depth + 1));
        default:
          blocks.insert(end, make(t.parentId, t.depth));
      }
    }
    _container.invalidate(objectBlocksProvider(objectId));
    return InsertBlockResult(objectId: objectId, blockId: id, changeId: 'c');
  }

  @override
  Future<MoveBlockResult?> moveBlock(
    String objectId, {
    required String blockId,
    required String targetId,
    required Block_Position position,
  }) async {
    _inserts.add('moved:$blockId:${position.name}:$targetId');
    final blocks = blocksById?[objectId];
    if (blocks == null) return null;
    final moving = blocks.firstWhere((b) => b.id == blockId);
    blocks.remove(moving);
    final target = blocks.indexWhere((b) => b.id == targetId);
    blocks.insert(position == Block_Position.Top ? target : target + 1, moving);
    _container.invalidate(objectBlocksProvider(objectId));
    return MoveBlockResult(objectId: objectId, blockId: blockId, changeId: 'c');
  }

  @override
  Future<EditOfflineResult?> setBlockLink(
    String objectId, {
    required String blockId,
    required int start,
    required int end,
    String? url,
  }) async {
    _inserts.add('link:$blockId:$start-$end=$url');
    return null;
  }

  @override
  Future<EditOfflineResult?> editBlock(
    String objectId, {
    required String blockId,
    String? setText,
    bool? setChecked,
    Block_Content_Text_Style? setStyle,
  }) async {
    if (setStyle != null) {
      _inserts.add('style:$blockId=${setStyle.name}');
      final blocks = blocksById?[objectId];
      final at = blocks?.indexWhere((b) => b.id == blockId) ?? -1;
      if (at >= 0) {
        final old = blocks![at];
        blocks[at] = ReplayedBlockView(
          id: old.id,
          style: setStyle,
          text: old.text,
          parentId: old.parentId,
          depth: old.depth,
        );
        _container.invalidate(objectBlocksProvider(objectId));
      }
      return null;
    }
    return super.editBlock(
      objectId,
      blockId: blockId,
      setText: setText,
      setChecked: setChecked,
    );
  }

  @override
  Future<EditRelationOfflineResult?> editRelation(
    String objectId, {
    required String relationKey,
    String? stringValue,
    List<String>? stringListValue,
    String? boolValue,
    String? dateValue,
    String? objectIdValue,
    String? status,
  }) async {
    final value =
        stringValue ??
        stringListValue?.join('+') ??
        boolValue ??
        dateValue ??
        objectIdValue ??
        status;
    _inserts.add('set:$relationKey=$value');
    return null;
  }

  @override
  Future<EditRelationOfflineResult?> removeRelationValue(
    String objectId, {
    required String relationKey,
  }) async {
    _inserts.add('unset:$relationKey');
    return null;
  }

  @override
  Future<String?> createRelationOption({
    required String relationKey,
    required String name,
    String color = 'grey',
  }) async {
    _inserts.add('option:$relationKey=$name');
    return 'opt-new';
  }

  @override
  Future<EditRelationOfflineResult?> editRelationOption(
    String optionId, {
    String? name,
    String? color,
  }) async {
    _inserts.add('option-edit:$optionId=${name ?? color}');
    return null;
  }

  @override
  Future<DeleteResult?> deleteRelationOption(String optionId) async {
    _inserts.add('option-delete:$optionId');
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
