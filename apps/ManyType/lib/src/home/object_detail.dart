import 'dart:async';

import 'package:flutter/services.dart'
    show
        HardwareKeyboard,
        KeyDownEvent,
        KeyEvent,
        LogicalKeyboardKey,
        TextInputAction,
        TextInputType;
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart'
    show
        NewBlockKind,
        ObjectMeta,
        ReplayedBlockView,
        ReplayedLink,
        ReplayedRelationView,
        newBlockId,
        normalizeLinkAddress;
import 'package:manytype_protocol/models.dart'
    show Block_Content_Text_Style, Block_Position, RelationFormat;
import 'package:manyui/manyui.dart';
import 'package:manyui_hooks/manyui_hooks.dart';
import 'package:manytype_core/manytype_core.dart' show optionColorPalette;

import '../state/objects_providers.dart';
import '../accounts/edit_account_field.dart';
import 'delete_object.dart';
import 'link_opener.dart';
import 'option_colors.dart';
import '../failure.dart';

enum _EditorSaveState { idle, saving, saved, failed }

typedef ObjectBlockTextSaver =
    Future<void> Function(String objectId, String blockId, String value);

final objectBlockTextSaverProvider = Provider<ObjectBlockTextSaver>((ref) {
  return (objectId, blockId, value) async {
    await ref
        .read(objectsControllerProvider)
        .editBlock(objectId, blockId: blockId, setText: value);
  };
});

/// An unframed, document-first editor backed by the local CRDT replay APIs.
class ObjectDetailView extends HookConsumerWidget {
  const ObjectDetailView({
    super.key,
    required this.objectId,
    required this.spaceId,
    this.onBack,
    this.onDeleted,
    this.maximized = false,
    this.onToggleMaximized,
  });

  final String objectId;
  final String spaceId;
  final VoidCallback? onBack;
  final VoidCallback? onDeleted;
  final bool maximized;
  final VoidCallback? onToggleMaximized;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final blocks = ref.watch(objectBlocksProvider(objectId));
    final metas = ref.watch(objectsProvider(spaceId)).valueOrNull;
    final saveBlockText = ref.watch(objectBlockTextSaverProvider);
    final saveState = useState(_EditorSaveState.idle);
    final saveError = useState<String?>(null);
    // A link that was refused or would not open. Cleared by the next write.
    final linkProblem = useState<String?>(null);
    final pendingSaveCount = useRef(0);
    final latestSaveRequest = useRef(0);
    final expandedToggles = useState<Set<String>>(const <String>{});
    final focusRequest = useState<_BlockFocusRequest?>(null);
    final pending = useState<List<PendingBlock>>(const <PendingBlock>[]);
    final meta = (metas ?? const <ObjectMeta>[])
        .where((candidate) => candidate.id == objectId)
        .firstOrNull;
    final displayName = meta?.displayName ?? 'Untitled';

    /// Runs one write and keeps the save indicator in step with it.
    Future<bool> tracked(
      Future<void> Function() write, {
      bool rethrowError = false,
    }) async {
      final request = ++latestSaveRequest.value;
      pendingSaveCount.value++;
      saveState.value = _EditorSaveState.saving;
      saveError.value = null;
      linkProblem.value = null;
      try {
        await write();
        if (context.mounted && request == latestSaveRequest.value) {
          saveState.value = _EditorSaveState.saved;
        }
        return true;
      } catch (error) {
        if (context.mounted && request == latestSaveRequest.value) {
          saveState.value = _EditorSaveState.failed;
          saveError.value = failureMessage(
            'Could not save the latest change. Try again.',
            error,
          );
        }
        if (rethrowError) rethrow;
        return false;
      } finally {
        pendingSaveCount.value--;
        if (context.mounted && pendingSaveCount.value > 0) {
          saveState.value = _EditorSaveState.saving;
        }
      }
    }

    Future<void> saveText(ReplayedBlockView block, String value) async {
      await tracked(
        () => saveBlockText(objectId, block.id, value),
        rethrowError: true,
      );
    }

    Future<void> saveChecked(ReplayedBlockView block, bool value) async {
      await tracked(
        () => ref
            .read(objectsControllerProvider)
            .editBlock(objectId, blockId: block.id, setChecked: value),
      );
    }

    Future<void> removeBlock(ReplayedBlockView block) async {
      await tracked(
        () => ref
            .read(objectsControllerProvider)
            .removeBlock(objectId, blockId: block.id),
      );
    }

    Future<void> moveBlock(
      ReplayedBlockView block,
      ReplayedBlockView target,
      Block_Position position,
    ) async {
      await tracked(
        () => ref
            .read(objectsControllerProvider)
            .moveBlock(
              objectId,
              blockId: block.id,
              targetId: target.id,
              position: position,
            ),
      );
    }

    Future<void> setLink(
      ReplayedBlockView block,
      int start,
      int end,
      String? url,
    ) async {
      final address = url == null ? null : normalizeLinkAddress(url);
      if (url != null && address == null) {
        linkProblem.value =
            'Could not link that address. Use a web address such as '
            'example.org or an email address.';
        return;
      }
      await tracked(
        () => ref
            .read(objectsControllerProvider)
            .setBlockLink(
              objectId,
              blockId: block.id,
              start: start,
              end: end,
              url: address,
            ),
      );
    }

    Future<void> openLink(ReplayedLink link) async {
      final target = link.objectId;
      if (target != null) {
        if (metas != null && !metas.any((m) => m.id == target)) {
          linkProblem.value = 'The linked object is not in this workspace.';
          return;
        }
        openObjectInApp(ref, target);
        return;
      }
      final opened = await ref.read(linkOpenerProvider)(link.url);
      if (context.mounted) {
        linkProblem.value = opened ? null : 'Could not open ${link.url}';
      }
    }

    /// Adds a block and puts the caret at its start. The block shows at
    /// once, so typing can go on while the write finishes.
    Future<void> insertBlock({
      required NewBlockKind kind,
      required String text,
      required String targetId,
      required Block_Position position,
    }) async {
      final id = newBlockId(kind);
      pending.value = <PendingBlock>[
        ...pending.value,
        PendingBlock(
          id: id,
          kind: kind,
          text: text,
          targetId: targetId,
          position: position,
        ),
      ];
      focusRequest.value = _BlockFocusRequest(id);
      final saved = await tracked(
        () => ref
            .read(objectsControllerProvider)
            .insertBlock(
              objectId,
              text: text,
              kind: kind,
              targetId: targetId,
              position: position,
              blockId: id,
            ),
      );
      if (!saved && context.mounted) {
        pending.value = <PendingBlock>[
          for (final block in pending.value)
            if (block.id != id) block,
        ];
      }
    }

    Future<void> deleteObject() async {
      final deleted = await confirmDeleteObject(
        context,
        ref,
        objectId: objectId,
        spaceId: spaceId,
        displayName: displayName,
      );
      if (deleted) onDeleted?.call();
    }

    void setExpanded(String toggleId, bool expanded) {
      final next = Set<String>.of(expandedToggles.value);
      expanded ? next.add(toggleId) : next.remove(toggleId);
      expandedToggles.value = next;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _EditorToolbar(
          saveState: saveState.value,
          onBack: onBack,
          onDelete: deleteObject,
          deleteLabel: meta == null
              ? 'Delete'
              : isTypeObject(meta)
              ? 'Delete type'
              : isRelationObject(meta)
              ? 'Delete relation'
              : 'Delete page',
          maximized: maximized,
          onToggleMaximized: onToggleMaximized,
        ),
        if (saveError.value != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: MAlert(
              variant: MAlertVariant.destructive,
              message: saveError.value!,
            ),
          ),
        if (linkProblem.value != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: MAlert(
              variant: MAlertVariant.destructive,
              message: linkProblem.value!,
            ),
          ),
        Expanded(
          child: blocks.when(
            loading: () =>
                const Center(child: MLoadingState(message: 'Opening page')),
            error: (error, _) => Center(
              child: MAlert(
                variant: MAlertVariant.destructive,
                message: failureMessage(
                  'Could not open this item. Select it again to retry.',
                  error,
                ),
                maxWidth: 440,
              ),
            ),
            data: (result) {
              if (result == null) {
                return const Center(
                  child: MEmptyState(
                    title: 'Object not found',
                    description: 'It is no longer in the local workspace.',
                  ),
                );
              }
              final titleBlock = result.blocks
                  .where((block) => block.id == 'title')
                  .firstOrNull;
              final saved = <String>{for (final b in result.blocks) b.id};
              if (pending.value.any((block) => saved.contains(block.id))) {
                // The replay has them now; drop the stand-ins after this
                // frame, since state cannot change during build.
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (!context.mounted) return;
                  pending.value = <PendingBlock>[
                    for (final block in pending.value)
                      if (!saved.contains(block.id)) block,
                  ];
                });
              }
              final bodyBlocks = withPendingBlocks(
                result.blocks.where((block) => block.id != 'title').toList(),
                <PendingBlock>[
                  for (final block in pending.value)
                    if (!saved.contains(block.id)) block,
                ],
              );
              final listNumbers = numberedListPositions(bodyBlocks);
              final siblings = <String?, List<ReplayedBlockView>>{};
              for (final block in bodyBlocks) {
                (siblings[block.parentId] ??= <ReplayedBlockView>[]).add(block);
              }
              final hidden = hiddenBlockIds(bodyBlocks, expandedToggles.value);
              final topLevel = siblings[null] ?? const <ReplayedBlockView>[];
              final schemaMeta =
                  meta != null && (isTypeObject(meta) || isRelationObject(meta))
                  ? meta
                  : null;

              Future<void> onEnter(
                ReplayedBlockView block,
                String before,
                String after,
              ) async {
                if (block.id == 'title') {
                  final first = topLevel.firstOrNull;
                  await insertBlock(
                    kind: NewBlockKind.text,
                    text: '',
                    targetId: first?.id ?? 'header',
                    position: first == null
                        ? Block_Position.Inner
                        : Block_Position.Top,
                  );
                  return;
                }
                final listKind = _listKinds[block.style];
                if (listKind != null && before.isEmpty && after.isEmpty) {
                  // Enter on an empty list item ends the list.
                  await tracked(
                    () => ref
                        .read(objectsControllerProvider)
                        .editBlock(
                          objectId,
                          blockId: block.id,
                          setStyle: Block_Content_Text_Style.Paragraph,
                        ),
                  );
                  return;
                }
                if (block.style == Block_Content_Text_Style.Toggle) {
                  if (expandedToggles.value.contains(block.id)) {
                    await insertBlock(
                      kind: NewBlockKind.text,
                      text: after,
                      targetId: block.id,
                      position: Block_Position.InnerFirst,
                    );
                  } else {
                    await insertBlock(
                      kind: NewBlockKind.toggle,
                      text: after,
                      targetId: block.id,
                      position: Block_Position.Bottom,
                    );
                  }
                  return;
                }
                await insertBlock(
                  kind: listKind ?? NewBlockKind.text,
                  text: after,
                  targetId: block.id,
                  position: Block_Position.Bottom,
                );
              }

              Widget bodyBlock(int index) {
                final block = bodyBlocks[index];
                final group = siblings[block.parentId]!;
                final at = group.indexWhere((b) => b.id == block.id);
                final previous = at > 0 ? group[at - 1] : null;
                final next = at + 1 < group.length ? group[at + 1] : null;
                final isToggle =
                    block.style == Block_Content_Text_Style.Toggle &&
                    !block.isDivider;
                final expanded = expandedToggles.value.contains(block.id);
                final request = focusRequest.value;
                final controls = _BlockControlCallbacks(
                  onRemove: () => removeBlock(block),
                  onMoveUp: previous == null
                      ? null
                      : () => moveBlock(block, previous, Block_Position.Top),
                  onMoveDown: next == null
                      ? null
                      : () => moveBlock(block, next, Block_Position.Bottom),
                );
                final Widget child = block.isDivider
                    ? _DividerBlock(
                        block: block,
                        controls: controls,
                        onEnter: () => insertBlock(
                          kind: NewBlockKind.text,
                          text: '',
                          targetId: block.id,
                          position: Block_Position.Bottom,
                        ),
                        focusRequested: request?.blockId == block.id,
                        onFocusRequestHandled: () => focusRequest.value = null,
                      )
                    : _EditableBlock(
                        block: block,
                        number: listNumbers[index],
                        onSaveText: saveText,
                        onSaveChecked: saveChecked,
                        onEnter: onEnter,
                        onLink: setLink,
                        onOpenLink: openLink,
                        controls: controls,
                        expanded: isToggle ? expanded : null,
                        onToggleExpanded: isToggle
                            ? () => setExpanded(block.id, !expanded)
                            : null,
                        focusRequested: request?.blockId == block.id,
                        onFocusRequestHandled: () => focusRequest.value = null,
                      );
                final hasChildren = siblings.containsKey(block.id);
                return Padding(
                  key: ValueKey<String>('$objectId/${block.id}'),
                  padding: EdgeInsets.only(
                    left: block.depth * _nestIndent,
                    bottom: 8,
                  ),
                  child: isToggle && expanded && !hasChildren
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            child,
                            Padding(
                              padding: const EdgeInsets.only(
                                left: _nestIndent,
                                top: 4,
                              ),
                              child: Align(
                                alignment: Alignment.centerLeft,
                                child: MButton(
                                  variant: MButtonVariant.ghost,
                                  size: MButtonSize.sm,
                                  onPressed: () => insertBlock(
                                    kind: NewBlockKind.text,
                                    text: '',
                                    targetId: block.id,
                                    position: Block_Position.Inner,
                                  ),
                                  child: const Text('Add a block inside'),
                                ),
                              ),
                            ),
                          ],
                        )
                      : child,
                );
              }

