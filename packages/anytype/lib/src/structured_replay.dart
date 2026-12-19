import 'dart:typed_data';

import 'package:manytype_core/manytype_core.dart';
import 'package:manytype_protocol/models.dart';
import 'package:protobuf/well_known_types/google/protobuf/struct.pb.dart'
    show Value;

import 'config.dart';
import 'identity.dart';
import 'store/database.dart';

/// Built-in object metadata that lives in the same `details` map as custom
/// properties but should not be rendered as an editable user property.
const structuralRelationKeys = <String>{
  'name',
  'id',
  'spaceId',
  'type',
  'internalFlags',
  'layout',
  'uniqueKey',
  'relationKey',
  'relationFormat',
  'selectDict',
  'targetObjectType',
  'sourceObject',
  'templateNamePrefillType',
  'templateIsBundled',
  'templatePlaceholders',
  'createdDate',
  'creator',
  'lastModifiedDate',
  'lastModifiedBy',
  'lastOpenedDate',
  'isFavorite',
  'isArchived',
  'restrictions',
  'syncDate',
  'syncStatus',
  'syncError',
  'coverId',
  'coverScale',
  'coverType',
  'coverX',
  'coverY',
  'snippet',
  'links',
  'backlinks',
  'mentions',
  'resolvedLayout',
  // ManyType app-owned marker for its seeded guest document. It is persisted
  // as a detail so renaming the page does not duplicate the seed, but it is
  // never a user-editable page property.
  '_manytypeGuestDemo',
};

/// Structural block IDs from `createMinimalPageSnapshotBase` that every page
/// object carries as scaffolding with no text content of its own. `title`
/// is NOT included here even though `read.dart`'s line-based
/// report skips it too: `title` holds the object's actual display name as
/// an editable text block, and a structured caller (unlike a human skimming
/// the CLI report) wants to bind an editor to it.
const structuralBlockIds = <String>{'header', 'featuredRelations'};

/// One user-visible content block, replayed to its current state.
///
/// Stable across re-reads: [id] is the same CRDT block ID `edit --block-id`
/// targets, so a UI can bind an editable control to a block once and keep
/// using that binding across rebuilds/replays.
class ReplayedBlockView {
  const ReplayedBlockView({
    required this.id,
    required this.style,
    required this.text,
    this.checked,
    this.parentId,
    this.depth = 0,
    this.isDivider = false,
    this.links = const <ReplayedLink>[],
  });

  final String id;
  final Block_Content_Text_Style style;
  final String text;

  /// Only meaningful when [style] is [Block_Content_Text_Style.Checkbox].
  final bool? checked;

  /// The content block this one is nested in, such as a toggle, or null for
  /// a block at the top level of the page.
  final String? parentId;

  /// How many content blocks this one is nested in; 0 at the top level.
  final int depth;

  /// A divider block. It has no text; [style] is Paragraph and [text] empty.
  final bool isDivider;

  /// The links in [text], from its Link marks, in text order.
  final List<ReplayedLink> links;
}

/// A run of a text block's characters, [start] to [end] (UTF-16 offsets,
/// end exclusive), that links to [url].
class ReplayedLink {
  const ReplayedLink({
    required this.start,
    required this.end,
    this.url = '',
    this.objectId,
  });

  final int start;
  final int end;

  /// The web or mail address of a Link mark; empty for a link to an object.
  final String url;

  /// The object an Object mark links to, or null for a web link.
  final String? objectId;

  bool get isObjectLink => objectId != null;
}

/// The Link and Object marks of [text] as [ReplayedLink]s, clamped to the
/// text and in order. Marks with no target or an empty range are left out.
List<ReplayedLink> linksOf(Block_Content_Text text) {
  final length = text.text.length;
  final links = <ReplayedLink>[
    for (final mark in text.marks.marks)
      if ((mark.type == Block_Content_Text_Mark_Type.Link ||
              mark.type == Block_Content_Text_Mark_Type.Object_) &&
          mark.param.isNotEmpty &&
          mark.range.from.clamp(0, length) < mark.range.to.clamp(0, length))
        mark.type == Block_Content_Text_Mark_Type.Object_
            ? ReplayedLink(
                start: mark.range.from.clamp(0, length),
                end: mark.range.to.clamp(0, length),
                objectId: mark.param,
              )
            : ReplayedLink(
                start: mark.range.from.clamp(0, length),
                end: mark.range.to.clamp(0, length),
                url: mark.param,
              ),
  ]..sort((a, b) => a.start.compareTo(b.start));
  return links;
}

