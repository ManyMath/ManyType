import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:anytype/anytype.dart';
import 'package:manytype_protocol/models.dart'
    show Block_Content_Text_Style, Block_Position;

import 'accounts_providers.dart';
import 'demo_workspace.dart';
import 'session_provider.dart';
import 'sync_controller.dart';

@visibleForTesting
const demoTemplatePageTitle = 'Sample page';

/// The starter page's title before it was renamed. A seed that was
/// interrupted under this title is still found and finished.
@visibleForTesting
const legacyDemoTemplatePageTitle = 'Welcome to your ManyType workspace';

@visibleForTesting
const demoTemplateIntroText =
    'Use this sample page to try editing, organizing, and deleting content.';

@visibleForTesting
const demoTemplateTaskText = 'Create your first page';

/// The marker a finished v1 starter page carries. Accounts seeded with v1
/// keep their single page; only new demo accounts get the v2 workspace.
const demoTemplateMarkerKey = demoWorkspaceMarkerKey;
const demoTemplateMarkerValue = 'v1';

/// Injectable so tests can stop a v2 seed after any write.
final demoSeedWriteObserverProvider = Provider<DemoSeedWriteObserver?>(
  (ref) => null,
);

typedef DemoTemplateBlockInserter =
    Future<InsertBlockResult> Function(
      ManytypeSession session,
      String objectId, {
      required String text,
      required NewBlockKind kind,
    });

/// Injectable only so failure/retry behavior can be proven without replacing
/// the production database or offline command implementation.
final demoTemplateBlockInserterProvider = Provider<DemoTemplateBlockInserter>(
  (ref) =>
      (session, objectId, {required text, required kind}) => insertBlockOffline(
        objectId,
        session.db,
        session.config,
        text: text,
        kind: kind,
        identityOverride: session.identity,
      ),
);

enum GuestDemoStatus { idle, preparing, ready, failed }

class GuestDemoUiState {
  const GuestDemoUiState({this.status = GuestDemoStatus.idle, this.message});

  final GuestDemoStatus status;
  final String? message;
}

final guestDemoStateProvider = StateProvider<GuestDemoUiState>(
  (ref) => const GuestDemoUiState(),
);

final pendingObjectSelectionProvider = StateProvider<String?>((ref) => null);

/// Resumes an interrupted starter-template seed before Home mounts its object
/// list. The account-level pending flag makes this work across browser reloads;
/// Riverpod coalesces concurrent reads of the same account family instance.
final starterTemplateRecoveryProvider = FutureProvider.family<String?, String>((
  ref,
  accountId,
) async {
  final currentId = await ref.watch(currentAccountIdProvider.future);
  if (currentId != accountId) {
    throw StateError('starter template account is no longer current');
  }

  final accounts = await ref.watch(accountsProvider.future);
  final matches = accounts.where((account) => account.id == accountId);
  if (matches.isEmpty) {
    throw StateError('starter template account is no longer registered');
  }
  if (!matches.single.pendingStarterTemplate) {
    return null;
  }

  final objectId = await ref.read(objectsControllerProvider).seedDemoTemplate();
  if (objectId == null) {
    throw StateError('starter template account has no open session');
  }
  await ref.read(accountsControllerProvider).completeStarterTemplate(accountId);
  ref.read(pendingObjectSelectionProvider.notifier).state = objectId;
  return objectId;
});

enum LibrarySection { pages, types, relations }

extension LibrarySectionLabel on LibrarySection {
  String get label => switch (this) {
    LibrarySection.pages => 'Pages',
    LibrarySection.types => 'Types',
    LibrarySection.relations => 'Relations',
  };

  String get singularLabel => switch (this) {
    LibrarySection.pages => 'page',
    LibrarySection.types => 'type',
    LibrarySection.relations => 'relation',
  };
}

bool isTypeObject(ObjectMeta meta) => meta.types.contains('ot-objectType');

bool isRelationObject(ObjectMeta meta) => meta.types.contains('ot-relation');