              return ListView(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 56),
                children: <Widget>[
                  Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 820),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          const SizedBox(height: 4),
                          if (titleBlock != null)
                            _EditableBlock(
                              key: ValueKey<String>(
                                '$objectId/${titleBlock.id}',
                              ),
                              block: titleBlock,
                              title: true,
                              titleSemanticLabel: schemaMeta == null
                                  ? 'Page title'
                                  : isRelationObject(schemaMeta)
                                  ? 'Relation name'
                                  : 'Type name',
                              onSaveText: saveText,
                              onSaveChecked: saveChecked,
                              onEnter: schemaMeta == null ? onEnter : null,
                            )
                          else
                            Text(
                              displayName,
                              style: MTheme.of(
                                context,
                              ).typography.headlineLarge,
                            ),
                          if (meta != null && schemaMeta == null)
                            _ObjectSummary(
                              meta: meta,
                              objectId: objectId,
                              spaceId: spaceId,
                            ),
                          // The summary brings its own space below it, so a
                          // page without one does not open on a wide gap.
                          SizedBox(
                            height: meta != null && schemaMeta == null ? 4 : 20,
                          ),
                          if (schemaMeta != null)
                          // Its own node, so a screen reader does not read
                          // the key and format as part of the name field.
                          ...<Widget>[
                            Semantics(
                              container: true,
                              child: _SchemaSummary(meta: schemaMeta),
                            ),
                            if (isTypeObject(schemaMeta)) ...<Widget>[
                              const SizedBox(height: 24),
                              _TypeObjects(type: schemaMeta, spaceId: spaceId),
                            ],
                            if (isRelationObject(schemaMeta) &&
                                const <_RelationValueKind?>[
                                  _RelationValueKind.status,
                                  _RelationValueKind.tag,
                                ].contains(
                                  _kindForFormat(
                                    schemaMeta.details['relationFormat'],
                                  ),
                                )) ...<Widget>[
                              const SizedBox(height: 24),
                              _RelationOptionsEditor(
                                relation: schemaMeta,
                                spaceId: spaceId,
                              ),
                            ],
                          ] else ...<Widget>[
                            for (
                              var index = 0;
                              index < bodyBlocks.length;
                              index++
                            )
                              if (!hidden.contains(bodyBlocks[index].id))
                                bodyBlock(index),
                            if (meta != null && meta.isCollection) ...<Widget>[
                              const SizedBox(height: 12),
                              _CollectionItems(
                                collection: meta,
                                spaceId: spaceId,
                              ),
                              const SizedBox(height: 12),
                            ],
                            _AddBlockComposer(
                              objectId: objectId,
                              afterBlockId: topLevel.lastOrNull?.id,
                            ),
                            const SizedBox(height: 24),
                            _PropertiesSection(
                              objectId: objectId,
                              spaceId: spaceId,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

/// How far a nested block sits in: under a toggle's text, past its button.
const double _nestIndent = 42;

/// The kind Enter continues with after a list item of each list style.
const _listKinds = <Block_Content_Text_Style, NewBlockKind>{
  Block_Content_Text_Style.Numbered: NewBlockKind.numbered,
  Block_Content_Text_Style.Marked: NewBlockKind.bulleted,
  Block_Content_Text_Style.Checkbox: NewBlockKind.checkbox,
};

/// A block that should take the caret once it is on screen.
class _BlockFocusRequest {
  const _BlockFocusRequest(this.blockId);

  final String blockId;
}

/// A block added in this view whose write has not reached the replay yet.
class PendingBlock {
  const PendingBlock({
    required this.id,
    required this.kind,
    required this.text,
    required this.targetId,
    required this.position,
  });

  final String id;
  final NewBlockKind kind;
  final String text;
  final String targetId;
  final Block_Position position;
}

/// The text style the replay reports for a new block of [kind].
Block_Content_Text_Style styleForBlockKind(NewBlockKind kind) => switch (kind) {
  NewBlockKind.heading => Block_Content_Text_Style.Header2,
  NewBlockKind.bulleted => Block_Content_Text_Style.Marked,
  NewBlockKind.numbered => Block_Content_Text_Style.Numbered,
  NewBlockKind.checkbox => Block_Content_Text_Style.Checkbox,
  NewBlockKind.toggle => Block_Content_Text_Style.Toggle,
  NewBlockKind.quote => Block_Content_Text_Style.Quote,
  NewBlockKind.callout => Block_Content_Text_Style.Callout,
  NewBlockKind.code => Block_Content_Text_Style.Code,
  NewBlockKind.text ||
  NewBlockKind.divider => Block_Content_Text_Style.Paragraph,
};

/// [blocks] in page order with each [pending] block placed where its
/// write will put it: before or after its target (past the target's
/// nested blocks), or first or last inside it. A pending block whose target
/// is not on the page goes at the end.
List<ReplayedBlockView> withPendingBlocks(
  List<ReplayedBlockView> blocks,
  List<PendingBlock> pending,
) {
  final result = List<ReplayedBlockView>.of(blocks);
  for (final block in pending) {
    final at = result.indexWhere((b) => b.id == block.targetId);
    final target = at < 0 ? null : result[at];
    var end = at + 1;
    while (target != null &&
        end < result.length &&
        result[end].depth > target.depth) {
      end++;
    }
    final inside =
        block.position == Block_Position.Inner ||
        block.position == Block_Position.InnerFirst;
    final view = ReplayedBlockView(
      id: block.id,
      style: styleForBlockKind(block.kind),
      text: block.text,
      checked: block.kind == NewBlockKind.checkbox ? false : null,
      parentId: target == null
          ? null
          : inside
          ? target.id
          : target.parentId,
      depth: target == null ? 0 : target.depth + (inside ? 1 : 0),
      isDivider: block.kind == NewBlockKind.divider,
    );
    if (target == null) {
      result.add(view);
    } else {
      result.insert(switch (block.position) {
        Block_Position.Top => at,
        Block_Position.InnerFirst => at + 1,
        _ => end,
      }, view);
    }
  }
  return result;
}

/// The number each numbered-list block in [blocks] shows, or null for
/// blocks of any other style. Every run of consecutive numbered-list
/// blocks under the same parent counts from 1; any other block under that
/// parent ends the run. Blocks nested in a list item do not end its run.
List<int?> numberedListPositions(List<ReplayedBlockView> blocks) {
  final runs = <String?, int>{};
  final numbers = <int?>[];
  for (final block in blocks) {
    if (block.style == Block_Content_Text_Style.Numbered && !block.isDivider) {
      final number = (runs[block.parentId] ?? 0) + 1;
      runs[block.parentId] = number;
      numbers.add(number);
    } else {
      runs[block.parentId] = 0;
      numbers.add(null);
    }
  }
  return numbers;
}

/// Ids of the blocks inside a collapsed toggle, at any depth. A toggle is
/// collapsed unless its id is in [expandedToggles].
Set<String> hiddenBlockIds(
  List<ReplayedBlockView> blocks,
  Set<String> expandedToggles,
) {
  final hidden = <String>{};
  final collapsed = <String>{
    for (final block in blocks)
      if (block.style == Block_Content_Text_Style.Toggle &&
          !block.isDivider &&
          !expandedToggles.contains(block.id))
        block.id,
  };
  for (final block in blocks) {
    final parent = block.parentId;
    if (parent != null &&
        (collapsed.contains(parent) || hidden.contains(parent))) {
      hidden.add(block.id);
    }
  }
  return hidden;
}

class _EditorToolbar extends StatelessWidget {
  const _EditorToolbar({
    required this.saveState,
    required this.onBack,
    required this.onDelete,
    required this.deleteLabel,
    required this.maximized,
    required this.onToggleMaximized,
  });

  final String deleteLabel;
  final _EditorSaveState saveState;
  final VoidCallback? onBack;
  final VoidCallback onDelete;
  final bool maximized;
  final VoidCallback? onToggleMaximized;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: theme.colors.border)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Row(
          children: <Widget>[
            if (onBack != null)
              MIconButton(
                icon: MIconData.chevronLeft,
                label: 'Back to library',
                size: MButtonSize.sm,
                onPressed: onBack,
              ),
            const Spacer(),
            _SaveIndicator(state: saveState),
            const SizedBox(width: 8),
            if (onToggleMaximized != null) ...<Widget>[
              MIconButton(
                icon: maximized ? MIconData.restore : MIconData.maximize,
                label: maximized ? 'Restore workspace' : 'Maximize page',
                size: MButtonSize.sm,
                variant: MButtonVariant.ghost,
                tooltipPlacement: MTooltipPlacement.below,
                onPressed: onToggleMaximized,
              ),
              const SizedBox(width: 4),
            ],
            MIconButton(
              icon: MIconData.trash,
              label: deleteLabel,
              size: MButtonSize.sm,
              variant: MButtonVariant.destructiveGhost,
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _SaveIndicator extends StatelessWidget {
  const _SaveIndicator({required this.state});

  final _EditorSaveState state;

  @override
  Widget build(BuildContext context) {
    if (state == _EditorSaveState.idle) return const SizedBox.shrink();
    final theme = MTheme.of(context);
    final failed = state == _EditorSaveState.failed;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (state == _EditorSaveState.saving)
          const SizedBox.square(
            dimension: 14,
            child: MCircularProgress.indeterminate(),
          )
        else
          MIcon(
            failed ? MIconData.info : MIconData.check,
            size: 14,
            excludeFromSemantics: true,
            color: failed
                ? theme.colors.destructive
                : theme.colors.mutedForeground,
          ),
        const SizedBox(width: 6),
        Text(
          switch (state) {
            _EditorSaveState.saving => 'Saving',
            _EditorSaveState.saved => 'Saved locally',
            _EditorSaveState.failed => 'Save failed',
            _EditorSaveState.idle => '',
          },
          style: theme.typography.caption.copyWith(
            color: failed
                ? theme.colors.destructive
                : theme.colors.mutedForeground,
          ),
        ),
      ],
    );
  }
}

class _SchemaSummary extends StatelessWidget {
  const _SchemaSummary({required this.meta});

  final ObjectMeta meta;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    final key = meta.details['uniqueKey'];
    final format = meta.details['relationFormat'];
    final hasKey = key != null && key.isNotEmpty;
    final hasFormat = format != null && format.isNotEmpty;
    if (!hasKey && !hasFormat) return const SizedBox.shrink();
    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.colors.muted,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (hasKey)
              MPropertyRow(
                label: 'Key',
                layout: MPropertyRowLayout.inline,
                valueStyle: theme.typography.code,
                value: Text(key),
              ),
            if (hasKey && hasFormat) const SizedBox(height: 12),
            if (hasFormat)
              MPropertyRow(
                label: 'Value format',
                layout: MPropertyRowLayout.inline,
                value: Text(relationFormatLabel(format)),
              ),
          ],
        ),
      ),
    );
  }
}