/// Structured replay of one object: the object's kind plus its ordered,
/// user-visible text/checkbox/quote/toggle/etc. blocks.
///
/// This is the same replay `readCommand`'s text report is derived from,
/// exposed as data instead of pre-rendered lines so a UI can bind editable
/// controls per block (text field, checkbox, toggle expand/collapse) rather
/// than parsing rendered text back apart.
class ReplayedObjectBlocks {
  const ReplayedObjectBlocks({
    required this.objectId,
    required this.smartBlockType,
    required this.blocks,
  });

  final String objectId;
  final int smartBlockType;
  final List<ReplayedBlockView> blocks;
}

/// Replay [objectId]'s current block state from local changes.
///
/// Returns `null` when the object has no local changes (not found) or its
/// root smart block type can't be parsed. Throws only on unexpected/decrypt
/// errors, matching `readCommand`'s own error surface for this object.
Future<ReplayedObjectBlocks?> replayObjectBlocks(
  ManytypeDatabase db,
  CliConfig config,
  String objectId, {
  Identity? identityOverride,
}) async {
  final changes = await db.getChangesForObject(objectId);
  if (changes.isEmpty) {
    return null;
  }

  final identity =
      identityOverride ?? await Identity.fromMnemonic(config.mnemonic);
  final accountPrivRaw = Uint8List(64)
    ..setRange(0, 32, identity.accountSeed)
    ..setRange(32, 64, identity.accountKeyPair.publicKey);
  final spaceKey = await deriveSpaceKey(accountPrivRaw);
  final treeKey = await deriveTreeKey(spaceKey, objectId);

  final rawTreeChanges = changes
      .map((change) => Uint8List.fromList(change.rawBytes))
      .toList();
  final replayed = await replayObjectState(
    rawTreeChanges: rawTreeChanges,
    treeKey: treeKey,
  );

  final blocks = orderedContentBlocks(replayed.snapshot.blocks, objectId);
  return ReplayedObjectBlocks(
    objectId: objectId,
    smartBlockType: replayed.smartBlockType,
    blocks: blocks,
  );
}

/// The user-visible text and divider blocks of a replayed object, in
/// document order.
///
/// Walks the block tree from the root (the block whose id is [rootId], or
/// else the smartblock block) through `childrenIds`, so moves and inserts
/// before or after a block show where they were made. Content may sit under
/// the `header` layout (as ManyType writes it) or directly under the root
/// (as the official client does); layout blocks are walked through and are
/// not counted as nesting. Text blocks no walk reaches are kept at the end,
/// so a page with an unexpected tree still shows all of its text.
List<ReplayedBlockView> orderedContentBlocks(
  Iterable<Block> snapshotBlocks,
  String rootId,
) {
  final byId = <String, Block>{
    for (final block in snapshotBlocks) block.id: block,
  };
  final root =
      byId[rootId] ??
      snapshotBlocks.where((block) => block.hasSmartblock()).firstOrNull;
  final result = <ReplayedBlockView>[];
  final seen = <String>{};

  bool isContent(Block block) =>
      !structuralBlockIds.contains(block.id) &&
      (block.hasText() || block.hasDiv());

  ReplayedBlockView view(Block block, String? parentId, int depth) =>
      block.hasText()
      ? ReplayedBlockView(
          id: block.id,
          style: block.text.style,
          text: block.text.text,
          checked: block.text.style == Block_Content_Text_Style.Checkbox
              ? block.text.checked
              : null,
          parentId: parentId,
          depth: depth,
          links: linksOf(block.text),
        )
      : ReplayedBlockView(
          id: block.id,
          style: Block_Content_Text_Style.Paragraph,
          text: '',
          parentId: parentId,
          depth: depth,
          isDivider: true,
        );

  void walk(Block block, String? parentId, int depth) {
    for (final childId in block.childrenIds) {
      final child = byId[childId];
      if (child == null || !seen.add(childId)) continue;
      if (isContent(child)) {
        result.add(view(child, parentId, depth));
        walk(child, child.id, depth + 1);
      } else {
        walk(child, parentId, depth);
      }
    }
  }

  if (root != null) {
    seen.add(root.id);
    walk(root, null, 0);
  }
  for (final block in snapshotBlocks) {
    if (!seen.contains(block.id) && isContent(block) && block.hasText()) {
      seen.add(block.id);
      result.add(view(block, null, 0));
    }
  }
  return result;
}