bool isInternalSchemaSupportObject(ObjectMeta meta) =>
    meta.types.contains('ot-relationOption') ||
    meta.types.contains('ot-template');

bool isPageObject(ObjectMeta meta) =>
    !isTypeObject(meta) &&
    !isRelationObject(meta) &&
    !isInternalSchemaSupportObject(meta);

List<ObjectMeta> objectsForSection(
  Iterable<ObjectMeta> objects,
  LibrarySection section,
) {
  return objects
      .where((meta) {
        return switch (section) {
          LibrarySection.pages => isPageObject(meta),
          LibrarySection.types => isTypeObject(meta),
          LibrarySection.relations => isRelationObject(meta),
        };
      })
      .toList(growable: false);
}

String friendlyObjectType(ObjectMeta meta) {
  if (isTypeObject(meta)) return 'Type';
  if (isRelationObject(meta)) return 'Relation';
  if (meta.isCollection) {
    final count = meta.collectionMemberCount;
    return 'Collection - $count item${count == 1 ? '' : 's'}';
  }
  final raw = meta.type?.trim() ?? '';
  if (raw.isEmpty || raw == 'ot-page') return 'Page';
  // A type key is its name in lower case with dashes, so sentence case
  // gives the name back: 'meeting-note' reads 'Meeting note'.
  final value = raw.startsWith('ot-') ? raw.substring(3) : raw;
  final words = value
      .split(RegExp(r'[-_]'))
      .where((part) => part.isNotEmpty)
      .join(' ');
  if (words.isEmpty) return 'Page';
  return '${words[0].toUpperCase()}${words.substring(1)}';
}

/// Objects in [spaceId] via the real `listCommand`, offline (no network
/// config passed, so no sync attempt). Phase 1 only ever passes the
/// personal space id: `listCommand` always lists the identity's own space,
/// but the family key keeps invalidation scoped per space for later
/// multi-space support.
final objectsProvider = FutureProvider.family<List<ObjectMeta>, String>((
  ref,
  spaceId,
) async {
  final session = await ref.watch(sessionProvider.future);
  if (session == null) {
    return const <ObjectMeta>[];
  }
  return listCommand(
    session.db,
    session.config,
    identityOverride: session.identity,
  );
});

/// Replayed detail view for one object: `readCommand`'s rendered report
/// lines (title, kind, decrypted block contents).
final objectDetailProvider = FutureProvider.family<ReadDetailResult?, String>((
  ref,
  objectId,
) async {
  final session = await ref.watch(sessionProvider.future);
  if (session == null) {
    return null;
  }
  final result = await readCommand(
    session.db,
    session.config,
    objectId: objectId,
  );
  return result.detail;
});

/// Structured, editable block replay for one object -- the data-shaped
/// counterpart to [objectDetailProvider]'s pre-rendered text report. Backs
/// `ObjectDetailView`'s per-block TextField/Checkbox/Toggle editor.
final objectBlocksProvider =
    FutureProvider.family<ReplayedObjectBlocks?, String>((ref, objectId) async {
      final session = await ref.watch(sessionProvider.future);
      if (session == null) {
        return null;
      }
      return replayObjectBlocks(
        session.db,
        session.config,
        objectId,
        identityOverride: session.identity,
      );
    });

/// Structured relation-value replay for one object -- the data-shaped
/// counterpart to [objectDetailProvider]'s pre-rendered text-report
/// metadata lines. Backs `ObjectDetailView`'s inline "current value"
/// display so the relation editor shows what's already set instead of
/// only writing blind.
final objectRelationsProvider =
    FutureProvider.family<ReplayedObjectRelations?, String>((
      ref,
      objectId,
    ) async {
      final session = await ref.watch(sessionProvider.future);
      if (session == null) {
        return null;
      }
      return replayObjectRelations(
        session.db,
        session.config,
        objectId,
        identityOverride: session.identity,
      );
    });