/// The name of a relation's value format, from its stored number.
String relationFormatLabel(String raw) {
  final value = double.tryParse(raw)?.toInt();
  if (value == null) return raw;
  final format = RelationFormat.valueOf(value);
  if (format == null) return raw;
  return switch (format) {
    RelationFormat.shorttext => 'Short text',
    // What the New relation dialog calls 'Text'.
    RelationFormat.longtext => 'Text',
    RelationFormat.checkbox => 'Checkbox',
    RelationFormat.status => 'Status',
    RelationFormat.tag => 'Tag',
    RelationFormat.date => 'Date',
    RelationFormat.object => 'Object',
    RelationFormat.number => 'Number',
    RelationFormat.url => 'URL',
    RelationFormat.email => 'Email',
    RelationFormat.phone => 'Phone',
    RelationFormat.file => 'File',
    RelationFormat.emoji => 'Emoji',
    _ => format.name,
  };
}

typedef _SaveText =
    Future<void> Function(ReplayedBlockView block, String value);
typedef _SaveChecked =
    Future<void> Function(ReplayedBlockView block, bool value);
typedef _OnEnter =
    Future<void> Function(ReplayedBlockView block, String before, String after);

/// What a block's hover and focus controls do. A null move callback means
/// the block is already first or last among its siblings.
class _BlockControlCallbacks {
  const _BlockControlCallbacks({
    required this.onRemove,
    this.onMoveUp,
    this.onMoveDown,
    this.onAddLink,
    this.linkRemovals = const <_LinkRemoval>[],
  });

  final Future<void> Function() onRemove;
  final Future<void> Function()? onMoveUp;
  final Future<void> Function()? onMoveDown;

  /// Links the selected text. Null for blocks without text.
  final Future<void> Function()? onAddLink;

  /// One per link in the block's text.
  final List<_LinkRemoval> linkRemovals;

  _BlockControlCallbacks withLinks({
    Future<void> Function()? onAddLink,
    List<_LinkRemoval> linkRemovals = const <_LinkRemoval>[],
  }) => _BlockControlCallbacks(
    onRemove: onRemove,
    onMoveUp: onMoveUp,
    onMoveDown: onMoveDown,
    onAddLink: onAddLink,
    linkRemovals: linkRemovals,
  );

  /// Ctrl+Shift+Up/Down (Cmd+Shift on macOS) moves the block.
  KeyEventResult handleMoveKey(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isShiftPressed ||
        !(keyboard.isControlPressed || keyboard.isMetaPressed)) {
      return KeyEventResult.ignored;
    }
    final move = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowUp => onMoveUp,
      LogicalKeyboardKey.arrowDown => onMoveDown,
      _ => null,
    };
    if (event.logicalKey != LogicalKeyboardKey.arrowUp &&
        event.logicalKey != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    if (move != null) unawaited(move());
    return KeyEventResult.handled;
  }
}

/// Removes the link from [text], the linked characters of a block.
class _LinkRemoval {
  const _LinkRemoval({required this.text, required this.remove});

  final String text;
  final Future<void> Function() remove;
}

/// Wraps a block with its move and remove buttons, shown while the pointer
/// is over the block or focus is inside it.
class _BlockFrame extends HookWidget {
  const _BlockFrame({required this.controls, required this.child});

  final _BlockControlCallbacks controls;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final hovered = useState(false);
    final focusWithin = useState(false);
    final busy = useState(false);

    VoidCallback? run(Future<void> Function()? action) {
      if (action == null || busy.value) return null;
      return () async {
        busy.value = true;
        try {
          await action();
        } finally {
          if (context.mounted) busy.value = false;
        }
      };
    }

    Widget button(MIconData icon, String label, VoidCallback? onPressed) =>
        MIconButton(
          icon: icon,
          label: label,
          size: MButtonSize.sm,
          variant: MButtonVariant.ghost,
          onPressed: onPressed,
        );

    final visible = hovered.value || focusWithin.value;
    // Out of the Tab order, so Tab still moves from block to block; screen
    // readers still reach them, and the keyboard has Ctrl+Shift+arrows and
    // Backspace.
    final blockButtons = Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (controls.onAddLink != null)
          button(MIconData.link, 'Link selected text', run(controls.onAddLink)),
        button(MIconData.arrowUp, 'Move block up', run(controls.onMoveUp)),
        button(
          MIconData.arrowDown,
          'Move block down',
          run(controls.onMoveDown),
        ),
        button(MIconData.trash, 'Remove block', run(controls.onRemove)),
      ],
    );
    final buttons = ExcludeFocus(
      child: controls.linkRemovals.isEmpty
          ? blockButtons
          // On a row of their own under the block's buttons, so a block
          // with links keeps the same width for its text as the others.
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                blockButtons,
                Wrap(
                  alignment: WrapAlignment.end,
                  children: <Widget>[
                    for (final removal in controls.linkRemovals)
                      button(
                        MIconData.close,
                        'Remove link from ${removal.text}',
                        run(removal.remove),
                      ),
                  ],
                ),
              ],
            ),
    );

    return MouseRegion(
      onEnter: (_) => hovered.value = true,
      onExit: (_) => hovered.value = false,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onFocusChange: (value) => focusWithin.value = value,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // On a narrow screen a column kept free for the controls would
            // squeeze the text, so they show under the block while it has
            // focus instead.
            if (constraints.maxWidth < _blockControlsBesideMinWidth) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  child,
                  if (visible)
                    Align(alignment: Alignment.centerRight, child: buttons),
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(child: child),
                const SizedBox(width: 4),
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  // Kept in the layout so text does not shift when they
                  // appear.
                  child: Visibility.maintain(visible: visible, child: buttons),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// The narrowest block that keeps its controls in a column beside it.
const double _blockControlsBesideMinWidth = 480;

/// The EditableText behind [node], for reading and setting the selection.
/// MTextField keeps its text controller private.
EditableTextState? _editableOf(FocusNode node) =>
    node.context?.findAncestorStateOfType<EditableTextState>();

/// Requests focus for a newly shown block once, with the caret at its start.
void _useFocusRequest(
  FocusNode focusNode,
  bool requested,
  VoidCallback? onHandled,
) {
  useEffect(() {
    if (!requested) return null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final editable = _editableOf(focusNode);
      if (editable != null) {
        editable.widget.controller.selection = const TextSelection.collapsed(
          offset: 0,
        );
      }
      focusNode.requestFocus();
      onHandled?.call();
    });
    return null;
  }, <Object?>[requested]);
}

class _EditableBlock extends HookWidget {
  const _EditableBlock({
    super.key,
    required this.block,
    required this.onSaveText,
    required this.onSaveChecked,
    this.title = false,
    this.titleSemanticLabel,
    this.number,
    this.onEnter,
    this.onLink,
    this.onOpenLink,
    this.controls,
    this.expanded,
    this.onToggleExpanded,
    this.focusRequested = false,
    this.onFocusRequestHandled,
  });