/// One user-facing relation value, replayed to its current state and
/// resolved to the typed shape [editRelationOffline] can write back --
/// exactly one of the typed fields is non-null, keyed off [format].
///
/// Status/tag values are resolved from raw STRelationOption IDs to their
/// display name (+ color for status) via the local option index, mirroring
/// `read.dart`'s `_formatOptionRelationValue`; an ID with no local match
/// still surfaces (as `optionId` with a null `name`) rather than being
/// dropped, so a caller can render an "unsynced option" placeholder instead
/// of silently losing the relation.
class ReplayedRelationView {
  const ReplayedRelationView({
    required this.key,
    required this.format,
    this.stringValue,
    this.stringListValue,
    this.boolValue,
    this.dateValue,
    this.objectIdValue,
    this.statusOptionId,
    this.statusName,
    this.statusColor,
    this.tagOptions = const [],
  });

  final String key;
  final RelationFormat format;

  /// Populated for [RelationFormat.longtext]/[RelationFormat.shorttext]/
  /// [RelationFormat.url]/[RelationFormat.email]/[RelationFormat.phone]/
  /// [RelationFormat.emoji] and any other single-string format without its
  /// own dedicated field below.
  final String? stringValue;

  /// Populated only when [format] has no more specific handling above and
  /// the raw value is a list of strings (a defensive fallback, not
  /// currently reachable by any format `editRelationOffline` writes).
  final List<String>? stringListValue;

  final bool? boolValue;

  /// Unix seconds, matching [format] == [RelationFormat.date] and the
  /// `dateValue` param `editRelationOffline` accepts.
  final int? dateValue;

  final String? objectIdValue;

  /// Populated for [format] == [RelationFormat.status]. [statusName]/
  /// [statusColor] are null when [statusOptionId] hasn't synced locally yet.
  final String? statusOptionId;
  final String? statusName;
  final String? statusColor;

  /// Populated for [format] == [RelationFormat.tag]: one entry per selected
  /// option, in stored order. An entry's `name`/`color` are null when that
  /// option hasn't synced locally yet.
  final List<ReplayedTagOption> tagOptions;
}

/// One resolved (or unresolved) tag-relation option value.
class ReplayedTagOption {
  const ReplayedTagOption({required this.optionId, this.name, this.color});

  final String optionId;
  final String? name;
  final String? color;
}

/// Structured replay of one object's relation values.
class ReplayedObjectRelations {
  const ReplayedObjectRelations({
    required this.objectId,
    required this.relations,
  });

  final String objectId;
  final List<ReplayedRelationView> relations;
}