/// Existing STType objects in [spaceId], for a type-picker dropdown.
/// Filters `objectsProvider`'s already-fetched metas for the
/// `ot-objectType` marker `createCommand`'s `asType` branch adds -- no new
/// core call needed, `listCommand` already surfaces this via `types`.
final spaceTypesProvider = FutureProvider.family<List<ObjectMeta>, String>((
  ref,
  spaceId,
) async {
  final metas = await ref.watch(objectsProvider(spaceId).future);
  return metas.where((m) => m.types.contains('ot-objectType')).toList();
});

/// Existing STRelation objects in [spaceId], for a relation-key picker.
/// Same shape as [spaceTypesProvider]: filters `objectsProvider`'s
/// already-fetched metas for the `ot-relation` marker `createCommand`'s
/// `asRelation` branch adds -- confirmed via a real create+list round trip
/// that `listCommand` already surfaces both the marker and the relation's
/// own `relationFormat`/`uniqueKey` details with no new core call needed
/// (relation objects get a random object id, not an `ot-`/`rel-` prefix, so
/// they aren't caught by `_extractObjectMeta`'s bundled-object filter).
final spaceRelationsProvider = FutureProvider.family<List<ObjectMeta>, String>((
  ref,
  spaceId,
) async {
  final metas = await ref.watch(objectsProvider(spaceId).future);
  return metas.where((m) => m.types.contains('ot-relation')).toList();
});

/// The keys a relation's values may be stored under: its `relationKey`
/// (the official client) and its `uniqueKey` with and without the `rel-`
/// prefix (ManyType's own relations).
Set<String> relationKeysOf(ObjectMeta relation) {
  final keys = <String>{};
  for (final raw in <String?>[
    relation.details['relationKey'],
    relation.details['uniqueKey'],
  ]) {
    if (raw == null || raw.isEmpty) continue;
    keys.add(raw);
    if (raw.startsWith('rel-')) keys.add(raw.substring(4));
  }
  return keys;
}

/// A property key with and without the `rel-` prefix, so options and
/// values written by either client match.
Set<String> relationKeyVariants(String key) => <String>{
  key,
  if (key.startsWith('rel-')) key.substring(4) else 'rel-$key',
};

/// The status or tag options of a relation stored under any of [keys], in
/// the order they were made.
List<ObjectMeta> relationOptionsFor(List<ObjectMeta> metas, Set<String> keys) =>
    <ObjectMeta>[
      for (final meta in metas)
        if (meta.types.contains('ot-relationOption') &&
            keys.contains(meta.details['relationKey']))
          meta,
    ];

/// Text-block styles `createCommand` can produce offline, plus `type`: an
/// STType object (`createCommand`'s `asType` flag) so a type-picker on
/// create has something to populate itself with -- without this, the
/// "assign an existing type" dropdown would only ever be reachable in
/// theory, with no in-app way to create the type it assigns. Same
/// reasoning for `relation`: an STRelation object (`asRelation`), so the
/// relation editor's relation-key picker has something to populate itself
/// with.
enum NewObjectKind {
  text,
  checkbox,
  numbered,
  toggle,
  quote,
  callout,
  type,
  relation,
}

extension NewObjectKindLabel on NewObjectKind {
  String get label => switch (this) {
    NewObjectKind.text => 'Text',
    NewObjectKind.checkbox => 'Checkbox',
    NewObjectKind.numbered => 'Numbered list',
    NewObjectKind.toggle => 'Toggle',
    NewObjectKind.quote => 'Quote',
    NewObjectKind.callout => 'Callout',
    NewObjectKind.type => 'Type',
    NewObjectKind.relation => 'Relation',
  };
}

/// Relation value formats `createCommand`'s `format` param understands for
/// `asRelation: true` (mirrors `create.dart`'s `_parseRelationFormat`, which
/// only accepts these lowercase names -- anything else silently falls back
/// to `longtext`).
enum NewRelationFormat { text, status, tag, date, checkbox, object }