  final ReplayedBlockView block;
  final _SaveText onSaveText;
  final _SaveChecked onSaveChecked;
  final bool title;
  final String? titleSemanticLabel;
  final int? number;

  /// Enter without Shift: the text before and after the caret. Null for
  /// fields where Enter only saves.
  final _OnEnter? onEnter;

  /// Links (or with a null address unlinks) characters start to end.
  final Future<void> Function(
    ReplayedBlockView block,
    int start,
    int end,
    String? url,
  )?
  onLink;
  final Future<void> Function(ReplayedLink link)? onOpenLink;
  final _BlockControlCallbacks? controls;

  /// Non-null for a toggle: whether its contents are shown.
  final bool? expanded;
  final VoidCallback? onToggleExpanded;
  final bool focusRequested;
  final VoidCallback? onFocusRequestHandled;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    final controller = useMController<String>(block.text);
    final focusNode = useFocusNode();
    final lastSaved = useRef(block.text);
    final lastQueued = useRef(block.text);
    final pendingSaves = useRef(0);
    final saveTail = useRef<Future<void>>(Future<void>.value());
    final checkedController = useMController<bool>(block.checked ?? false);
    final pendingCheckedSaves = useRef(0);
    // A global key keeps the field, and its focus, when a style change
    // wraps it differently (a list item that Enter turns into text).
    final fieldKey = useMemoized(GlobalKey.new);
    _useFocusRequest(focusNode, focusRequested, onFocusRequestHandled);

    Future<void> commit([String? submitted]) {
      final value = submitted ?? controller.value;
      if (value == lastQueued.value) return saveTail.value;
      lastQueued.value = value;
      pendingSaves.value++;
      final operation = saveTail.value
          .then((_) async {
            if (value == lastSaved.value) return;
            try {
              await onSaveText(block, value);
              lastSaved.value = value;
            } catch (_) {
              if (lastQueued.value == value) {
                lastQueued.value = lastSaved.value;
              }
            }
          })
          .whenComplete(() => pendingSaves.value--);
      saveTail.value = operation;
      return operation;
    }

    KeyEventResult handleEnter(FocusNode node) {
      final onEnter = this.onEnter;
      final keyboard = HardwareKeyboard.instance;
      // Shift+Enter is a line break, handled by the field itself.
      if (onEnter == null || keyboard.isShiftPressed) {
        return KeyEventResult.ignored;
      }
      // Code keeps Enter for new lines; Ctrl or Cmd+Enter leaves it.
      if (block.style == Block_Content_Text_Style.Code &&
          !(keyboard.isControlPressed || keyboard.isMetaPressed)) {
        return KeyEventResult.ignored;
      }
      final value = controller.value;
      final selection = _editableOf(node)?.textEditingValue.selection;
      final valid =
          selection != null &&
          selection.isValid &&
          selection.end <= value.length;
      final before = valid ? value.substring(0, selection.start) : value;
      final after = valid ? value.substring(selection.end) : '';
      // Not waiting on the save: the new block shows at once, and the
      // writes still happen one after another.
      if (title) {
        unawaited(commit());
        unawaited(onEnter(block, value, ''));
        return KeyEventResult.handled;
      }
      controller.value = before;
      unawaited(commit(before));
      unawaited(onEnter(block, before, after));
      return KeyEventResult.handled;
    }

    // The field's latest selection while it had focus, kept after it loses
    // focus so the link button, which takes the pointer, still knows it.
    final lastSelection = useState<TextSelection?>(null);
    TextSelection? selectedRun() {
      final run = lastSelection.value;
      if (run == null ||
          !run.isValid ||
          run.isCollapsed ||
          run.end > controller.value.length) {
        return null;
      }
      return run;
    }

    useEffect(() {
      TextEditingController? watched;
      void remember() {
        final selection = watched?.selection;
        if (focusNode.hasFocus && selection != null) {
          lastSelection.value = selection;
        }
      }

      WidgetsBinding.instance.addPostFrameCallback((_) {
        watched = _editableOf(focusNode)?.widget.controller;
        watched?.addListener(remember);
      });
      return () => watched?.removeListener(remember);
    }, <Object?>[focusNode]);

    // The link the caret sits in, when nothing is selected.
    ReplayedLink? linkAtCaret() {
      final caret = lastSelection.value;
      if (caret == null || !caret.isValid || !caret.isCollapsed) return null;
      return block.links
          .where(
            (link) =>
                link.start <= caret.baseOffset && caret.baseOffset <= link.end,
          )
          .firstOrNull;
    }

    Future<void> removeLink(ReplayedLink link) async {
      final onLink = this.onLink;
      if (onLink == null) return;
      await commit();
      await onLink(block, link.start, link.end, null);
    }

    Future<void> addLink() async {
      final onLink = this.onLink;
      final run = selectedRun();
      if (onLink == null) return;
      if (run == null) {
        // Ctrl+K in a link, with nothing selected, offers to remove it:
        // the keyboard's way to the remove button beside the block.
        final link = linkAtCaret();
        if (link == null) return;
        final confirmed = await showMConfirmDialog(
          context,
          title: 'Remove the link from "${_linkedText(block, link)}"?',
          message: 'The text stays.',
          confirmLabel: 'Remove link',
        );
        if (!confirmed || !context.mounted) return;
        await removeLink(link);
        return;
      }
      final url = await promptEditAccountField(
        context,
        title: 'Link "${controller.value.substring(run.start, run.end)}"',
        label: 'Address',
        initialValue: 'https://',
      );
      if (url == null || !context.mounted) return;
      // The link's place is counted in the saved text.
      await commit();
      await onLink(block, run.start, run.end, url);
    }

    focusNode.onKeyEvent = (node, event) {
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final keyboard = HardwareKeyboard.instance;
      if (event.logicalKey == LogicalKeyboardKey.keyK &&
          (keyboard.isControlPressed || keyboard.isMetaPressed) &&
          this.onLink != null &&
          !title) {
        unawaited(addLink());
        return KeyEventResult.handled;
      }
      if (event.logicalKey == LogicalKeyboardKey.enter ||
          event.logicalKey == LogicalKeyboardKey.numpadEnter) {
        return handleEnter(node);
      }
      final controls = this.controls;
      if (controls == null) return KeyEventResult.ignored;
      // Backspace in an empty block removes it, as in most editors.
      if (event.logicalKey == LogicalKeyboardKey.backspace &&
          controller.value.isEmpty) {
        // Keep the caret in the document: move to the block above first.
        node.previousFocus();
        unawaited(controls.onRemove());
        return KeyEventResult.handled;
      }
      return controls.handleMoveKey(event);
    };

    Future<void> toggleChecked(bool value) async {
      pendingCheckedSaves.value++;
      try {
        await onSaveChecked(block, value);
      } finally {
        pendingCheckedSaves.value--;
      }
    }

    final latestCommit = useRef(commit);
    latestCommit.value = commit;

    useEffect(() {
      void saveOnBlur() {
        if (!focusNode.hasFocus) unawaited(latestCommit.value());
      }

      focusNode.addListener(saveOnBlur);
      return () => focusNode.removeListener(saveOnBlur);
    }, <Object?>[focusNode]);

    useEffect(() {
      if (!focusNode.hasFocus &&
          pendingSaves.value == 0 &&
          block.text != lastSaved.value) {
        controller.value = block.text;
        lastSaved.value = block.text;
        lastQueued.value = block.text;
      }
      return null;
    }, <Object?>[block.text]);

    useEffect(() {
      final checked = block.checked ?? false;
      if (pendingCheckedSaves.value == 0 &&
          checkedController.value != checked) {
        checkedController.value = checked;
      }
      return null;
    }, <Object?>[block.id, block.checked]);

    final isCode = block.style == Block_Content_Text_Style.Code;
    final textStyle = title
        ? theme.typography.headlineLarge.copyWith(fontWeight: FontWeight.w700)
        : switch (block.style) {
            Block_Content_Text_Style.Header1 => theme.typography.headlineLarge,
            Block_Content_Text_Style.Header2 => theme.typography.headlineSmall,
            Block_Content_Text_Style.Header3 => theme.typography.headlineSmall,
            Block_Content_Text_Style.Quote => theme.typography.body.copyWith(
              fontStyle: FontStyle.italic,
            ),
            Block_Content_Text_Style.Code => theme.typography.code,
            _ => theme.typography.body,
          };
    final field = MTextField(
      key: fieldKey,
      controller: controller,
      focusNode: focusNode,
      placeholder: title
          ? 'Untitled'
          : isCode
          ? 'Code'
          : 'Write something...',
      semanticLabel: title
          ? titleSemanticLabel ?? 'Page title'
          : _blockSemanticLabel(block.style, number),
      minLines: title ? 1 : null,
      maxLines: title ? 2 : null,
      // Body blocks are multi-line by default, so Shift+Enter (and Enter
      // in code) adds a line break. The title stays on one line of input.
      keyboardType: title ? TextInputType.text : null,
      textInputAction: title ? TextInputAction.done : null,
      onSubmitted: commit,
      style: MTextFieldStyleDelta(
        // Code is set smaller than body text, so it does not take the
        // body's minimum height and sit on an empty line.
        minHeight: title
            ? 62
            : isCode
            ? 0
            : 42,
        padding: EdgeInsets.symmetric(
          horizontal: title ? 4 : 8,
          vertical: title ? 8 : 6,
        ),
        backgroundColor: const Color(0x00000000),
        borderColor: const Color(0x00000000),
        focusedBorderColor: theme.colors.primary,
        borderWidth: 1,
        radius: BorderRadius.circular(4),
        textStyle: textStyle,
      ),
    );

