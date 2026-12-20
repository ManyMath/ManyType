import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart' show ObjectMeta, structuralRelationKeys;
import 'package:manyui/manyui.dart';
import 'package:manyui_hooks/manyui_hooks.dart';

import '../state/accounts_providers.dart';
import '../state/guest_demo.dart';
import '../state/objects_providers.dart';
import '../state/session_provider.dart';
import '../state/sync_controller.dart';
import '../theme.dart';
import 'account_page.dart';
import 'new_object_dialog.dart';
import 'object_detail.dart';
import 'sync_dialog.dart';
import '../branding.dart';
import '../failure.dart';

final objectSearchQueryProvider = StateProvider<String>((ref) => '');
final librarySectionProvider = StateProvider<LibrarySection>(
  (ref) => LibrarySection.pages,
);

/// Window width from which the workspace shows sidebar, list and editor side
/// by side.
const double _wideLayoutMinWidth = 1080;

class HomePage extends HookConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = MTheme.of(context);
    final account = ref.watch(currentAccountProvider).valueOrNull;
    final session = ref.watch(sessionProvider);
    final syncState = ref.watch(
      syncControllerProvider(account?.id ?? 'opening-account'),
    );
    final demoState = ref.watch(guestDemoStateProvider);
    final pendingObjectSelection = ref.watch(pendingObjectSelectionProvider);
    final section = ref.watch(librarySectionProvider);
    final selectedObjectId = useState<String?>(null);
    final showAccount = useState(false);
    final navigationCollapsed = useState(false);
    final libraryCollapsed = useState(false);
    final pageMaximized = useState(false);
    final paneSizes = useMController<List<double>>(const <double>[0.36, 0.64]);
    final windowWidth = MediaQuery.sizeOf(context).width;
    // The wide layout has the sidebar, which already leads to Account and
    // Sync. The header only carries those two where there is no sidebar.
    final hasSidebar = windowWidth >= _wideLayoutMinWidth;
    final isLegacySharedDemo = isLegacySharedDemoAccountId(account?.id);

    void selectSection(LibrarySection next) {
      ref.read(librarySectionProvider.notifier).state = next;
      showAccount.value = false;
      selectedObjectId.value = null;
      libraryCollapsed.value = false;
      pageMaximized.value = false;
    }

    void selectObjectAfterFocusSettles(String? objectId) {
      if (objectId == null) pageMaximized.value = false;
      FocusManager.instance.primaryFocus?.unfocus();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) return;
        FocusManager.instance.primaryFocus?.unfocus();
        // Allow the focus tree to complete a layout without the clicked
        // control before replacing the compact list/detail subtree. Flutter
        // web otherwise may ask focus traversal for a disposed RenderBox.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (context.mounted) selectedObjectId.value = objectId;
        });
        // A post-frame callback does not ask for a frame. Without this an
        // idle window (a click with no pointer movement after it, or Enter
        // on a row) waits for some unrelated repaint before it switches.
        WidgetsBinding.instance.scheduleFrame();
      });
      WidgetsBinding.instance.scheduleFrame();
    }

    useEffect(() {
      if (pendingObjectSelection == null) return null;
      selectedObjectId.value = pendingObjectSelection;
      showAccount.value = false;
      libraryCollapsed.value = false;
      pageMaximized.value = false;
      Future<void>.microtask(() {
        ref.read(librarySectionProvider.notifier).state = LibrarySection.pages;
        ref.read(pendingObjectSelectionProvider.notifier).state = null;
      });
      return null;
    }, <Object?>[pendingObjectSelection]);

    final maximizeActive =
        pageMaximized.value && selectedObjectId.value != null;

    return MScaffold(
      header: maximizeActive
          ? null
          : MAppHeader(
              leading: const ExcludeSemantics(child: ManyTypeMark()),
              title: 'ManyType',
              // On a phone the account name truncates first, then the
              // status, so everything stays on one row.
              subtitle: account?.displayName,
              status: isLegacySharedDemo
                  ? const MBadge(
                      variant: MBadgeVariant.destructive,
                      child: Text('Legacy shared demo'),
                    )
                  : _syncAttentionBadge(syncState),
              compactStatus: isLegacySharedDemo
                  ? const MBadge(
                      variant: MBadgeVariant.destructive,
                      child: Text('Legacy demo'),
                    )
                  : _syncAttentionBadge(syncState, compact: true),
              actions: <Widget>[
                if (!hasSidebar &&
                    session.valueOrNull != null &&
                    account != null &&
                    !isLegacySharedDemo &&
                    syncState.supported)
                  MIconButton(
                    icon: MIconData.refresh,
                    label: 'Configure sync',
                    size: MButtonSize.sm,
                    onPressed: syncState.busy
                        ? null
                        : () => showSyncDialog(
                            context,
                            accountId: account.id,
                            spaceId: session.valueOrNull!.identity.spaceId,
                          ),
                  ),
                const ThemeToggleButton(),
                // Session controls come last.
                if (!hasSidebar && account != null)
                  MIconButton(
                    icon: MIconData.users,
                    label: 'Open account settings for ${account.displayName}',
                    size: MButtonSize.sm,
                    onPressed: () {
                      selectedObjectId.value = null;
                      showAccount.value = true;
                      pageMaximized.value = false;
                    },
                  ),
              ],
            ),
      body: session.when(
        loading: () => const Center(
          child: MLoadingState(message: 'Opening local workspace'),
        ),
        error: (e, _) => Center(
          child: MAlert(
            variant: MAlertVariant.destructive,
            message: failureMessage(
              'Could not open the workspace. Reload ManyType to try again.',
              e,
            ),
            maxWidth: 420,
          ),
        ),
        data: (open) {
          if (open == null) return const SizedBox.shrink();
          final spaceId = open.identity.spaceId;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              if (demoState.status == GuestDemoStatus.preparing)
                _WorkspaceNotice(
                  message:
                      demoState.message ?? 'Preparing the demo workspace...',
                  busy: true,
                )
              else if (demoState.status == GuestDemoStatus.failed)
                _WorkspaceNotice(
                  message:
                      demoState.message ??
                      'The demo workspace could not be prepared.',
                  destructive: true,
                ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    final wide = constraints.maxWidth >= _wideLayoutMinWidth;
                    final listPane = _LibraryPane(
                      spaceId: spaceId,
                      section: section,
                      compactNavigation: !wide,
                      selectedObjectId: selectedObjectId.value,
                      onSelect: (id) => selectObjectAfterFocusSettles(id),
                      onSectionChanged: selectSection,
                      onCollapse: wide
                          ? () => libraryCollapsed.value = true
                          : null,
                    );
                    final accountView = AccountView(
                      spaceId: spaceId,
                      isLegacySharedDemo: isLegacySharedDemo,
                      onBack: () => showAccount.value = false,
                    );
                    final detail = showAccount.value
                        ? accountView
                        : selectedObjectId.value == null
                        ? _EmptyDetailHint(section: section)
                        : ObjectDetailView(
                            key: ValueKey<String>(selectedObjectId.value!),
                            objectId: selectedObjectId.value!,
                            spaceId: spaceId,
                            maximized: maximizeActive,
                            onToggleMaximized: section == LibrarySection.pages
                                ? () =>
                                      pageMaximized.value = !pageMaximized.value
                                : null,
                            onBack: wide
                                ? null
                                : () => selectObjectAfterFocusSettles(null),
                            onDeleted: () {
                              pageMaximized.value = false;
                              selectObjectAfterFocusSettles(null);
                            },
                          );

                    if (!wide) {
                      if (showAccount.value || selectedObjectId.value != null) {
                        return detail;
                      }
                      return listPane;
                    }

                    if (maximizeActive) {
                      return KeyedSubtree(
                        key: const ValueKey<String>('maximized-page'),
                        child: _DetailSurface(child: detail),
                      );
                    }

                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        SizedBox(
                          key: const ValueKey<String>('workspace-navigation'),
                          width: navigationCollapsed.value ? 60 : 232,
                          child: _WorkspaceSidebar(
                            spaceId: spaceId,
                            section: section,
                            syncState: syncState,
                            showAccount: showAccount.value,
                            selectedObjectId: selectedObjectId.value,
                            onOpenObject: (id) {
                              ref
                                      .read(
                                        pendingObjectSelectionProvider.notifier,
                                      )
                                      .state =
                                  id;
                            },
                            isLegacySharedDemo: isLegacySharedDemo,
                            collapsed: navigationCollapsed.value,
                            onToggleCollapsed: () => navigationCollapsed.value =
                                !navigationCollapsed.value,
                            onSectionChanged: selectSection,
                            onShowAccount: account == null
                                ? null
                                : () {
                                    selectedObjectId.value = null;
                                    showAccount.value = true;
                                    pageMaximized.value = false;
                                  },
                            // Where sync cannot run, the Account page says
                            // so once instead of a dead navigation entry.
                            onOpenSync:
                                account == null ||
                                    isLegacySharedDemo ||
                                    !syncState.supported
                                ? null
                                : () => showSyncDialog(
                                    context,
                                    accountId: account.id,
                                    spaceId: spaceId,
                                  ),
                          ),
                        ),
                        _PaneDivider(color: theme.colors.border),
                        Expanded(
                          child: libraryCollapsed.value
                              ? Row(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: <Widget>[
                                    _CollapsedLibraryRail(
                                      section: section,
                                      onExpand: () =>
                                          libraryCollapsed.value = false,
                                    ),
                                    _PaneDivider(color: theme.colors.border),
                                    Expanded(
                                      child: KeyedSubtree(
                                        key: const ValueKey<String>(
                                          'editor-detail',
                                        ),
                                        child: _DetailSurface(child: detail),
                                      ),
                                    ),
                                  ],
                                )
                              : KeyedSubtree(
                                  key: const ValueKey<String>(
                                    'library-browser',
                                  ),
                                  child: MResizable(
                                    semanticLabel: 'Library and editor panes',
                                    controller: paneSizes,
                                    children: <MResizableChild>[
                                      MResizableChild(
                                        id: 'library',
                                        minSize: 0.32,
                                        maxSize: 0.48,
                                        child: listPane,
                                      ),
                                      MResizableChild(
                                        id: 'editor',
                                        minSize: 0.5,
                                        child: _DetailSurface(child: detail),
                                      ),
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
        },
      ),
    );
  }
}

class _WorkspaceNotice extends StatelessWidget {
  const _WorkspaceNotice({
    required this.message,
    this.busy = false,
    this.destructive = false,
  });

  final String message;
  final bool busy;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: MAlert(
        variant: destructive
            ? MAlertVariant.destructive
            : MAlertVariant.neutral,
        message: message,
        leading: busy
            ? const SizedBox.square(
                dimension: 16,
                child: MCircularProgress.indeterminate(),
              )
            : null,
      ),
    );
  }
}

class _PaneDivider extends StatelessWidget {
  const _PaneDivider({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) => Container(width: 1, color: color);
}

class _CollapsedLibraryRail extends StatelessWidget {
  const _CollapsedLibraryRail({required this.section, required this.onExpand});

  final LibrarySection section;
  final VoidCallback onExpand;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    return ColoredBox(
      key: const ValueKey<String>('library-browser-collapsed'),
      color: theme.colors.card,
      child: SizedBox(
        width: 48,
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Align(
            alignment: Alignment.topCenter,
            child: Semantics(
              expanded: false,
              child: MIconButton(
                icon: MIconData.chevronRight,
                label: 'Expand ${section.label} browser',
                size: MButtonSize.sm,
                tooltipPlacement: MTooltipPlacement.below,
                onPressed: onExpand,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _DetailSurface extends StatelessWidget {
  const _DetailSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: MTheme.of(context).colors.background,
      child: child,
    );
  }
}

class _WorkspaceSidebar extends ConsumerWidget {
  const _WorkspaceSidebar({
    required this.spaceId,
    required this.section,
    required this.syncState,
    required this.showAccount,
    required this.selectedObjectId,
    required this.onOpenObject,
    required this.isLegacySharedDemo,
    required this.collapsed,
    required this.onToggleCollapsed,
    required this.onSectionChanged,
    required this.onShowAccount,
    required this.onOpenSync,
  });

  final String spaceId;
  final LibrarySection section;
  final SyncUiState syncState;
  final bool showAccount;
  final String? selectedObjectId;
  final ValueChanged<String> onOpenObject;
  final bool isLegacySharedDemo;
  final bool collapsed;
  final VoidCallback onToggleCollapsed;
  final ValueChanged<LibrarySection> onSectionChanged;
  final VoidCallback? onShowAccount;
  final VoidCallback? onOpenSync;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = MTheme.of(context);
    final objects =
        ref.watch(objectsProvider(spaceId)).valueOrNull ?? const <ObjectMeta>[];
    int count(LibrarySection value) => objectsForSection(objects, value).length;
    final collections = <ObjectMeta>[
      for (final meta in objects)
        if (meta.isCollection && isPageObject(meta)) meta,
    ];

    if (collapsed) {
      Widget sectionAction(LibrarySection value) {
        final selected = !showAccount && section == value;
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Semantics(
            selected: selected,
            child: MIconButton(
              icon: _sectionIcon(value),
              label: '${value.label}, ${count(value)} items',
              variant: selected
                  ? MButtonVariant.secondary
                  : MButtonVariant.ghost,
              size: MButtonSize.sm,
              onPressed: () => onSectionChanged(value),
            ),
          ),
        );
      }

      return ColoredBox(
        color: theme.colors.card,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(10, 12, 10, 14),
          child: Column(
            children: <Widget>[
              Semantics(
                expanded: false,
                child: MIconButton(
                  icon: MIconData.chevronRight,
                  label: 'Expand workspace navigation',
                  size: MButtonSize.sm,
                  tooltipPlacement: MTooltipPlacement.below,
                  onPressed: onToggleCollapsed,
                ),
              ),
              const SizedBox(height: 14),
              sectionAction(LibrarySection.pages),
              sectionAction(LibrarySection.types),
              sectionAction(LibrarySection.relations),
              if (onShowAccount != null) ...<Widget>[
                const SizedBox(height: 2),
                Semantics(
                  selected: showAccount,
                  child: MIconButton(
                    icon: MIconData.users,
                    label: 'Account',
                    variant: showAccount
                        ? MButtonVariant.secondary
                        : MButtonVariant.ghost,
                    size: MButtonSize.sm,
                    onPressed: onShowAccount,
                  ),
                ),
              ],
              if (onOpenSync != null) ...<Widget>[
                const SizedBox(height: 8),
                MIconButton(
                  icon: MIconData.refresh,
                  label: 'Sync: ${_syncSummary(syncState.status)}',
                  size: MButtonSize.sm,
                  onPressed: onOpenSync,
                ),
              ],
            ],
          ),
        ),
      );
    }

    return ColoredBox(
      color: theme.colors.card,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            // The workspace name is in the app header, which also shows it
            // while this sidebar is collapsed.
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.only(right: 8),
                child: Semantics(
                  expanded: true,
                  child: MIconButton(
                    icon: MIconData.chevronLeft,
                    label: 'Collapse workspace navigation',
                    size: MButtonSize.xs,
                    tooltipPlacement: MTooltipPlacement.below,
                    onPressed: onToggleCollapsed,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            _SidebarRow(
              icon: MIconData.fileText,
              label: 'Pages',
              count: count(LibrarySection.pages),
              selected: !showAccount && section == LibrarySection.pages,
              onTap: () => onSectionChanged(LibrarySection.pages),
            ),
            _SidebarRow(
              icon: MIconData.shapes,
              label: 'Types',
              count: count(LibrarySection.types),
              selected: !showAccount && section == LibrarySection.types,
              onTap: () => onSectionChanged(LibrarySection.types),
            ),
            _SidebarRow(
              icon: MIconData.link,
              label: 'Relations',
              count: count(LibrarySection.relations),
              selected: !showAccount && section == LibrarySection.relations,
              onTap: () => onSectionChanged(LibrarySection.relations),
            ),
            if (onShowAccount != null)
              _SidebarRow(
                icon: MIconData.users,
                label: 'Account',
                selected: showAccount,
                onTap: onShowAccount!,
              ),
            if (collections.isNotEmpty) ...<Widget>[
              const SizedBox(height: 14),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                child: Semantics(
                  header: true,
                  child: Text(
                    'Collections',
                    style: theme.typography.caption.copyWith(
                      color: theme.colors.mutedForeground,
                    ),
                  ),
                ),
              ),
              for (final collection in collections)
                _SidebarRow(
                  icon: MIconData.folder,
                  label: collection.displayName,
                  count: collection.collectionMemberCount,
                  selected: !showAccount && selectedObjectId == collection.id,
                  onTap: () => onOpenObject(collection.id),
                ),
            ],
            const SizedBox(height: 14),
            if (isLegacySharedDemo)
              const MAlert(
                variant: MAlertVariant.destructive,
                title: 'Legacy shared demo',
                message:
                    'This old demo identity is public. Switch accounts or '
                    'forget it before storing private information.',
              )
            else if (onOpenSync != null)
              MListTile(
                leading: const MIcon(MIconData.refresh, size: 16),
                title: const Text('Sync'),
                subtitle: switch (_syncAttention(syncState.status)) {
                  final note? => Text(note),
                  null => null,
                },
                semanticLabel: 'Open sync settings',
                onTap: onOpenSync,
                style: const MListTileStyleDelta(
                  padding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _SidebarRow extends StatelessWidget {
  const _SidebarRow({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.count,
  });

  final MIconData icon;
  final String label;
  final int? count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = MTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: MListTile(
        leading: MIcon(icon, size: 16),
        title: Text(label),
        trailing: count == null
            ? null
            : Text(
                '$count',
                style: theme.typography.caption.copyWith(
                  color: theme.colors.mutedForeground,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
        selected: selected,
        semanticLabel: '$label${count == null ? '' : ', $count'}',
        onTap: onTap,
        style: const MListTileStyleDelta(
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
      ),
    );
  }
}

class _LibraryPane extends ConsumerWidget {
  const _LibraryPane({
    required this.spaceId,
    required this.section,
    required this.compactNavigation,
    required this.selectedObjectId,
    required this.onSelect,
    required this.onSectionChanged,
    this.onCollapse,
  });

  final String spaceId;
  final LibrarySection section;
  final bool compactNavigation;
  final String? selectedObjectId;
  final ValueChanged<String> onSelect;
  final ValueChanged<LibrarySection> onSectionChanged;
  final VoidCallback? onCollapse;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = MTheme.of(context);
    final objects = ref.watch(objectsProvider(spaceId));
    final query = ref.watch(objectSearchQueryProvider);

    Future<void> create() async {
      final objectId = await showNewObjectDialog(
        context,
        spaceId: spaceId,
        section: section,
      );
      if (objectId != null) onSelect(objectId);
    }

    return ColoredBox(
      color: theme.colors.background,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            if (compactNavigation) ...<Widget>[
              MSegmentedControl<LibrarySection>(
                fullWidth: true,
                value: section,
                items: <MSegmentedItem<LibrarySection>>[
                  for (final value in LibrarySection.values)
                    MSegmentedItem(value: value, label: value.label),
                ],
                onChanged: onSectionChanged,
              ),
              const SizedBox(height: 16),
            ],
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    section.label,
                    style: theme.typography.headlineSmall,
                  ),
                ),
                if (onCollapse != null) ...<Widget>[
                  Semantics(
                    expanded: true,
                    child: MIconButton(
                      icon: MIconData.chevronLeft,
                      label: 'Collapse ${section.label} browser',
                      size: MButtonSize.sm,
                      tooltipPlacement: MTooltipPlacement.below,
                      onPressed: onCollapse,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                MButton(
                  size: MButtonSize.sm,
                  onPressed: create,
                  child: Text('New ${section.singularLabel}'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _SearchField(query: query, section: section),
            const SizedBox(height: 12),
            Expanded(
              child: objects.when(
                loading: () => const MLoadingState(
                  message: 'Loading workspace',
                  alignment: MLoadingStateAlignment.start,
                ),
                error: (e, _) => MAlert(
                  variant: MAlertVariant.destructive,
                  message: failureMessage(
                    'Could not load ${section.label.toLowerCase()}.',
                    e,
                  ),
                ),
                data: (allObjects) {
                  final sectionObjects = objectsForSection(allObjects, section);
                  final filtered = filterObjectsForSearch(
                    sectionObjects,
                    query,
                    objectNames: <String, String>{
                      for (final meta in allObjects) meta.id: meta.displayName,
                    },
                  );
                  if (sectionObjects.isEmpty) {
                    // The "New ..." button right above says what to do.
                    return MEmptyState(
                      title: 'No ${section.label.toLowerCase()} yet',
                      alignment: MEmptyStateAlignment.start,
                    );
                  }
                  if (filtered.isEmpty) {
                    return MEmptyState(
                      title: 'Nothing matches "$query"',
                      alignment: MEmptyStateAlignment.start,
                    );
                  }
                  return ListView.separated(
                    padding: const EdgeInsets.only(bottom: 16),
                    itemCount: filtered.length,
                    separatorBuilder: (_, __) => const MDivider(),
                    itemBuilder: (context, index) {
                      final meta = filtered[index];
                      return _ObjectTile(
                        meta: meta,
                        selected: meta.id == selectedObjectId,
                        onTap: () => onSelect(meta.id),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

MIconData _sectionIcon(LibrarySection section) => switch (section) {
  LibrarySection.pages => MIconData.fileText,
  LibrarySection.types => MIconData.shapes,
  LibrarySection.relations => MIconData.link,
};

class _SearchField extends HookConsumerWidget {
  const _SearchField({required this.query, required this.section});

  final String query;
  final LibrarySection section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = useMController<String>(query);
    return MTextField(
      controller: controller,
      leading: const MIcon(
        MIconData.search,
        size: 16,
        excludeFromSemantics: true,
      ),
      placeholder: 'Search ${section.label.toLowerCase()}',
      semanticLabel: 'Search ${section.label.toLowerCase()}',
      onChanged: (value) =>
          ref.read(objectSearchQueryProvider.notifier).state = value,
    );
  }
}

/// The objects in [metas] whose name, type or property values contain
/// [query]. Only what the person can see is searched: built-in metadata such
/// as ids, creator and timestamps is skipped, and a property that points at
/// another object matches on that object's name from [objectNames].
@visibleForTesting
List<ObjectMeta> filterObjectsForSearch(
  List<ObjectMeta> metas,
  String query, {
  Map<String, String> objectNames = const <String, String>{},
}) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return metas;
  return metas
      .where((meta) {
        if (meta.displayName.toLowerCase().contains(q) ||
            friendlyObjectType(meta).toLowerCase().contains(q)) {
          return true;
        }
        for (final entry in meta.details.entries) {
          if (structuralRelationKeys.contains(entry.key) ||
              entry.key.startsWith('_')) {
            continue;
          }
          final value = objectNames[entry.value] ?? entry.value;
          if (value.toLowerCase().contains(q)) return true;
        }
        return false;
      })
      .toList(growable: false);
}

class _ObjectTile extends StatelessWidget {
  const _ObjectTile({
    required this.meta,
    required this.selected,
    required this.onTap,
  });

  final ObjectMeta meta;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // A page row names the page's type and a relation row its value
    // format. A type row needs nothing under its name.
    final format = meta.details['relationFormat'];
    final subtitle = isTypeObject(meta)
        ? null
        : isRelationObject(meta)
        ? (format == null || format.isEmpty
              ? null
              : relationFormatLabel(format))
        : friendlyObjectType(meta);

    return MListTile(
      title: Text(
        meta.displayName,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: subtitle == null
          ? null
          : Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
      selected: selected,
      onTap: onTap,
      semanticLabel: 'Open ${friendlyObjectType(meta)} ${meta.displayName}',
    );
  }
}

class _EmptyDetailHint extends StatelessWidget {
  const _EmptyDetailHint({required this.section});

  final LibrarySection section;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: MEmptyState(title: 'Select a ${section.singularLabel}'),
    );
  }
}

/// The header's sync badge, or null when sync needs no attention. The
/// [compact] form is short enough to share a phone's header row with the
/// name and its buttons.
Widget? _syncAttentionBadge(SyncUiState state, {bool compact = false}) {
  final (variant, label) = switch (state.status) {
    SyncUiStatus.failed => (MBadgeVariant.destructive, 'Sync error'),
    SyncUiStatus.probing => (
      MBadgeVariant.secondary,
      compact ? 'Testing' : 'Testing...',
    ),
    SyncUiStatus.syncing => (
      MBadgeVariant.secondary,
      compact ? 'Syncing' : 'Syncing...',
    ),
    SyncUiStatus.localChangesPending => (
      MBadgeVariant.secondary,
      compact ? 'Unsynced' : 'Changes pending',
    ),
    SyncUiStatus.unsupported ||
    SyncUiStatus.unconfigured ||
    SyncUiStatus.ready ||
    SyncUiStatus.probeSucceeded ||
    SyncUiStatus.syncSucceeded => (null, null),
  };
  if (variant == null || label == null) return null;
  return MBadge(variant: variant, child: Text(label));
}

String _syncSummary(SyncUiStatus status) => switch (status) {
  SyncUiStatus.unsupported =>
    kIsWeb ? 'Unavailable in browser' : 'Unavailable on this platform',
  SyncUiStatus.unconfigured => 'Not configured',
  SyncUiStatus.ready => 'Configured',
  SyncUiStatus.probing => 'Testing connection',
  SyncUiStatus.syncing => 'Syncing',
  SyncUiStatus.probeSucceeded => 'Connected',
  SyncUiStatus.syncSucceeded => 'Up to date',
  SyncUiStatus.localChangesPending => 'Waiting to sync',
  SyncUiStatus.failed => 'Needs attention',
};

/// The Sync row's second line: only for a state worth a look. Not set up,
/// set up, connected and up to date are normal and get none.
String? _syncAttention(SyncUiStatus status) => switch (status) {
  SyncUiStatus.probing ||
  SyncUiStatus.syncing ||
  SyncUiStatus.localChangesPending ||
  SyncUiStatus.failed => _syncSummary(status),
  SyncUiStatus.unsupported ||
  SyncUiStatus.unconfigured ||
  SyncUiStatus.ready ||
  SyncUiStatus.probeSucceeded ||
  SyncUiStatus.syncSucceeded => null,
};