extension NewRelationFormatLabel on NewRelationFormat {
  String get label => switch (this) {
    NewRelationFormat.text => 'Text',
    NewRelationFormat.status => 'Status',
    NewRelationFormat.tag => 'Tag',
    NewRelationFormat.date => 'Date',
    NewRelationFormat.checkbox => 'Checkbox',
    NewRelationFormat.object => 'Object',
  };

  String get wireName => switch (this) {
    NewRelationFormat.text => 'text',
    NewRelationFormat.status => 'status',
    NewRelationFormat.tag => 'tag',
    NewRelationFormat.date => 'date',
    NewRelationFormat.checkbox => 'checkbox',
    NewRelationFormat.object => 'object',
  };
}

extension NewBlockKindLabel on NewBlockKind {
  String get label => switch (this) {
    NewBlockKind.text => 'Text',
    NewBlockKind.checkbox => 'Checkbox',
    NewBlockKind.numbered => 'Numbered list',
    NewBlockKind.toggle => 'Toggle',
    NewBlockKind.quote => 'Quote',
    NewBlockKind.callout => 'Callout',
    NewBlockKind.heading => 'Heading',
    NewBlockKind.bulleted => 'Bulleted list',
    NewBlockKind.code => 'Code',
    NewBlockKind.divider => 'Divider',
  };
}

/// The block kinds the editor offers, in the order a writer reaches for
/// them.
const editorBlockKinds = <NewBlockKind>[
  NewBlockKind.text,
  NewBlockKind.heading,
  NewBlockKind.bulleted,
  NewBlockKind.numbered,
  NewBlockKind.checkbox,
  NewBlockKind.toggle,
  NewBlockKind.quote,
  NewBlockKind.callout,
  NewBlockKind.code,
  NewBlockKind.divider,
];

/// Object mutations. Create is fully offline (signed changes persisted to
/// the local Drift store); the list provider is invalidated afterwards so
/// the GUI re-queries.
class ObjectsController {
  ObjectsController(this._ref);

  final Ref _ref;
  Future<void> _mutationTail = Future<void>.value();

  Future<T> _runMutation<T>(Future<T> Function() mutation) async {
    final previous = _mutationTail;
    final release = Completer<void>();
    _mutationTail = release.future;
    await previous;
    try {
      return await mutation();
    } finally {
      release.complete();
    }
  }

  /// Creates a text object (or, with `kind: NewObjectKind.type`/`.relation`,
  /// a new STType/STRelation named [text]) in the personal space and
  /// refreshes the list. Returns null when no session is open
  /// (pre-onboarding). [assignedType] optionally assigns an existing
  /// STType object's id to a non-type object, baked into the initial
  /// snapshot's `objectTypes` + `type` detail together (see
  /// `createCommand`'s `assignedType` param) -- there is no incremental
  /// retyping path for an object already created without one.
  /// [relationFormat] only applies when `kind == NewObjectKind.relation`;
  /// defaults to `NewRelationFormat.text` (matches `createCommand`'s own
  /// `format: null` default).
  Future<CreateResult?> create(
    String text, {
    NewObjectKind kind = NewObjectKind.text,
    String? assignedType,
    NewRelationFormat? relationFormat,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await createCommand(
      text,
      session.db,
      session.config,
      checkbox: kind == NewObjectKind.checkbox,
      numberedList: kind == NewObjectKind.numbered,
      toggle: kind == NewObjectKind.toggle,
      quote: kind == NewObjectKind.quote,
      callout: kind == NewObjectKind.callout,
      asType: kind == NewObjectKind.type,
      asRelation: kind == NewObjectKind.relation,
      name: kind == NewObjectKind.type || kind == NewObjectKind.relation
          ? text
          : null,
      format: kind == NewObjectKind.relation
          ? (relationFormat ?? NewRelationFormat.text).wireName
          : null,
      assignedType: assignedType,
    );
    _ref.invalidate(objectsProvider(result.spaceId));
    return result;
  });