    if (title) return field;
    final styled = _styledBlock(theme, field, checkedController, toggleChecked);
    final onLink = this.onLink;
    final content = block.links.isEmpty
        ? styled
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              styled,
              _BlockLinks(block: block, onOpen: onOpenLink),
            ],
          );
    final controls = this.controls;
    if (controls == null) return content;
    return _BlockFrame(
      controls: onLink == null
          ? controls
          : controls.withLinks(
              onAddLink: selectedRun() == null ? null : addLink,
              linkRemovals: <_LinkRemoval>[
                for (final link in block.links)
                  _LinkRemoval(
                    text: _linkedText(block, link),
                    remove: () => removeLink(link),
                  ),
              ],
            ),
      child: content,
    );
  }

  Widget _styledBlock(
    MThemeData theme,
    Widget field,
    MController<bool> checkedController,
    Future<void> Function(bool value) toggleChecked,
  ) {
    if (block.style == Block_Content_Text_Style.Checkbox) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: MCheckbox(
              controller: checkedController,
              semanticLabel: block.text.isEmpty ? 'Task' : block.text,
              onChanged: (value) => unawaited(toggleChecked(value)),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: field),
        ],
      );
    }
    if (block.style == Block_Content_Text_Style.Numbered ||
        block.style == Block_Content_Text_Style.Marked) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: <Widget>[
          SizedBox(
            width: 30,
            // The field's label carries the number for screen readers.
            child: ExcludeSemantics(
              child: Text(
                block.style == Block_Content_Text_Style.Numbered
                    ? '${number ?? 1}.'
                    : '•',
                textAlign: TextAlign.right,
                style: theme.typography.body.copyWith(
                  color: theme.colors.mutedForeground,
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(child: field),
        ],
      );
    }
    if (block.style == Block_Content_Text_Style.Quote) {
      return DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: theme.colors.primary, width: 3),
          ),
        ),
        child: Padding(padding: const EdgeInsets.only(left: 10), child: field),
      );
    }
    if (block.style == Block_Content_Text_Style.Callout ||
        block.style == Block_Content_Text_Style.Code) {
      return MInsetPanel(padding: const EdgeInsets.all(8), child: field);
    }
    if (block.style == Block_Content_Text_Style.Toggle) {
      final open = expanded ?? false;
      final name = block.text.isEmpty ? 'toggle' : '"${block.text}"';
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: MIconButton(
              icon: open ? MIconData.chevronDown : MIconData.chevronRight,
              label: open ? 'Collapse $name' : 'Expand $name',
              size: MButtonSize.sm,
              variant: MButtonVariant.ghost,
              onPressed: onToggleExpanded,
            ),
          ),
          const SizedBox(width: 2),
          Expanded(child: field),
        ],
      );
    }
    return field;
  }
}

/// The characters of [block] that [link] covers.
String _linkedText(ReplayedBlockView block, ReplayedLink link) {
  final end = link.end.clamp(0, block.text.length);
  return block.text.substring(link.start.clamp(0, end), end);
}

/// The links in a block's text, each one a button that opens it. Removing
/// a link is one of the block's controls, so reading shows only the links.
class _BlockLinks extends StatelessWidget {
  const _BlockLinks({required this.block, this.onOpen});