/// Replay [objectId]'s current relation values from local changes, resolving
/// relation value formats via local STRelation definitions and status/tag
/// option IDs to display names via the local STRelationOption index.
///
/// Returns `null` when the object has no local changes (not found).
/// Scoped to the same relation-value kinds [editRelationOffline] can write:
/// string, string-list, bool, date (unix seconds), object-ref, and status/
/// tag (via the option index). Built-in metadata is excluded via
/// [structuralRelationKeys].
Future<ReplayedObjectRelations?> replayObjectRelations(
  ManytypeDatabase db,
  CliConfig config,
  String objectId, {
  Identity? identityOverride,
}) async {
  final changes = await db.getChangesForObject(objectId);
  if (changes.isEmpty) {
    return null;
  }

  final identity =
      identityOverride ?? await Identity.fromMnemonic(config.mnemonic);
  final accountPrivRaw = Uint8List(64)
    ..setRange(0, 32, identity.accountSeed)
    ..setRange(32, 64, identity.accountKeyPair.publicKey);
  final spaceKey = await deriveSpaceKey(accountPrivRaw);
  final treeKey = await deriveTreeKey(spaceKey, objectId);

  final rawTreeChanges = changes
      .map((change) => Uint8List.fromList(change.rawBytes))
      .toList();
  final replayed = await replayObjectState(
    rawTreeChanges: rawTreeChanges,
    treeKey: treeKey,
  );

  var optIndex = const <String, ResolvedOption>{};
  var relationFormatIndex = const <String, RelationFormat>{};
  try {
    final spaceObjects = await db.getNonDeletedObjectsBySpace(identity.spaceId);
    final optionInputs = <OptionIndexInput>[];
    final relationFormats = <String, RelationFormat>{};
    for (final obj in spaceObjects) {
      final rawRows = await db.getChangesForObject(obj.id);
      final rawTreeChanges = rawRows
          .map((r) => Uint8List.fromList(r.rawBytes))
          .toList();
      final objTreeKey = await deriveTreeKey(spaceKey, obj.id);
      optionInputs.add(
        OptionIndexInput(
          objectId: obj.id,
          rawTreeChanges: rawTreeChanges,
          treeKey: objTreeKey,
        ),
      );
      if (extractRootSmartBlockType(rawTreeChanges) !=
          SmartBlockType.STRelation.value) {
        continue;
      }
      try {
        final details = await replayObjectDetails(
          rawTreeChanges: rawTreeChanges,
          treeKey: objTreeKey,
        );
        final format = _relationFormatFromValue(details['relationFormat']);
        if (format == null) {
          continue;
        }
        _indexRelationFormat(
          relationFormats,
          details['uniqueKey']?.stringValue,
          format,
        );
        _indexRelationFormat(
          relationFormats,
          details['relationKey']?.stringValue,
          format,
        );
      } catch (_) {
        // Ignore malformed/incomplete relation objects; value-shape guessing
        // below still gives callers a best-effort editable value.
      }
    }
    optIndex = await loadLocalOptionIndex(optionInputs);
    relationFormatIndex = Map.unmodifiable(relationFormats);
  } catch (_) {
    // Non-fatal: status/tag values fall back to unresolved option IDs, and
    // relation formats fall back to snapshot relationLinks/value guessing.
    optIndex = const <String, ResolvedOption>{};
    relationFormatIndex = const <String, RelationFormat>{};
  }

  final formatByKey = <String, RelationFormat>{
    ...relationFormatIndex,
    for (final link in replayed.snapshot.relationLinks) link.key: link.format,
  };
  final details = replayed.snapshot.details.fields;

  final relations = <ReplayedRelationView>[
    for (final entry in details.entries)
      if (!structuralRelationKeys.contains(entry.key) &&
          _hasVisibleRelationValue(entry.value))
        _buildRelationView(
          entry.key,
          entry.value,
          formatByKey[entry.key],
          optIndex,
        ),
  ];

  return ReplayedObjectRelations(objectId: objectId, relations: relations);
}

bool _hasVisibleRelationValue(Value value) {
  if (value.hasStringValue()) {
    return value.stringValue.trim().isNotEmpty;
  }
  if (value.hasListValue()) {
    return value.listValue.values.isNotEmpty;
  }
  return value.hasBoolValue() || value.hasNumberValue();
}

RelationFormat? _relationFormatFromValue(Value? value) {
  if (value == null) {
    return null;
  }
  final intValue = value.hasNumberValue()
      ? value.numberValue.round()
      : value.hasStringValue()
      ? double.tryParse(value.stringValue)?.round()
      : null;
  return intValue == null ? null : RelationFormat.valueOf(intValue);
}

void _indexRelationFormat(
  Map<String, RelationFormat> index,
  String? key,
  RelationFormat format,
) {
  final normalized = key?.trim() ?? '';
  if (normalized.isEmpty) {
    return;
  }
  index[normalized] = format;
  if (normalized.startsWith('rel-') && normalized.length > 4) {
    index.putIfAbsent(normalized.substring(4), () => format);
  } else {
    index.putIfAbsent('rel-$normalized', () => format);
  }
}