  /// Copies the demo workspace into the current local account and returns
  /// the id of the page it opens on.
  ///
  /// This seeds real local objects through the same offline commands the
  /// editor uses, so the demo exercises the production replay and edit
  /// paths instead of showing a static mock document. A seed that stopped
  /// part way finishes on the next call. An account that already has the
  /// v1 starter page keeps it as it is, and a v1 seed that stopped part way
  /// is finished as v1.
  Future<String?> seedDemoTemplate() => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    final metas = await listCommand(
      session.db,
      session.config,
      identityOverride: session.identity,
    );
    // A finished seed, v2 or v1, is the owner's to change: return its page
    // and write nothing.
    for (final meta in metas) {
      final marker = meta.details[demoWorkspaceMarkerKey];
      if (marker == demoWorkspaceMarkerValue ||
          marker == demoTemplateMarkerValue) {
        return meta.id;
      }
    }
    final hasV1 = metas.any(
      (meta) =>
          meta.details[demoTemplateMarkerKey] == demoTemplateMarkerValue ||
          (isPageObject(meta) &&
              (meta.displayName == demoTemplatePageTitle ||
                  meta.displayName == legacyDemoTemplatePageTitle)),
    );
    if (!hasV1) {
      await _markLocalChangesPending();
      final landingId = await DemoWorkspaceSeeder(
        db: session.db,
        config: session.config,
        identity: session.identity,
        onWrite: _ref.read(demoSeedWriteObserverProvider),
      ).run(metas: metas);
      _ref.invalidate(objectsProvider(session.identity.spaceId));
      _ref.invalidate(objectBlocksProvider);
      _ref.invalidate(objectDetailProvider);
      _ref.invalidate(objectRelationsProvider);
      return landingId;
    }
    return _seedDemoTemplateV1(session, metas);
  });

  Future<String> _seedDemoTemplateV1(
    ManytypeSession session,
    List<ObjectMeta> metas,
  ) async {
    ObjectMeta? candidate;
    var markerPresent = false;
    for (final meta in metas) {
      if (meta.details[demoTemplateMarkerKey] == demoTemplateMarkerValue) {
        candidate = meta;
        markerPresent = true;
        break;
      }
      if (candidate == null &&
          isPageObject(meta) &&
          (meta.displayName == demoTemplatePageTitle ||
              meta.displayName == legacyDemoTemplatePageTitle)) {
        candidate = meta;
      }
    }

    final String objectId;
    final String spaceId;
    final bool inspectExistingBlocks;
    await _markLocalChangesPending();
    if (candidate != null) {
      objectId = candidate.id;
      spaceId = session.identity.spaceId;
      inspectExistingBlocks = true;
    } else {
      final created = await createCommand(
        demoTemplatePageTitle,
        session.db,
        session.config,
        identityOverride: session.identity,
      );
      objectId = created.objectId;
      spaceId = created.spaceId;
      inspectExistingBlocks = false;
    }

    final repaired = await _ensureDemoTemplateBlocks(
      session,
      objectId,
      inspectExisting: inspectExistingBlocks,
    );
    // The marker is a completion record, so it must be written after every
    // starter block. Rewriting it after repairing an older partial seed also
    // leaves that repaired object with a final completion change.
    if (!markerPresent || repaired) {
      await editRelationOffline(
        objectId,
        session.db,
        session.config,
        relationKey: demoTemplateMarkerKey,
        stringValue: demoTemplateMarkerValue,
        identityOverride: session.identity,
      );
    }

    _ref.invalidate(objectsProvider(spaceId));
    _ref.invalidate(objectBlocksProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    _ref.invalidate(objectRelationsProvider(objectId));
    return objectId;
  }

  Future<bool> _ensureDemoTemplateBlocks(
    ManytypeSession session,
    String objectId, {
    required bool inspectExisting,
  }) async {
    final existing = inspectExisting
        ? await replayObjectBlocks(
            session.db,
            session.config,
            objectId,
            identityOverride: session.identity,
          )
        : null;
    if (inspectExisting && existing == null) {
      throw StateError('Demo template object is missing locally: $objectId');
    }

    final blocks = existing?.blocks ?? const <ReplayedBlockView>[];
    final insert = _ref.read(demoTemplateBlockInserterProvider);
    var repaired = false;
    if (!blocks.any(
      (block) =>
          block.style == Block_Content_Text_Style.Paragraph &&
          block.text == demoTemplateIntroText,
    )) {
      await insert(
        session,
        objectId,
        text: demoTemplateIntroText,
        kind: NewBlockKind.text,
      );
      repaired = true;
    }
    if (!blocks.any(
      (block) =>
          block.style == Block_Content_Text_Style.Checkbox &&
          block.text == demoTemplateTaskText,
    )) {
      await insert(
        session,
        objectId,
        text: demoTemplateTaskText,
        kind: NewBlockKind.checkbox,
      );
      repaired = true;
    }
    return repaired;
  }

  /// Mutates one block's text/checked/style in place via `editOffline` and
  /// refreshes both the structured and text-report detail views for
  /// [objectId]. Returns null when no session is open. Exactly one of
  /// [setText]/[setChecked]/[setStyle] should be passed per call, matching
  /// `editOffline`'s own contract.
  Future<EditOfflineResult?> editBlock(
    String objectId, {
    required String blockId,
    String? setText,
    bool? setChecked,
    Block_Content_Text_Style? setStyle,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await editOffline(
      objectId,
      session.db,
      session.config,
      blockId: blockId,
      setText: setText,
      setChecked: setChecked,
      setStyle: setStyle,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectBlocksProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    if (blockId == 'title') {
      _ref.invalidate(objectsProvider(session.identity.spaceId));
    }
    return result;
  });

  /// Links characters [start] to [end] of one block to [url], or with a
  /// null [url] removes the link there, via `setBlockLinkOffline`. Returns
  /// null when no session is open.
  Future<EditOfflineResult?> setBlockLink(
    String objectId, {
    required String blockId,
    required int start,
    required int end,
    String? url,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await setBlockLinkOffline(
      objectId,
      session.db,
      session.config,
      blockId: blockId,
      start: start,
      end: end,
      url: url,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectBlocksProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    return result;
  });

  /// Deletes [objectId] in [spaceId] and refreshes the list. Uses
  /// `deleteOffline` (not `deleteCommand`) -- `deleteCommand` brackets its
  /// local writes with two `SyncService.sync()` calls that require a live
  /// coordinator connection and throw when offline, the same network
  /// dependency already worked around for create/list/read. This only
  /// performs the local archive + delete-flag write; the corresponding
  /// `ObjectDelete` settings change reaches other devices/peers on the next
  /// successful `manytype sync`. Returns null when no session is open.
  Future<DeleteResult?> delete(String objectId, String spaceId) => _runMutation(
    () async {
      final session = await _ref.read(sessionProvider.future);
      if (session == null) {
        return null;
      }
      await _markLocalChangesPending();
      final result = await deleteOffline(objectId, session.db, session.config);
      _ref.invalidate(objectsProvider(spaceId));
      return result;
    },
  );

  /// Adds a new typed block to [objectId] via `insertBlockOffline` and
  /// refreshes both the structured and text-report detail views. By default
  /// the block goes at the end; [targetId] and [position] place it before,
  /// after or inside another block. Returns null when no session is open.
  Future<InsertBlockResult?> insertBlock(
    String objectId, {
    required String text,
    NewBlockKind kind = NewBlockKind.text,
    String targetId = 'header',
    Block_Position position = Block_Position.Inner,
    String? blockId,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await insertBlockOffline(
      objectId,
      session.db,
      session.config,
      text: text,
      kind: kind,
      targetId: targetId,
      position: position,
      blockId: blockId,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectBlocksProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    return result;
  });

  /// Removes one content block from [objectId] via `removeBlockOffline` and
  /// refreshes the block views. Returns null when no session is open.
  Future<RemoveBlockResult?> removeBlock(
    String objectId, {
    required String blockId,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await removeBlockOffline(
      objectId,
      session.db,
      session.config,
      blockId: blockId,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectBlocksProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    return result;
  });

  /// Moves one block of [objectId] before or after [targetId] (with
  /// `Block_Position.Top` or `Bottom`) via `moveBlockOffline` and refreshes
  /// the block views. Returns null when no session is open.
  Future<MoveBlockResult?> moveBlock(
    String objectId, {
    required String blockId,
    required String targetId,
    required Block_Position position,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await moveBlockOffline(
      objectId,
      session.db,
      session.config,
      blockId: blockId,
      targetId: targetId,
      position: position,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectBlocksProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    return result;
  });

  /// Writes one typed relation value on [objectId] via
  /// `editRelationOffline` and refreshes both the structured relation view
  /// and the text-report detail view. Exactly one of the typed value
  /// parameters should be passed, matching `editRelationOffline`'s own
  /// contract. Returns null when no session is open.
  Future<EditRelationOfflineResult?> editRelation(
    String objectId, {
    required String relationKey,
    String? stringValue,
    List<String>? stringListValue,
    String? boolValue,
    String? dateValue,
    String? objectIdValue,
    String? status,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await editRelationOffline(
      objectId,
      session.db,
      session.config,
      relationKey: relationKey,
      stringValue: stringValue,
      stringListValue: stringListValue,
      boolValue: boolValue,
      dateValue: dateValue,
      objectIdValue: objectIdValue,
      status: status,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectRelationsProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    return result;
  });

  /// Removes [relationKey]'s value from [objectId] via
  /// `removeRelationValueOffline`. Returns null when no session is open.
  Future<EditRelationOfflineResult?> removeRelationValue(
    String objectId, {
    required String relationKey,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await removeRelationValueOffline(
      objectId,
      session.db,
      session.config,
      relationKey: relationKey,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectRelationsProvider(objectId));
    _ref.invalidate(objectDetailProvider(objectId));
    return result;
  });

  /// Adds a status or tag option named [name] to the relation [relationKey]
  /// and refreshes the object list the options are read from. Returns the
  /// new option's id, or null when no session is open.
  Future<String?> createRelationOption({
    required String relationKey,
    required String name,
    String color = 'grey',
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await createCommand(
      name,
      session.db,
      session.config,
      asRelationOption: true,
      name: name,
      forRelation: relationKey,
      color: color,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectsProvider(result.spaceId));
    return result.objectId;
  });

  /// Renames or recolors one status or tag option. Every page's property
  /// view refreshes, since any of them may show it.
  Future<EditRelationOfflineResult?> editRelationOption(
    String optionId, {
    String? name,
    String? color,
  }) => _runMutation(() async {
    final session = await _ref.read(sessionProvider.future);
    if (session == null) {
      return null;
    }
    await _markLocalChangesPending();
    final result = await editRelationOptionOffline(
      optionId,
      session.db,
      session.config,
      name: name,
      color: color,
      identityOverride: session.identity,
    );
    _ref.invalidate(objectsProvider(session.identity.spaceId));
    _ref.invalidate(objectRelationsProvider);
    return result;
  });

  /// Deletes one status or tag option. Pages that used it show it as
  /// unavailable until they get a new value.
  Future<DeleteResult?> deleteRelationOption(String optionId) => _runMutation(
    () async {
      final session = await _ref.read(sessionProvider.future);
      if (session == null) {
        return null;
      }
      await _markLocalChangesPending();
      final result = await deleteOffline(optionId, session.db, session.config);
      _ref.invalidate(objectsProvider(session.identity.spaceId));
      _ref.invalidate(objectRelationsProvider);
      return result;
    },
  );

  Future<void> _markLocalChangesPending() async {
    final accountId = await _ref.read(currentAccountIdProvider.future);
    if (accountId == null) return;
    await _ref
        .read(syncControllerProvider(accountId).notifier)
        .markLocalChangesPending();
  }
}

final objectsControllerProvider = Provider<ObjectsController>(
  ObjectsController.new,
);
