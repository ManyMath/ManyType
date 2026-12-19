import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:manyui/manyui.dart';

import 'package:manytype/src/home/new_object_dialog.dart';
import 'package:manytype/src/state/objects_providers.dart';
import 'package:manytype/src/theme.dart';

void main() {
  Future<List<String>> openAndCreate(
    WidgetTester tester, {
    required LibrarySection section,
    required String name,
  }) async {
    final created = <String>[];
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: <Override>[
          spaceTypesProvider.overrideWith(
            (ref, spaceId) async => <ObjectMeta>[
              ObjectMeta(
                id: 'type',
                name: 'Project',
                types: const <String>['ot-objectType'],
                details: const <String, String>{'uniqueKey': 'ot-project'},
              ),
            ],
          ),
          spaceRelationsProvider.overrideWith(
            (ref, spaceId) async => <ObjectMeta>[
              ObjectMeta(
                id: 'relation',
                name: 'Due date',
                types: const <String>['ot-relation'],
                details: const <String, String>{'uniqueKey': 'due-date'},
              ),
            ],
          ),
          objectsControllerProvider.overrideWith(
            (ref) => _RecordingObjectsController(ref, created),
          ),
        ],
        child: MWidgetsApp(
          theme: manyTypeLightTheme(),
          home: Builder(
            builder: (context) => MButton(
              onPressed: () => showNewObjectDialog(
                context,
                spaceId: 'space',
                section: section,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText).first, name);
    await tester.tap(find.text('Create ${section.singularLabel}').last);
    await tester.pumpAndSettle();
    return created;
  }

  testWidgets('a relation named like an existing one is not created', (
    tester,
  ) async {
    final created = await openAndCreate(
      tester,
      section: LibrarySection.relations,
      name: 'Due Date',
    );
    expect(created, isEmpty);
    expect(
      find.text('There is already a relation named "Due date".'),
      findsOneWidget,
    );
  });

  testWidgets('a type named like an existing one is not created', (
    tester,
  ) async {
    final created = await openAndCreate(
      tester,
      section: LibrarySection.types,
      name: 'project',
    );
    expect(created, isEmpty);
    expect(
      find.text('There is already a type named "Project".'),
      findsOneWidget,
    );
  });

  testWidgets('a type with a new name is created', (tester) async {
    final created = await openAndCreate(
      tester,
      section: LibrarySection.types,
      name: 'Recipe',
    );
    expect(created, <String>['Recipe']);
  });
}

class _RecordingObjectsController extends ObjectsController {
  _RecordingObjectsController(super.ref, this.created);

  final List<String> created;

  @override
  Future<CreateResult?> create(
    String text, {
    NewObjectKind kind = NewObjectKind.text,
    String? assignedType,
    NewRelationFormat? relationFormat,
  }) async {
    created.add(text);
    return null;
  }
}