  final ReplayedBlockView block;
  final Future<void> Function(ReplayedLink link)? onOpen;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(left: 8, top: 2),
      child: Wrap(
        spacing: 12,
        runSpacing: 4,
        children: <Widget>[
          for (final link in block.links)
            MButton(
              variant: MButtonVariant.ghost,
              size: MButtonSize.xs,
              onPressed: onOpen == null ? null : () => onOpen!(link),
              child: Text(
                'Open ${_linkedText(block, link)}',
                style: theme.typography.bodySmall.copyWith(
                  color: theme.colors.primary,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// A divider block: a line that can take focus so the keyboard can move,
/// remove, or add a block after it.
class _DividerBlock extends HookWidget {
  const _DividerBlock({
    required this.block,
    required this.controls,
    required this.onEnter,
    this.focusRequested = false,
    this.onFocusRequestHandled,
  });

  final ReplayedBlockView block;
  final _BlockControlCallbacks controls;
  final Future<void> Function() onEnter;
  final bool focusRequested;
  final VoidCallback? onFocusRequestHandled;

  @override
  Widget build(BuildContext context) {
    final focusNode = useFocusNode();
    final focused = useState(false);
    _useFocusRequest(focusNode, focusRequested, onFocusRequestHandled);

    return _BlockFrame(
      controls: controls,
      child: Focus(
        focusNode: focusNode,
        onFocusChange: (value) => focused.value = value,
        onKeyEvent: (node, event) {
          if (event is! KeyDownEvent) return KeyEventResult.ignored;
          if (event.logicalKey == LogicalKeyboardKey.backspace ||
              event.logicalKey == LogicalKeyboardKey.delete) {
            node.previousFocus();
            unawaited(controls.onRemove());
            return KeyEventResult.handled;
          }
          if (event.logicalKey == LogicalKeyboardKey.enter ||
              event.logicalKey == LogicalKeyboardKey.numpadEnter) {
            unawaited(onEnter());
            return KeyEventResult.handled;
          }
          return controls.handleMoveKey(event);
        },
        child: Semantics(
          label: 'Divider',
          focusable: true,
          focused: focused.value,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: focusNode.requestFocus,
            child: MFocusRing(
              focused: focused.value,
              // Stretched: under Center the line has no width to draw.
              child: const SizedBox(
                height: 42,
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[MDivider()],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

String _blockSemanticLabel(Block_Content_Text_Style style, int? number) =>
    switch (style) {
      Block_Content_Text_Style.Header1 ||
      Block_Content_Text_Style.Header2 ||
      Block_Content_Text_Style.Header3 ||
      Block_Content_Text_Style.Header4 => 'Heading',
      Block_Content_Text_Style.Numbered => 'List item ${number ?? 1}',
      Block_Content_Text_Style.Marked => 'List item',
      Block_Content_Text_Style.Checkbox => 'Checklist item',
      Block_Content_Text_Style.Quote => 'Quote',
      Block_Content_Text_Style.Callout => 'Callout',
      Block_Content_Text_Style.Toggle => 'Toggle',
      Block_Content_Text_Style.Code => 'Code',
      _ => 'Text',
    };

class _AddBlockComposer extends HookConsumerWidget {
  const _AddBlockComposer({required this.objectId, this.afterBlockId});

  final String objectId;

  /// The last top-level block, which the new block goes after. Null on an
  /// empty page.
  final String? afterBlockId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final expanded = useState(false);
    final controller = useMController<String>('');
    final kind = useState(NewBlockKind.text);
    final busy = useState(false);
    final error = useState<String?>(null);

    Future<void> insert() async {
      final divider = kind.value == NewBlockKind.divider;
      final text = divider ? '' : controller.value.trim();
      if ((text.isEmpty && !divider) || busy.value) return;
      busy.value = true;
      error.value = null;
      try {
        final after = afterBlockId;
        await ref
            .read(objectsControllerProvider)
            .insertBlock(
              objectId,
              text: text,
              kind: kind.value,
              targetId: after ?? 'header',
              position: after == null
                  ? Block_Position.Inner
                  : Block_Position.Bottom,
            );
        if (!context.mounted) return;
        controller.value = '';
        expanded.value = false;
        // Dividers rarely come in a row; open on text next time.
        if (divider) kind.value = NewBlockKind.text;
      } catch (exception) {
        if (context.mounted) {
          error.value = failureMessage(
            'Could not add the block. Try again.',
            exception,
          );
        }
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    if (!expanded.value) {
      return Align(
        alignment: Alignment.centerLeft,
        child: MButton(
          variant: MButtonVariant.ghost,
          size: MButtonSize.sm,
          onPressed: () => expanded.value = true,
          child: const Text('Add block'),
        ),
      );
    }

    return MInsetPanel(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (kind.value != NewBlockKind.divider) ...<Widget>[
            MField(
              label: 'Content',
              child: MTextField(
                controller: controller,
                autofocus: true,
                enabled: !busy.value,
                maxLines: 4,
                placeholder: 'New block',
                semanticLabel: 'New block text',
                onSubmitted: (_) => insert(),
              ),
            ),
            const SizedBox(height: 10),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              final picker = MSelect<NewBlockKind>(
                items: <MSelectItem<NewBlockKind>>[
                  for (final value in editorBlockKinds)
                    MSelectItem(value: value, label: value.label),
                ],
                // The composer remembers the last kind, so the picker has to
                // show it when the composer opens again.
                initialValue: kind.value,
                onChanged: (value) => kind.value = value ?? NewBlockKind.text,
                semanticLabel: 'Block kind',
                enabled: !busy.value,
              );
              final actions = Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  MButton(
                    variant: MButtonVariant.ghost,
                    size: MButtonSize.sm,
                    onPressed: busy.value ? null : () => expanded.value = false,
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  MButton(
                    size: MButtonSize.sm,
                    onPressed: busy.value ? null : insert,
                    child: Text(busy.value ? 'Adding...' : 'Add'),
                  ),
                ],
              );
              if (constraints.maxWidth < 440) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    picker,
                    const SizedBox(height: 10),
                    Align(alignment: Alignment.centerRight, child: actions),
                  ],
                );
              }
              return Row(
                children: <Widget>[
                  Expanded(child: picker),
                  const SizedBox(width: 12),
                  actions,
                ],
              );
            },
          ),
          if (error.value != null) ...<Widget>[
            const SizedBox(height: 10),
            MAlert(variant: MAlertVariant.destructive, message: error.value!),
          ],
        ],
      ),
    );
  }
}

class _PropertiesSection extends StatelessWidget {
  const _PropertiesSection({required this.objectId, required this.spaceId});

  final String objectId;
  final String spaceId;

  @override
  Widget build(BuildContext context) {
    // A heading under a hairline, not a bordered card: the editor is one
    // document and the properties are part of it.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        const MDivider(),
        MAccordion(
          semanticLabel: 'Page properties',
          style: const MAccordionStyleDelta(
            surfaceBorderWidth: 0,
            headerPadding: EdgeInsets.symmetric(vertical: 12),
            bodyPadding: EdgeInsets.zero,
          ),
          items: <MAccordionItem>[
            MAccordionItem(
              id: 'properties',
              title: const Text('Properties'),
              content: Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: _PropertiesPanel(objectId: objectId, spaceId: spaceId),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _PropertiesPanel extends ConsumerWidget {
  const _PropertiesPanel({required this.objectId, required this.spaceId});

  final String objectId;
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final relations = ref.watch(objectRelationsProvider(objectId));
    final objectLabels = <String, ObjectMeta>{
      for (final meta
          in ref.watch(objectsProvider(spaceId)).valueOrNull ??
              const <ObjectMeta>[])
        meta.id: meta,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        relations.when(
          loading: () => const MLoadingState(
            message: 'Loading properties',
            alignment: MLoadingStateAlignment.start,
          ),
          error: (error, _) => MAlert(
            variant: MAlertVariant.destructive,
            message: failureMessage('Could not load properties.', error),
          ),
          data: (result) {
            final values = result?.relations ?? const <ReplayedRelationView>[];
            if (values.isEmpty) {
              return Text(
                'No properties yet',
                style: MTheme.of(context).typography.bodySmall.copyWith(
                  color: MTheme.of(context).colors.mutedForeground,
                ),
              );
            }
            // Stretched, so a narrow row that stacks its label over its value
            // starts at the left edge instead of centring.
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var index = 0; index < values.length; index++) ...<Widget>[
                  _PropertyRow(
                    key: ValueKey<String>('$objectId/${values[index].key}'),
                    objectId: objectId,
                    spaceId: spaceId,
                    view: values[index],
                    objectLabels: objectLabels,
                  ),
                  if (index != values.length - 1)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 10),
                      child: MDivider(),
                    ),
                ],
              ],
            );
          },
        ),
        const SizedBox(height: 16),
        const MDivider(),
        const SizedBox(height: 16),
        _RelationEditor(objectId: objectId, spaceId: spaceId),
      ],
    );
  }
}

enum _RelationValueKind { text, checkbox, status, tag, date, object }

_RelationValueKind? _kindForFormat(String? relationFormat) {
  final numberValue = double.tryParse(relationFormat ?? '');
  if (numberValue == null) return null;
  final format = RelationFormat.valueOf(numberValue.toInt());
  return format == null ? null : _kindForRelationFormat(format);
}

_RelationValueKind _kindForRelationFormat(RelationFormat format) =>
    switch (format) {
      RelationFormat.checkbox => _RelationValueKind.checkbox,
      RelationFormat.status => _RelationValueKind.status,
      RelationFormat.tag => _RelationValueKind.tag,
      RelationFormat.date => _RelationValueKind.date,
      RelationFormat.object => _RelationValueKind.object,
      _ => _RelationValueKind.text,
    };

String _formatRelationValue(
  ReplayedRelationView view, {
  Map<String, ObjectMeta> objectLabels = const <String, ObjectMeta>{},
}) {
  switch (view.format) {
    case RelationFormat.checkbox:
      return view.boolValue == true ? 'Yes' : 'No';
    case RelationFormat.date:
      final seconds = view.dateValue;
      if (seconds == null) return '';
      final date = DateTime.fromMillisecondsSinceEpoch(
        seconds * 1000,
        isUtc: true,
      );
      return '${date.year.toString().padLeft(4, '0')}-'
          '${date.month.toString().padLeft(2, '0')}-'
          '${date.day.toString().padLeft(2, '0')}';
    case RelationFormat.status:
      return view.statusName ?? 'Unavailable status';
    case RelationFormat.tag:
      return view.tagOptions
          .map((option) => option.name ?? 'Unavailable tag')
          .join(', ');
    case RelationFormat.object:
      final id = view.objectIdValue;
      if (id == null || id.isEmpty) return '';
      return objectLabels[id]?.displayName ?? 'Unavailable object';
    default:
      return view.stringValue ??
          view.stringListValue?.join(', ') ??
          (view.boolValue?.toString() ?? '');
  }
}

String _humanizeKey(String value) {
  final words = value
      .replaceAllMapped(
        RegExp(r'([a-z0-9])([A-Z])'),
        (match) => '${match.group(1)} ${match.group(2)}',
      )
      .split(RegExp(r'[-_\s]+'))
      .where((word) => word.isNotEmpty)
      .toList(growable: false);
  if (words.isEmpty) return value;
  final joined = words.join(' ').toLowerCase();
  return '${joined[0].toUpperCase()}${joined.substring(1)}';
}

/// The value a property editor holds while it is open, one field per kind.
class _ValueDraft {
  final text = MController<String>('');
  final checked = MController<bool>(false);
  final date = MController<DateTime?>(null);
  final objectId = MController<String?>(null);
  final statusId = MController<String?>(null);
  final tagIds = ValueNotifier<List<String>>(const <String>[]);

  void clear() {
    text.value = '';
    checked.value = false;
    date.value = null;
    objectId.value = null;
    statusId.value = null;
    tagIds.value = const <String>[];
  }

  void load(ReplayedRelationView view) {
    clear();
    switch (view.format) {
      case RelationFormat.checkbox:
        checked.value = view.boolValue ?? false;
      case RelationFormat.date:
        final seconds = view.dateValue;
        date.value = seconds == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true);
      case RelationFormat.object:
        objectId.value = view.objectIdValue;
      case RelationFormat.status:
        statusId.value = view.statusOptionId;
      case RelationFormat.tag:
        tagIds.value = <String>[
          for (final option in view.tagOptions) option.optionId,
        ];
      default:
        text.value = view.stringValue ?? view.stringListValue?.join(', ') ?? '';
    }
  }

  /// Why the draft cannot be saved as [kind], or null when it can.
  String? problem(_RelationValueKind kind) => switch (kind) {
    _RelationValueKind.date when date.value == null => 'Choose a date.',
    _RelationValueKind.object when objectId.value == null => 'Choose a page.',
    _RelationValueKind.status when statusId.value == null => 'Choose a status.',
    _RelationValueKind.tag when tagIds.value.isEmpty => 'Choose a tag.',
    _ => null,
  };

  Future<void> save(
    ObjectsController controller,
    String objectId,
    String key,
    _RelationValueKind kind,
  ) => controller.editRelation(
    objectId,
    relationKey: key,
    stringValue: kind == _RelationValueKind.text ? text.value.trim() : null,
    boolValue: kind == _RelationValueKind.checkbox
        ? checked.value.toString()
        : null,
    objectIdValue: kind == _RelationValueKind.object
        ? this.objectId.value
        : null,
    dateValue: kind == _RelationValueKind.date
        ? (date.value!.millisecondsSinceEpoch ~/ 1000).toString()
        : null,
    status: kind == _RelationValueKind.status ? statusId.value : null,
    stringListValue: kind == _RelationValueKind.tag ? tagIds.value : null,
  );

  void dispose() {
    text.dispose();
    checked.dispose();
    date.dispose();
    objectId.dispose();
    statusId.dispose();
    tagIds.dispose();
  }
}

_ValueDraft _useValueDraft() {
  final draft = useMemoized(_ValueDraft.new);
  useEffect(() => draft.dispose, <Object?>[draft]);
  return draft;
}

/// The input for one property value of [kind], bound to [draft]. Status and
/// tag inputs list the options of the relation stored under [relationKey]
/// and can add a new one.
class _ValueInput extends HookConsumerWidget {
  const _ValueInput({
    required this.kind,
    required this.draft,
    required this.objectId,
    required this.spaceId,
    required this.relationKey,
    required this.enabled,
    this.onSubmitted,
  });

  final _RelationValueKind kind;
  final _ValueDraft draft;
  final String objectId;
  final String spaceId;
  final String relationKey;
  final bool enabled;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metas =
        ref.watch(objectsProvider(spaceId)).valueOrNull ?? const <ObjectMeta>[];
    final tagIds = useValueListenable(draft.tagIds);
    switch (kind) {
      case _RelationValueKind.checkbox:
        return Align(
          alignment: Alignment.centerLeft,
          child: MCheckbox(
            controller: draft.checked,
            semanticLabel: 'Property value',
            enabled: enabled,
          ),
        );
      case _RelationValueKind.object:
        final pages = metas
            .where((meta) => meta.id != objectId && isPageObject(meta))
            .toList(growable: false);
        return MSelect<String?>(
          items: <MSelectItem<String?>>[
            for (final page in pages)
              MSelectItem(value: page.id, label: page.displayName),
          ],
          controller: draft.objectId,
          placeholder: 'Choose a page',
          semanticLabel: 'Property object value',
          enabled: enabled,
        );
      case _RelationValueKind.date:
        return MDateField(
          controller: draft.date,
          placeholder: 'YYYY-MM-DD',
          semanticLabel: 'Property date value',
          enabled: enabled,
        );
      case _RelationValueKind.status:
      case _RelationValueKind.tag:
        final options = relationOptionsFor(
          metas,
          relationKeyVariants(relationKey),
        );
        final status = kind == _RelationValueKind.status;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (options.isEmpty)
              Text(
                'No options yet',
                style: MTheme.of(context).typography.bodySmall.copyWith(
                  color: MTheme.of(context).colors.mutedForeground,
                ),
              )
            else if (status)
              MSelect<String?>(
                items: <MSelectItem<String?>>[
                  for (final option in options)
                    MSelectItem(value: option.id, label: option.displayName),
                ],
                controller: draft.statusId,
                placeholder: 'Choose a status',
                semanticLabel: 'Property status value',
                enabled: enabled,
              )
            else
              Wrap(
                spacing: 16,
                runSpacing: 4,
                children: <Widget>[
                  for (final option in options)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        MCheckbox(
                          key: ValueKey<String>(option.id),
                          initialValue: tagIds.contains(option.id),
                          semanticLabel: option.displayName,
                          enabled: enabled,
                          onChanged: (selected) =>
                              draft.tagIds.value = <String>[
                                for (final id in draft.tagIds.value)
                                  if (id != option.id) id,
                                if (selected) option.id,
                              ],
                        ),
                        const SizedBox(width: 6),
                        ExcludeSemantics(child: Text(option.displayName)),
                      ],
                    ),
                ],
              ),
            const SizedBox(height: 8),
            _NewOptionField(
              relationKey: relationKey,
              enabled: enabled,
              onCreated: (id) {
                if (status) {
                  draft.statusId.value = id;
                } else {
                  draft.tagIds.value = <String>[...draft.tagIds.value, id];
                }
              },
            ),
          ],
        );
      case _RelationValueKind.text:
        return MTextField(
          controller: draft.text,
          placeholder: 'Value',
          semanticLabel: 'Property value',
          enabled: enabled,
          onSubmitted: (_) => onSubmitted?.call(),
        );
    }
  }
}

/// A name field and button that add a status or tag option.
class _NewOptionField extends HookConsumerWidget {
  const _NewOptionField({
    required this.relationKey,
    required this.enabled,
    this.onCreated,
  });

  final String relationKey;
  final bool enabled;
  final ValueChanged<String>? onCreated;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = useMController<String>('');
    final busy = useState(false);
    final error = useState<String?>(null);

    Future<void> add() async {
      final value = name.value.trim();
      if (value.isEmpty || busy.value) return;
      busy.value = true;
      error.value = null;
      try {
        final id = await ref
            .read(objectsControllerProvider)
            .createRelationOption(relationKey: relationKey, name: value);
        if (!context.mounted) return;
        // Typing may have gone on while it was saved; keep anything new.
        if (name.value.trim() == value) name.value = '';
        if (id != null) onCreated?.call(id);
      } catch (exception) {
        if (context.mounted) {
          error.value = failureMessage(
            'Could not add the option. Try again.',
            exception,
          );
        }
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: MTextField(
                controller: name,
                placeholder: 'New option',
                semanticLabel: 'New option name',
                enabled: enabled,
                onSubmitted: (_) => add(),
              ),
            ),
            const SizedBox(width: 8),
            MButton(
              size: MButtonSize.sm,
              variant: MButtonVariant.outline,
              onPressed: enabled && !busy.value ? add : null,
              child: const Text('Add option'),
            ),
          ],
        ),
        if (error.value != null) ...<Widget>[
          const SizedBox(height: 8),
          MAlert(variant: MAlertVariant.destructive, message: error.value!),
        ],
      ],
    );
  }
}