ReplayedRelationView _buildRelationView(
  String key,
  Value value,
  RelationFormat? knownFormat,
  Map<String, ResolvedOption> optIndex,
) {
  final format = knownFormat ?? _guessFormat(value, optIndex);

  switch (format) {
    case RelationFormat.checkbox:
      if (value.hasBoolValue()) {
        return ReplayedRelationView(
          key: key,
          format: format,
          boolValue: value.boolValue,
        );
      }
    case RelationFormat.date:
      if (value.hasNumberValue()) {
        return ReplayedRelationView(
          key: key,
          format: format,
          dateValue: value.numberValue.round(),
        );
      }
    case RelationFormat.status:
      if (value.hasStringValue()) {
        final id = value.stringValue;
        final opt = optIndex[id];
        return ReplayedRelationView(
          key: key,
          format: format,
          statusOptionId: id,
          statusName: (opt == null || opt.isOrphaned) ? null : opt.name,
          statusColor: (opt == null || opt.isOrphaned) ? null : opt.color,
        );
      }
    case RelationFormat.tag:
      if (value.hasListValue()) {
        return ReplayedRelationView(
          key: key,
          format: format,
          tagOptions: [
            for (final v in value.listValue.values)
              if (v.hasStringValue())
                ReplayedTagOption(
                  optionId: v.stringValue,
                  name: optIndex[v.stringValue]?.isOrphaned == false
                      ? optIndex[v.stringValue]!.name
                      : null,
                  color: optIndex[v.stringValue]?.isOrphaned == false
                      ? optIndex[v.stringValue]!.color
                      : null,
                ),
          ],
        );
      }
    case RelationFormat.object:
      if (value.hasStringValue()) {
        return ReplayedRelationView(
          key: key,
          format: format,
          objectIdValue: value.stringValue,
        );
      }
    default:
      break;
  }

  if (value.hasStringValue()) {
    return ReplayedRelationView(
      key: key,
      format: format,
      stringValue: value.stringValue,
    );
  }
  if (value.hasListValue()) {
    final strings = [
      for (final v in value.listValue.values)
        if (v.hasStringValue()) v.stringValue,
    ];
    if (strings.length == value.listValue.values.length) {
      return ReplayedRelationView(
        key: key,
        format: format,
        stringListValue: strings,
      );
    }
  }
  if (value.hasBoolValue()) {
    return ReplayedRelationView(
      key: key,
      format: format,
      boolValue: value.boolValue,
    );
  }
  if (value.hasNumberValue()) {
    return ReplayedRelationView(
      key: key,
      format: format,
      stringValue: _formatNumber(value.numberValue),
    );
  }
  return ReplayedRelationView(
    key: key,
    format: format,
    stringValue: value.toString(),
  );
}

/// Renders whole numbers without a trailing ".0".
String _formatNumber(double number) {
  if (number == number.truncateToDouble() && number.abs() < 1e15) {
    return number.toInt().toString();
  }
  return number.toString();
}

/// Best-effort format guess for a detail with no matching `relationLinks` or
/// local STRelation definition entry. Mirrors `read.dart`'s own value-based
/// option-ref detection fallback for status/tag; adds number-value detection
/// for dates, which `read.dart`'s own fallback doesn't need since it renders
/// numbers generically either way.
RelationFormat _guessFormat(Value value, Map<String, ResolvedOption> optIndex) {
  if (optIndex.isNotEmpty) {
    if (value.hasStringValue() && optIndex.containsKey(value.stringValue)) {
      return RelationFormat.status;
    }
    if (value.hasListValue()) {
      for (final v in value.listValue.values) {
        if (v.hasStringValue() && optIndex.containsKey(v.stringValue)) {
          return RelationFormat.tag;
        }
      }
    }
  }
  if (value.hasBoolValue()) return RelationFormat.checkbox;
  if (value.hasNumberValue()) return RelationFormat.date;
  return RelationFormat.longtext;
}
