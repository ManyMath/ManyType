import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart' show ObjectMeta;
import 'package:manyui/manyui.dart';
import 'package:manyui_hooks/manyui_hooks.dart';

import '../state/objects_providers.dart';
import '../failure.dart';

Future<String?> showNewObjectDialog(
  BuildContext context, {
  required String spaceId,
  required LibrarySection section,
}) {
  return showMDialog<String>(
    context,
    semanticLabel: 'Create ${section.singularLabel}',
    builder: (context) => _NewObjectDialog(spaceId: spaceId, section: section),
  );
}

class _NewObjectDialog extends HookConsumerWidget {
  const _NewObjectDialog({required this.spaceId, required this.section});

  final String spaceId;
  final LibrarySection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final nameController = useMController<String>('');
    final nameFocus = useFocusNode();
    final assignedType = useState<String?>(null);
    final relationFormat = useState(NewRelationFormat.text);
    final busy = useState(false);
    final error = useState<String?>(null);
    final types =
        ref.watch(spaceTypesProvider(spaceId)).valueOrNull ??
        const <ObjectMeta>[];
    final relations = section == LibrarySection.relations
        ? ref.watch(spaceRelationsProvider(spaceId)).valueOrNull ??
              const <ObjectMeta>[]
        : const <ObjectMeta>[];

    Future<void> create() async {
      final name = nameController.value.trim();
      if (name.isEmpty || busy.value) return;
      // A type or relation is known by a key made from its name. A second
      // one with the same key would share values with the first, so the
      // name has to be new.
      final existing = switch (section) {
        LibrarySection.pages => null,
        LibrarySection.types => _sameKey(types, name),
        LibrarySection.relations => _sameKey(relations, name),
      };
      if (existing != null) {
        error.value =
            'There is already a ${section.singularLabel} named '
            '"${existing.displayName}".';
        return;
      }
      busy.value = true;
      error.value = null;
      try {
        final result = await ref
            .read(objectsControllerProvider)
            .create(
              name,
              kind: switch (section) {
                LibrarySection.pages => NewObjectKind.text,
                LibrarySection.types => NewObjectKind.type,
                LibrarySection.relations => NewObjectKind.relation,
              },
              assignedType: section == LibrarySection.pages
                  ? assignedType.value
                  : null,
              relationFormat: section == LibrarySection.relations
                  ? relationFormat.value
                  : null,
            );
        if (result != null && context.mounted) {
          Navigator.of(context).pop(result.objectId);
        }
      } catch (e) {
        if (context.mounted) {
          error.value = failureMessage(
            'Could not create the ${section.singularLabel}. Try again.',
            e,
          );
        }
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    return MDialogContent(
      title: 'New ${section.singularLabel}',
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          MField(
            label: switch (section) {
              LibrarySection.pages => 'Page title',
              LibrarySection.types => 'Type name',
              LibrarySection.relations => 'Property name',
            },
            focusNode: nameFocus,
            enabled: !busy.value,
            child: MTextField(
              controller: nameController,
              focusNode: nameFocus,
              autofocus: true,
              enabled: !busy.value,
              placeholder: switch (section) {
                LibrarySection.pages => 'Untitled page',
                LibrarySection.types => 'Project',
                LibrarySection.relations => 'Status',
              },
              semanticLabel: 'New ${section.singularLabel} name',
              onSubmitted: (_) => create(),
            ),
          ),
          if (section == LibrarySection.pages && types.isNotEmpty) ...<Widget>[
            const SizedBox(height: 16),
            MField(
              label: 'Type',
              description: 'Optional',
              enabled: !busy.value,
              child: MSelect<String?>(
                items: <MSelectItem<String?>>[
                  const MSelectItem(value: null, label: 'No type'),
                  for (final type in types)
                    MSelectItem(value: type.id, label: type.displayName),
                ],
                initialValue: null,
                placeholder: 'No type',
                onChanged: (value) => assignedType.value = value,
                enabled: !busy.value,
                semanticLabel: 'Page type',
              ),
            ),
          ],
          if (section == LibrarySection.relations) ...<Widget>[
            const SizedBox(height: 16),
            MField(
              label: 'Value format',
              enabled: !busy.value,
              child: MSelect<NewRelationFormat>(
                items: <MSelectItem<NewRelationFormat>>[
                  for (final format in NewRelationFormat.values)
                    MSelectItem(value: format, label: format.label),
                ],
                initialValue: NewRelationFormat.text,
                onChanged: (value) =>
                    relationFormat.value = value ?? NewRelationFormat.text,
                enabled: !busy.value,
                semanticLabel: 'Property value format',
              ),
            ),
          ],
          if (error.value != null) ...<Widget>[
            const SizedBox(height: 16),
            MAlert(variant: MAlertVariant.destructive, message: error.value!),
          ],
          if (busy.value) ...<Widget>[
            const SizedBox(height: 16),
            const MProgress.indeterminate(),
          ],
        ],
      ),
      actions: <Widget>[
        MButton(
          variant: MButtonVariant.outline,
          onPressed: busy.value ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        MButton(
          onPressed: busy.value ? null : create,
          child: Text('Create ${section.singularLabel}'),
        ),
      ],
    );
  }
}

/// The key the create command gives an object named [name].
String _keyFor(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'-+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');

/// The object in [metas] whose key a new object named [name] would take.
ObjectMeta? _sameKey(List<ObjectMeta> metas, String name) {
  final key = _keyFor(name);
  for (final meta in metas) {
    final existing = (meta.details['uniqueKey'] ?? '').replaceFirst('ot-', '');
    if (existing == key || _keyFor(meta.displayName) == key) return meta;
  }
  return null;
}