/// One property of the page: its value, with Edit and Remove buttons, or
/// an editor for the value while Edit is open.
class _PropertyRow extends HookConsumerWidget {
  const _PropertyRow({
    super.key,
    required this.objectId,
    required this.spaceId,
    required this.view,
    required this.objectLabels,
  });

  final String objectId;
  final String spaceId;
  final ReplayedRelationView view;
  final Map<String, ObjectMeta> objectLabels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final editing = useState(false);
    final busy = useState(false);
    final error = useState<String?>(null);
    final draft = _useValueDraft();
    final label = _humanizeKey(view.key);
    final kind = _kindForRelationFormat(view.format);

    Future<void> run(Future<void> Function() action) async {
      busy.value = true;
      error.value = null;
      try {
        await action();
        if (context.mounted) editing.value = false;
      } catch (exception) {
        if (context.mounted) {
          error.value = failureMessage(
            'Could not save the property. Try again.',
            exception,
          );
        }
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    Future<void> save() async {
      final problem = draft.problem(kind);
      if (problem != null) {
        error.value = problem;
        return;
      }
      await run(
        () => draft.save(
          ref.read(objectsControllerProvider),
          objectId,
          view.key,
          kind,
        ),
      );
    }

    if (!editing.value) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          MPropertyRow(
            label: label,
            layout: MPropertyRowLayout.inline,
            value: _RelationValueView(view: view, objectLabels: objectLabels),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                MIconButton(
                  icon: MIconData.edit,
                  label: 'Edit $label',
                  size: MButtonSize.sm,
                  variant: MButtonVariant.ghost,
                  onPressed: busy.value
                      ? null
                      : () {
                          draft.load(view);
                          error.value = null;
                          editing.value = true;
                        },
                ),
                MIconButton(
                  icon: MIconData.trash,
                  label: 'Remove $label',
                  size: MButtonSize.sm,
                  variant: MButtonVariant.ghost,
                  onPressed: busy.value
                      ? null
                      : () => run(
                          () => ref
                              .read(objectsControllerProvider)
                              .removeRelationValue(
                                objectId,
                                relationKey: view.key,
                              ),
                        ),
                ),
              ],
            ),
          ),
          if (error.value != null) ...<Widget>[
            const SizedBox(height: 8),
            MAlert(variant: MAlertVariant.destructive, message: error.value!),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        MField(
          label: label,
          child: _ValueInput(
            kind: kind,
            draft: draft,
            objectId: objectId,
            spaceId: spaceId,
            relationKey: view.key,
            enabled: !busy.value,
            onSubmitted: save,
          ),
        ),
        if (error.value != null) ...<Widget>[
          const SizedBox(height: 8),
          MAlert(variant: MAlertVariant.destructive, message: error.value!),
        ],
        const SizedBox(height: 8),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            MButton(
              variant: MButtonVariant.ghost,
              size: MButtonSize.sm,
              onPressed: busy.value ? null : () => editing.value = false,
              child: const Text('Cancel'),
            ),
            const SizedBox(width: 8),
            MButton(
              size: MButtonSize.sm,
              onPressed: busy.value ? null : save,
              child: Text(busy.value ? 'Saving...' : 'Save'),
            ),
          ],
        ),
      ],
    );
  }
}

class _RelationEditor extends HookConsumerWidget {
  const _RelationEditor({required this.objectId, required this.spaceId});

  final String objectId;
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final keyController = useMController<String>('');
    final draft = _useValueDraft();
    final kindController = useMController<_RelationValueKind?>(
      _RelationValueKind.text,
    );
    final kind = useValueListenable(kindController) ?? _RelationValueKind.text;
    final key = useValueListenable(keyController);
    final busy = useState(false);
    final error = useState<String?>(null);
    // A chosen relation fixes the key and the format, so only a custom
    // property asks for them.
    final custom = useState(true);
    final relations =
        ref.watch(spaceRelationsProvider(spaceId)).valueOrNull ??
        const <ObjectMeta>[];
    final pageKeys = <String>{
      for (final view
          in ref
                  .watch(objectRelationsProvider(objectId))
                  .valueOrNull
                  ?.relations ??
              const <ReplayedRelationView>[])
        view.key,
    };

    void pickRelation(ObjectMeta? relation) {
      draft.clear();
      error.value = null;
      custom.value = relation == null;
      if (relation == null) {
        keyController.value = '';
        kindController.value = _RelationValueKind.text;
        return;
      }
      keyController.value = relation.details['uniqueKey'] ?? '';
      kindController.value =
          _kindForFormat(relation.details['relationFormat']) ??
          _RelationValueKind.text;
    }

    Future<void> submit() async {
      final key = keyController.value.trim();
      if (key.isEmpty || busy.value) return;
      // Adding never writes over a value: a key the page already has, or
      // one that belongs to a relation of another format, is refused.
      final named = relations
          .where((relation) => relation.details['uniqueKey'] == key)
          .firstOrNull;
      final label = named?.displayName ?? _humanizeKey(key);
      if (pageKeys.contains(key)) {
        error.value = 'This page already has $label.';
        return;
      }
      if (custom.value && named != null) {
        error.value =
            'There is already a property named "$label". Choose it as the '
            'relation.';
        return;
      }
      final problem = draft.problem(kind);
      if (problem != null) {
        error.value = problem;
        return;
      }
      busy.value = true;
      error.value = null;
      try {
        await draft.save(
          ref.read(objectsControllerProvider),
          objectId,
          key,
          kind,
        );
        if (context.mounted) draft.clear();
      } catch (exception) {
        if (context.mounted) {
          error.value = failureMessage(
            'Could not add the property. Try again.',
            exception,
          );
        }
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text('Add property', style: MTheme.of(context).typography.label),
        const SizedBox(height: 10),
        if (relations.isNotEmpty) ...<Widget>[
          MField(
            label: 'Relation',
            child: MSelect<ObjectMeta?>(
              items: <MSelectItem<ObjectMeta?>>[
                const MSelectItem(value: null, label: 'Custom property'),
                for (final relation in relations)
                  MSelectItem(value: relation, label: relation.displayName),
              ],
              initialValue: null,
              placeholder: 'Custom property',
              onChanged: pickRelation,
              semanticLabel: 'Relation',
              enabled: !busy.value,
            ),
          ),
          const SizedBox(height: 10),
        ],
        if (custom.value || relations.isEmpty) ...<Widget>[
          LayoutBuilder(
            builder: (context, constraints) {
              final keyField = MField(
                label: 'Property',
                child: MTextField(
                  controller: keyController,
                  placeholder: 'Description',
                  semanticLabel: 'Property key',
                  enabled: !busy.value,
                ),
              );
              final kindField = MField(
                label: 'Format',
                child: MSelect<_RelationValueKind?>(
                  items: const <MSelectItem<_RelationValueKind?>>[
                    MSelectItem(value: _RelationValueKind.text, label: 'Text'),
                    MSelectItem(
                      value: _RelationValueKind.checkbox,
                      label: 'Checkbox',
                    ),
                    MSelectItem(value: _RelationValueKind.date, label: 'Date'),
                    MSelectItem(
                      value: _RelationValueKind.object,
                      label: 'Page',
                    ),
                  ],
                  controller: kindController,
                  onChanged: (value) =>
                      kindController.value = value ?? _RelationValueKind.text,
                  semanticLabel: 'Property format',
                  enabled: !busy.value,
                ),
              );
              if (constraints.maxWidth < 520) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    keyField,
                    const SizedBox(height: 10),
                    kindField,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(flex: 3, child: keyField),
                  const SizedBox(width: 10),
                  Expanded(flex: 2, child: kindField),
                ],
              );
            },
          ),
          const SizedBox(height: 10),
        ],
        MField(
          label: 'Value',
          child: _ValueInput(
            kind: kind,
            draft: draft,
            objectId: objectId,
            spaceId: spaceId,
            relationKey: key.trim(),
            enabled: !busy.value,
            onSubmitted: submit,
          ),
        ),
        if (error.value != null) ...<Widget>[
          const SizedBox(height: 10),
          MAlert(variant: MAlertVariant.destructive, message: error.value!),
        ],
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerRight,
          child: MButton(
            size: MButtonSize.sm,
            onPressed: busy.value ? null : submit,
            child: Text(busy.value ? 'Adding...' : 'Add property'),
          ),
        ),
      ],
    );
  }
}

/// The status or tag options of a relation, shown on the relation's own
/// page: rename one, change its color, remove it, or add another.
class _RelationOptionsEditor extends ConsumerWidget {
  const _RelationOptionsEditor({required this.relation, required this.spaceId});

  final ObjectMeta relation;
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metas =
        ref.watch(objectsProvider(spaceId)).valueOrNull ?? const <ObjectMeta>[];
    final keys = relationKeysOf(relation);
    final options = relationOptionsFor(metas, keys);
    final createKey =
        relation.details['uniqueKey'] ?? relation.details['relationKey'] ?? '';
    final theme = MTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text('Options', style: theme.typography.label),
        ),
        const SizedBox(height: 10),
        if (options.isEmpty)
          Text(
            'No options yet',
            style: theme.typography.bodySmall.copyWith(
              color: theme.colors.mutedForeground,
            ),
          ),
        for (final option in options) ...<Widget>[
          // Its own node, so each row reads apart from the heading.
          Semantics(
            container: true,
            child: _OptionRow(key: ValueKey<String>(option.id), option: option),
          ),
          const SizedBox(height: 8),
        ],
        const SizedBox(height: 4),
        _NewOptionField(relationKey: createKey, enabled: createKey.isNotEmpty),
      ],
    );
  }
}

String _colorLabel(String color) => color == 'default'
    ? 'No color'
    : '${color[0].toUpperCase()}${color.substring(1)}';

class _OptionRow extends HookConsumerWidget {
  const _OptionRow({super.key, required this.option});

  final ObjectMeta option;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = useMController<String>(option.displayName);
    final focusNode = useFocusNode();
    final busy = useState(false);
    final error = useState<String?>(null);
    final color =
        option.details['relationOptionColor'] ?? option.details['color'];

    Future<void> run(Future<void> Function() action) async {
      busy.value = true;
      error.value = null;
      try {
        await action();
      } catch (exception) {
        if (context.mounted) {
          error.value = failureMessage(
            'Could not change the option. Try again.',
            exception,
          );
        }
      } finally {
        if (context.mounted) busy.value = false;
      }
    }

    Future<void> rename() async {
      final value = name.value.trim();
      if (value.isEmpty || value == option.displayName || busy.value) return;
      await run(
        () => ref
            .read(objectsControllerProvider)
            .editRelationOption(option.id, name: value),
      );
    }

    final latestRename = useRef(rename);
    latestRename.value = rename;
    useEffect(() {
      void renameOnBlur() {
        if (!focusNode.hasFocus) unawaited(latestRename.value());
      }

      focusNode.addListener(renameOnBlur);
      return () => focusNode.removeListener(renameOnBlur);
    }, <Object?>[focusNode]);

    Future<void> remove() async {
      final confirmed = await showMConfirmDialog(
        context,
        title: 'Remove "${option.displayName}"?',
        message:
            'Pages that use it show it as unavailable. This cannot be '
            'undone.',
        confirmLabel: 'Remove',
        confirmVariant: MButtonVariant.destructive,
      );
      if (!confirmed) return;
      await run(
        () =>
            ref.read(objectsControllerProvider).deleteRelationOption(option.id),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              flex: 3,
              child: MTextField(
                controller: name,
                focusNode: focusNode,
                semanticLabel: 'Option name',
                enabled: !busy.value,
                onSubmitted: (_) => rename(),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 2,
              child: MSelect<String>(
                items: <MSelectItem<String>>[
                  for (final value in optionColorPalette)
                    MSelectItem(value: value, label: _colorLabel(value)),
                ],
                initialValue: optionColorPalette.contains(color) ? color : null,
                placeholder: 'Color',
                semanticLabel: 'Color of ${option.displayName}',
                enabled: !busy.value,
                onChanged: (value) {
                  if (value == null || value == color) return;
                  unawaited(
                    run(
                      () => ref
                          .read(objectsControllerProvider)
                          .editRelationOption(option.id, color: value),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(width: 4),
            MIconButton(
              icon: MIconData.trash,
              label: 'Remove ${option.displayName}',
              size: MButtonSize.sm,
              variant: MButtonVariant.destructiveGhost,
              onPressed: busy.value ? null : remove,
            ),
          ],
        ),
        if (error.value != null) ...<Widget>[
          const SizedBox(height: 8),
          MAlert(variant: MAlertVariant.destructive, message: error.value!),
        ],
      ],
    );
  }
}

/// Opens [objectId] in the editor, from wherever in the app it was linked.
void openObjectInApp(WidgetRef ref, String objectId) {
  ref.read(pendingObjectSelectionProvider.notifier).state = objectId;
}

/// A property value as it reads best: coloured labels for a status or
/// tags, a link for an object, and plain text for the rest.
class _RelationValueView extends ConsumerWidget {
  const _RelationValueView({required this.view, required this.objectLabels});

  final ReplayedRelationView view;
  final Map<String, ObjectMeta> objectLabels;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    switch (view.format) {
      case RelationFormat.status when view.statusName != null:
        return OptionBadge(name: view.statusName!, color: view.statusColor);
      case RelationFormat.tag when view.tagOptions.isNotEmpty:
        return Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final option in view.tagOptions)
              OptionBadge(
                name: option.name ?? 'Unavailable tag',
                color: option.color,
              ),
          ],
        );
      case RelationFormat.object:
        final target = objectLabels[view.objectIdValue];
        if (target != null) {
          return _ObjectLinkButton(target: target);
        }
      default:
    }
    return Text(_formatRelationValue(view, objectLabels: objectLabels));
  }
}

class _ObjectLinkButton extends ConsumerWidget {
  const _ObjectLinkButton({required this.target, this.prefix = ''});

  final ObjectMeta target;
  final String prefix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = MTheme.of(context);
    return Align(
      alignment: Alignment.centerLeft,
      widthFactor: 1,
      heightFactor: 1,
      child: MButton(
        variant: MButtonVariant.ghost,
        size: MButtonSize.xs,
        semanticLabel: 'Open ${target.displayName}',
        onPressed: () => openObjectInApp(ref, target.id),
        child: Text(
          '$prefix${target.displayName}',
          overflow: TextOverflow.ellipsis,
          style: theme.typography.bodySmall.copyWith(
            color: theme.colors.primary,
          ),
        ),
      ),
    );
  }
}

/// What an object is at a glance, under its title: its type, its status
/// and tags, and the template it was made from.
class _ObjectSummary extends ConsumerWidget {
  const _ObjectSummary({
    required this.meta,
    required this.objectId,
    required this.spaceId,
  });

  final ObjectMeta meta;
  final String objectId;
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = MTheme.of(context);
    final metas =
        ref.watch(objectsProvider(spaceId)).valueOrNull ?? const <ObjectMeta>[];
    final relations =
        ref.watch(objectRelationsProvider(objectId)).valueOrNull?.relations ??
        const <ReplayedRelationView>[];
    final template = metas
        .where((m) => m.id == meta.details['sourceObject'])
        .firstOrNull;
    final kind = friendlyObjectType(meta);
    final chips = <Widget>[
      if (kind != 'Page')
        Text(
          kind,
          style: theme.typography.bodySmall.copyWith(
            color: theme.colors.mutedForeground,
          ),
        ),
      for (final view in relations)
        if (view.format == RelationFormat.status && view.statusName != null)
          OptionBadge(name: view.statusName!, color: view.statusColor)
        else if (view.format == RelationFormat.tag)
          for (final option in view.tagOptions)
            if (option.name != null)
              OptionBadge(name: option.name!, color: option.color),
      for (final view in relations)
        if ((view.format == RelationFormat.longtext ||
                view.format == RelationFormat.shorttext) &&
            (view.stringValue?.isNotEmpty ?? false) &&
            view.stringValue!.length <= 60)
          Text(
            '${_humanizeKey(view.key)}: ${view.stringValue}',
            style: theme.typography.bodySmall.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        else if (view.format == RelationFormat.date && view.dateValue != null)
          Text(
            '${_humanizeKey(view.key)} ${_formatRelationValue(view)}',
            style: theme.typography.bodySmall.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        else if (view.format == RelationFormat.object)
          if (metas.where((m) => m.id == view.objectIdValue).firstOrNull
              case final target?)
            _ObjectLinkButton(
              target: target,
              prefix: '${_humanizeKey(view.key)}: ',
            ),
    ];
    if (chips.isEmpty && template == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 16),
      child: Semantics(
        container: true,
        child: Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            ...chips,
            if (template != null)
              _ObjectLinkButton(
                target: template,
                prefix: 'Made from template: ',
              ),
          ],
        ),
      ),
    );
  }
}

/// One object in a list of related objects: its name, type and status.
class _ObjectListRow extends ConsumerWidget {
  const _ObjectListRow({required this.meta, this.showType = true, super.key});

  final ObjectMeta meta;
  final bool showType;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status =
        (ref.watch(objectRelationsProvider(meta.id)).valueOrNull?.relations ??
                const <ReplayedRelationView>[])
            .where(
              (view) =>
                  view.format == RelationFormat.status &&
                  view.statusName != null,
            )
            .firstOrNull;
    return MListTile(
      title: Text(meta.displayName, overflow: TextOverflow.ellipsis),
      subtitle: showType ? Text(friendlyObjectType(meta)) : null,
      trailing: status == null
          ? null
          : OptionBadge(name: status.statusName!, color: status.statusColor),
      semanticLabel: 'Open ${meta.displayName}',
      onTap: () => openObjectInApp(ref, meta.id),
      style: const MListTileStyleDelta(
        padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      ),
    );
  }
}

class _RelatedObjects extends StatelessWidget {
  const _RelatedObjects({
    required this.title,
    required this.objects,
    required this.empty,
    this.showType = true,
  });

  final String title;
  final List<ObjectMeta> objects;
  final String empty;

  /// Whether rows name their type. Under a type, every row has that type.
  final bool showType;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Semantics(
          header: true,
          child: Text(title, style: theme.typography.label),
        ),
        const SizedBox(height: 6),
        if (objects.isEmpty)
          Text(
            empty,
            style: theme.typography.bodySmall.copyWith(
              color: theme.colors.mutedForeground,
            ),
          )
        else
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: theme.colors.border),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                for (var i = 0; i < objects.length; i++) ...<Widget>[
                  if (i > 0) const MDivider(),
                  _ObjectListRow(
                    key: ValueKey<String>(objects[i].id),
                    meta: objects[i],
                    showType: showType,
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }
}

/// A collection's members, in collection order, each one opening it.
class _CollectionItems extends ConsumerWidget {
  const _CollectionItems({required this.collection, required this.spaceId});

  final ObjectMeta collection;
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final metas = <String, ObjectMeta>{
      for (final meta
          in ref.watch(objectsProvider(spaceId)).valueOrNull ??
              const <ObjectMeta>[])
        meta.id: meta,
    };
    final members = <ObjectMeta>[
      for (final id in collection.collectionMemberIds)
        if (metas[id] case final meta?) meta,
    ];
    return _RelatedObjects(
      title: 'Items',
      objects: members,
      empty: 'This collection is empty.',
    );
  }
}

/// A type's templates and the objects that have it.
class _TypeObjects extends ConsumerWidget {
  const _TypeObjects({required this.type, required this.spaceId});

  final ObjectMeta type;
  final String spaceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final key = type.details['uniqueKey'];
    final metas =
        ref.watch(objectsProvider(spaceId)).valueOrNull ?? const <ObjectMeta>[];
    if (key == null || key.isEmpty) return const SizedBox.shrink();
    final templates = <ObjectMeta>[
      for (final meta in metas)
        if (meta.types.contains('ot-template') &&
            (meta.types.contains(key) ||
                meta.details['targetObjectType'] == type.id))
          meta,
    ];
    final objects = <ObjectMeta>[
      for (final meta in metas)
        if (isPageObject(meta) && meta.types.contains(key)) meta,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _RelatedObjects(
          title: 'Templates',
          objects: templates,
          empty: 'No templates for this type.',
          showType: false,
        ),
        const SizedBox(height: 20),
        _RelatedObjects(
          title: 'Objects of this type',
          objects: objects,
          empty: 'Nothing has this type yet.',
          showType: false,
        ),
      ],
    );
  }
}
