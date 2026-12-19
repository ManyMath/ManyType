import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:fixnum/fixnum.dart';
import 'package:manytype_core/manytype_core.dart';
import 'package:manytype_protocol/changes.dart' as changes_proto;
import 'package:manytype_protocol/events.dart'
    show
        Event_Block_Set_Text,
        Event_Block_Set_Text_Marks,
        Event_Block_Set_Text_TextValue,
        Event_Message;
import 'package:manytype_protocol/models.dart';
import 'package:manytype_protocol/manytype_protocol.dart'
    show RawTreeChange, TreeChange;
import 'package:path/path.dart' as p;
import 'package:protobuf/well_known_types/google/protobuf/struct.pb.dart';

import '../acl_codec.dart';
import '../collection_keys.dart';
import '../config.dart';
import '../identity.dart';
import '../store/database.dart';
import '../structured_replay.dart' show structuralRelationKeys;
import '../sync_service.dart';
import '../tree_write_metadata.dart';
import 'file_relation_source.dart';
import 'file_transfer.dart';

/// File object created by [editCommand] when writing a `--file-relation`
/// value (a new FileObject is created and uploaded, then referenced by ID).
class FileRelationWriteResult {
  const FileRelationWriteResult({
    required this.fileObjectId,
    required this.cid,
    required this.fileName,
    required this.mime,
    required this.uploaded,
  });

  final String fileObjectId;
  final String cid;
  final String fileName;
  final String mime;
  final bool uploaded;
}

/// Result of [editCommand]. Only the fields relevant to the edit(s)
/// requested are non-null/non-empty.
class EditResult {
  const EditResult({
    required this.objectId,
    this.textChangeId,
    this.blockChangeId,
    this.relationChangeId,
    this.relationKey,
    this.fileRelationResult,
    this.relationStringValue,
    this.relationStringListValue,
    this.relationStatus,
    this.relationTagIds,
    this.relationTagAdds = const <String>[],
    this.relationTagRemoves = const <String>[],
    this.relationBoolValue,
    this.relationDateValue,
    this.relationObjectIdValue,
    this.blockUpdateChangeId,
    this.blockId,
    this.blockUpdateDescription,
    this.collectionChangeId,
    this.collectionChangeDescription,
  });

  final String objectId;
  final String? textChangeId;
  final String? blockChangeId;
  final String? relationChangeId;
  final String? relationKey;
  final FileRelationWriteResult? fileRelationResult;
  final String? relationStringValue;
  final List<String>? relationStringListValue;
  final String? relationStatus;
  final List<String>? relationTagIds;
  final List<String> relationTagAdds;
  final List<String> relationTagRemoves;
  final String? relationBoolValue;
  final String? relationDateValue;
  final String? relationObjectIdValue;
  final String? blockUpdateChangeId;
  final String? blockId;
  final String? blockUpdateDescription;
  final String? collectionChangeId;
  final String? collectionChangeDescription;
}

Future<EditResult> editCommand(
  String objectId,
  String? newText,
  ManytypeDatabase db,
  CliConfig config, {
  String? networkConfigPath,
  String? networkConfigContent,
  SyncService? syncService,
  bool checkbox = false,
  String? checkboxText,
  String? relationKey,
  String? stringValue,
  List<String>? stringListValue,
  String? boolValue,
  String? dateValue,
  String? fileRelationPath,
  Uint8List? fileRelationBytes,
  String? fileRelationFileName,
  String? objectIdValue,
  String? blockId,
  String? setText,
  bool? setChecked,
  Block_Content_Text_Style? setStyle,
  String? status,
  List<String>? tagIds,
  List<String> tagAdds = const <String>[],
  List<String> tagRemoves = const <String>[],
  String? collectionAddId,
  String? collectionRemoveId,
  String? collectionMoveId,
  String afterId = '',
}) async {
  if (fileRelationBytes != null && fileRelationPath != null) {
    throw ArgumentError(
      'Pass either fileRelationPath or fileRelationBytes, not both',
    );
  }
  if (fileRelationBytes != null && fileRelationFileName == null) {
    throw ArgumentError(
      'fileRelationFileName is required when fileRelationBytes is set',
    );
  }

  final changes = await db.getChangesForObject(objectId);
  if (changes.isEmpty) {
    throw StateError('Object not found locally: run `manytype sync` first');
  }

  syncService ??= SyncService();
  await syncService.sync(
    db,
    config,
    networkConfigPath: networkConfigPath,
    networkConfigContent: networkConfigContent,
  );

  final freshChanges = await db.getChangesForObject(objectId);
  final currentHeads = await db.getObjectHeads(objectId);
  if (currentHeads.isEmpty) {
    throw StateError('No heads found for object $objectId after sync');
  }

  String? snapshotBaseId;
  for (final c in freshChanges) {
    final parents = jsonDecode(c.parentHeads) as List;
    if (parents.isEmpty) {
      snapshotBaseId = c.id;
      break;
    }
  }
  if (snapshotBaseId == null) {
    throw StateError('Could not find root change for object $objectId');
  }

  final identity = await Identity.fromMnemonic(config.mnemonic);
  final spaceId = identity.spaceId;
  final allObjects = await db.getObjectsBySpace(spaceId);
  final fallbackAclHeadId = await _findAclRootId(db, allObjects, spaceId);

  final accountPrivRaw = Uint8List(64)
    ..setRange(0, 32, identity.accountSeed)
    ..setRange(32, 64, identity.accountKeyPair.publicKey);
  final spaceKey = await deriveSpaceKey(accountPrivRaw);
  final treeKey = await deriveTreeKey(spaceKey, objectId);
  final treeWriteMetadata = _resolveTreeWriteMetadata(
    freshChanges,
    currentHeads,
    fallbackAclHeadId: fallbackAclHeadId,
    fallbackSnapshotBaseId: snapshotBaseId,
  );
  final aclHeadId = treeWriteMetadata.aclHeadId;
  snapshotBaseId = treeWriteMetadata.snapshotBaseId;
  final readKeyId = treeWriteMetadata.readKeyId;

  var latestHeads = currentHeads;
  String? textChangeId;

  // If newText is provided, update both the canonical object name and the
  // primary rendered text block so official clients observe the same value.
  if (newText != null) {
    final textBlockId =
        await _resolvePrimaryTextBlockId(freshChanges, treeKey) ?? 'title';
    final changeContents = <changes_proto.Change_Content>[
      changes_proto.Change_Content(
        detailsSet: changes_proto.Change_DetailsSet(
          key: 'name',
          value: Value(stringValue: newText),
        ),
      ),
      changes_proto.Change_Content(
        blockUpdate: changes_proto.Change_BlockUpdate(
          events: [buildBlockSetTextEvent(textBlockId, newText)],
        ),
      ),
    ];
    final editChangeData = marshalChangeContent(changeContents);

    final treeChange = await buildTreeChange(
      currentHeads: latestHeads,
      aclHeadId: aclHeadId,
      snapshotBaseId: snapshotBaseId,
      changesData: await aesGcmEncrypt(treeKey, editChangeData),
      identityPrivateKey: identity.accountSeed,
      readKeyId: readKeyId,
    );

    await db.insertChange(
      treeChange.id,
      objectId,
      treeChange.rawChange,
      jsonEncode(latestHeads),
    );

    textChangeId = treeChange.id;
    latestHeads = [treeChange.id];
  }

  String? blockChangeId;

  // If checkbox flag is set, append a checkbox block via BlockCreate.
  if (checkbox) {
    final rng = Random.secure();
    final blockId = 'cb-${rng.nextInt(0xFFFFFF).toRadixString(16)}';
    final cbText = checkboxText ?? 'Todo';
    final blockOp = changes_proto.Change_Content(
      blockCreate: changes_proto.Change_BlockCreate(
        // The page root, where the official client keeps a page's content.
        targetId: objectId,
        position: Block_Position.Inner,
        blocks: [createListBlock(blockId, cbText, checkbox: true)],
      ),
    );
    final blockChangeData = marshalChangeContent([blockOp]);

    final blockTreeChange = await buildTreeChange(
      currentHeads: latestHeads,
      aclHeadId: aclHeadId,
      snapshotBaseId: snapshotBaseId,
      changesData: await aesGcmEncrypt(treeKey, blockChangeData),
      identityPrivateKey: identity.accountSeed,
      readKeyId: readKeyId,
    );

    await db.insertChange(
      blockTreeChange.id,
      objectId,
      blockTreeChange.rawChange,
      jsonEncode(latestHeads),
    );

    blockChangeId = blockTreeChange.id;
    latestHeads = [blockTreeChange.id];
  }

  String? relationChangeId;
  _FileRelationWriteResult? fileRelationResult;
  Value? expectedRelationValue;

  // If a relation key is provided, build a DetailsSet with the typed Value.
  if (relationKey != null) {
    Value relationValue;
    if (fileRelationPath != null || fileRelationBytes != null) {
      final Uint8List bytes;
      final String fileName;
      if (fileRelationBytes != null) {
        bytes = fileRelationBytes;
        fileName = fileRelationFileName!;
      } else {
        bytes = await readFileRelationSourceBytes(fileRelationPath!);
        final rawName = p.basename(fileRelationPath).trim();
        fileName = rawName.isEmpty ? 'attachment' : rawName;
      }

      fileRelationResult = await _createFileObjectForRelation(
        db: db,
        config: config,
        networkConfigPath: networkConfigPath,
        networkConfigContent: networkConfigContent,
        identity: identity,
        spaceId: spaceId,
        spaceKey: spaceKey,
        aclHeadId: aclHeadId,
        bytes: bytes,
        fileName: fileName,
      );
      relationValue = Value(stringValue: fileRelationResult.fileObjectId);
    } else if (stringValue != null) {
      relationValue = Value(stringValue: stringValue);
    } else if (stringListValue != null) {
      relationValue = Value(
        listValue: ListValue(
          values: stringListValue
              .map((value) => Value(stringValue: value))
              .toList(),
        ),
      );
    } else if (boolValue != null) {
      relationValue = Value(boolValue: boolValue == 'true');
    } else if (dateValue != null) {
      relationValue = Value(numberValue: int.parse(dateValue).toDouble());
    } else if (objectIdValue != null) {
      relationValue = Value(stringValue: objectIdValue);
    } else if (status != null) {
      // Phase 38 D-05: single-value status write.
      relationValue = Value(stringValue: status);
    } else if (tagIds != null) {
      // Phase 38 D-06: tag full-replace list_value.
      relationValue = Value(
        listValue: ListValue(
          values: tagIds.map((id) => Value(stringValue: id)).toList(),
        ),
      );
    } else if (tagAdds.isNotEmpty || tagRemoves.isNotEmpty) {
      // Phase 38 D-07: read-modify-write tag delta. Replay the current
      // object details via manytype_core's shared helper, extract the
      // existing list_value for this relation key (if any), apply the
      // deltas idempotently (re-add/no-op, remove-missing/no-op), and
      // write the new full list. Uses `freshChanges` which reflects the
      // post-sync state loaded above.
      final rawBytesList = freshChanges
          .map((r) => Uint8List.fromList(r.rawBytes))
          .toList();
      final currentDetails = await replayObjectDetails(
        rawTreeChanges: rawBytesList,
        treeKey: treeKey,
      );

      final List<String> currentIds;
      final existing = currentDetails[relationKey];
      if (existing != null && existing.hasListValue()) {
        currentIds = existing.listValue.values
            .where((v) => v.hasStringValue())
            .map((v) => v.stringValue)
            .toList();
      } else {
        currentIds = <String>[];
      }

      final newIds = List<String>.from(currentIds);
      for (final id in tagAdds) {
        if (!newIds.contains(id)) newIds.add(id);
      }
      for (final id in tagRemoves) {
        newIds.remove(id);
      }

      relationValue = Value(
        listValue: ListValue(
          values: newIds.map((id) => Value(stringValue: id)).toList(),
        ),
      );
    } else {
      throw StateError('relation requires a typed value');
    }
    expectedRelationValue = relationValue.deepCopy();

    final relationContent = changes_proto.Change_Content(
      detailsSet: changes_proto.Change_DetailsSet(
        key: relationKey,
        value: relationValue,
      ),
    );
    final relationData = marshalChangeContent([relationContent]);

    final relationTreeChange = await buildTreeChange(
      currentHeads: latestHeads,
      aclHeadId: aclHeadId,
      snapshotBaseId: snapshotBaseId,
      changesData: await aesGcmEncrypt(treeKey, relationData),
      identityPrivateKey: identity.accountSeed,
      readKeyId: readKeyId,
    );

    await db.insertChange(
      relationTreeChange.id,
      objectId,
      relationTreeChange.rawChange,
      jsonEncode(latestHeads),
    );

    relationChangeId = relationTreeChange.id;
    latestHeads = [relationTreeChange.id];
  }

  String? blockUpdateChangeId;
  String? blockUpdateDescription;
  String? collectionChangeId;
  String? collectionChangeDescription;

  // Branch D: BlockUpdate write path (BLKUPD-01/02/03). Absolute semantics
  // per D-07: we do NOT read current block state before writing. ID stability
  // is guaranteed because buildBlockSet* helpers target an existing block by
  // ID and never construct a new one.
  if (blockId != null) {
    final Uint8List eventBytes;
    if (setText != null) {
      eventBytes = buildBlockSetTextEvent(blockId, setText);
      blockUpdateDescription = 'set-text';
    } else if (setChecked != null) {
      eventBytes = buildBlockSetCheckedEvent(blockId, setChecked);
      blockUpdateDescription = 'set-checked=$setChecked';
    } else if (setStyle != null) {
      eventBytes = buildBlockSetStyleEvent(blockId, setStyle);
      blockUpdateDescription = 'set-style=${setStyle.name}';
    } else {
      throw StateError(
        '--block-id requires --set-text, --set-checked, or --set-style',
      );
    }

    final updateContent = changes_proto.Change_Content(
      blockUpdate: changes_proto.Change_BlockUpdate(events: [eventBytes]),
    );
    final updateData = marshalChangeContent([updateContent]);

    final updateTreeChange = await buildTreeChange(
      currentHeads: latestHeads,
      aclHeadId: aclHeadId,
      snapshotBaseId: snapshotBaseId,
      changesData: await aesGcmEncrypt(treeKey, updateData),
      identityPrivateKey: identity.accountSeed,
      readKeyId: readKeyId,
    );

    await db.insertChange(
      updateTreeChange.id,
      objectId,
      updateTreeChange.rawChange,
      jsonEncode(latestHeads),
    );

    blockUpdateChangeId = updateTreeChange.id;
    latestHeads = [updateTreeChange.id];
  }

  if (collectionAddId != null ||
      collectionRemoveId != null ||
      collectionMoveId != null) {
    final collectionState = await _loadCollectionState(freshChanges, treeKey);
    if (collectionState == null) {
      throw StateError('Error: object $objectId is not a collection');
    }

    final storeKey = collectionState.storeKey;
    final memberIds = collectionState.memberIds;
    final memberId = collectionAddId ?? collectionRemoveId ?? collectionMoveId!;

    changes_proto.Change_Content? collectionOp;
    if (collectionAddId != null) {
      if (!memberIds.contains(collectionAddId)) {
        collectionOp = buildStoreSliceUpdateAdd(
          key: storeKey,
          ids: [collectionAddId],
        );
      }
      collectionChangeDescription = 'collection-add=$collectionAddId';
    } else if (collectionRemoveId != null) {
      if (memberIds.contains(collectionRemoveId)) {
        collectionOp = buildStoreSliceUpdateRemove(
          key: storeKey,
          ids: [collectionRemoveId],
        );
      }
      collectionChangeDescription = 'collection-remove=$collectionRemoveId';
    } else {
      if (!memberIds.contains(memberId)) {
        throw StateError(
          'Error: collection member $memberId is not present in $objectId',
        );
      }
      collectionOp = buildStoreSliceUpdateMove(
        key: storeKey,
        ids: [memberId],
        afterId: afterId,
      );
      collectionChangeDescription = 'collection-move=$memberId after=$afterId';
    }

    if (collectionOp != null) {
      final collectionData = marshalChangeContent([collectionOp]);
      final collectionTreeChange = await buildTreeChange(
        currentHeads: latestHeads,
        aclHeadId: aclHeadId,
        snapshotBaseId: snapshotBaseId,
        changesData: await aesGcmEncrypt(treeKey, collectionData),
        identityPrivateKey: identity.accountSeed,
        readKeyId: readKeyId,
      );

      await db.insertChange(
        collectionTreeChange.id,
        objectId,
        collectionTreeChange.rawChange,
        jsonEncode(latestHeads),
      );

      collectionChangeId = collectionTreeChange.id;
      latestHeads = [collectionTreeChange.id];
    }
  }

  await syncService.sync(
    db,
    config,
    networkConfigPath: networkConfigPath,
    networkConfigContent: networkConfigContent,
  );

  // Verify text change updates both the object name and the rendered text.
  if (newText != null) {
    final verifyChanges = await db.getChangesForObject(objectId);
    final replayed = await replayObjectState(
      rawTreeChanges: verifyChanges
          .map((row) => Uint8List.fromList(row.rawBytes))
          .toList(growable: false),
      treeKey: treeKey,
    );
    final actualName =
        replayed.snapshot.details.fields['name']?.stringValue.trim() ?? '';
    final actualText = _extractPrimaryTextBlockText(replayed.snapshot) ?? '';
    if (actualName != newText || actualText != newText) {
      throw StateError(
        'Verification failed: name="$actualName" text="$actualText" '
        'does not match expected "$newText"',
      );
    }
  }
  if (relationKey != null && fileRelationResult != null) {
    final verifyChanges = await db.getChangesForObject(objectId);
    final actualDetails = await replayObjectDetails(
      rawTreeChanges: verifyChanges
          .map((row) => Uint8List.fromList(row.rawBytes))
          .toList(growable: false),
      treeKey: treeKey,
    );
    final actualValue = actualDetails[relationKey];
    if (!_detailValuesEqual(actualValue, expectedRelationValue)) {
      throw StateError(
        'Verification failed: relation $relationKey does not match the '
        'expected value after sync',
      );
    }
    final fileObjectChanges = await db.getChangesForObject(
      fileRelationResult.fileObjectId,
    );
    if (fileObjectChanges.isEmpty) {
      throw StateError(
        'Verification failed: FileObject ${fileRelationResult.fileObjectId} '
        'is missing locally after sync',
      );
    }
  } else if (relationKey != null && expectedRelationValue != null) {
    final verifyChanges = await db.getChangesForObject(objectId);
    final actualDetails = await replayObjectDetails(
      rawTreeChanges: verifyChanges
          .map((row) => Uint8List.fromList(row.rawBytes))
          .toList(growable: false),
      treeKey: treeKey,
    );
    final actualValue = actualDetails[relationKey];
    if (!_detailValuesEqual(actualValue, expectedRelationValue)) {
      throw StateError(
        'Verification failed: relation $relationKey does not match the '
        'expected value after sync',
      );
    }
  }

  return EditResult(
    objectId: objectId,
    textChangeId: textChangeId,
    blockChangeId: blockChangeId,
    relationChangeId: relationChangeId,
    relationKey: relationKey,
    fileRelationResult: fileRelationResult == null
        ? null
        : FileRelationWriteResult(
            fileObjectId: fileRelationResult.fileObjectId,
            cid: fileRelationResult.cid,
            fileName: fileRelationResult.fileName,
            mime: fileRelationResult.mime,
            uploaded: fileRelationResult.uploaded,
          ),
    relationStringValue: stringValue,
    relationStringListValue: stringListValue,
    relationStatus: status,
    relationTagIds: tagIds,
    relationTagAdds: tagAdds,
    relationTagRemoves: tagRemoves,
    relationBoolValue: boolValue,
    relationDateValue: dateValue,
    relationObjectIdValue: objectIdValue,
    blockUpdateChangeId: blockUpdateChangeId,
    blockId: blockId,
    blockUpdateDescription: blockUpdateDescription,
    collectionChangeId: collectionChangeId,
    collectionChangeDescription: collectionChangeDescription,
  );
}

/// Result of [editOffline].
class EditOfflineResult {
  const EditOfflineResult({
    required this.objectId,
    required this.blockId,
    required this.changeId,
    required this.description,
  });

  final String objectId;
  final String blockId;
  final String changeId;
  final String description;
}

/// Offline variant of [editCommand]'s BlockUpdate write path (branch D):
/// mutates one existing block's text/checked/style in place via a signed
/// `BlockUpdate(blockSetText)` change, without the two `SyncService.sync()`
/// calls `editCommand` brackets its write with (those require a live QUIC
/// connection to a coordinator and throw when offline). Mirrors
/// `create`/`list`/`read`/`deleteOffline`'s offline-only pattern -- a new
/// function, not a skip-sync flag, so `editCommand`'s existing online
/// behavior (sync + post-write verify) stays untouched.
///
/// Phase 1 scope: mutation only, exactly like `editCommand`'s own
/// `--block-id` branch -- inserting new typed blocks is `create.dart`'s
/// block-factory territory instead and is out of scope here.
/// Exactly one of [setText]/[setChecked]/[setStyle] must be non-null.
Future<EditOfflineResult> editOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String blockId,
  String? setText,
  bool? setChecked,
  Block_Content_Text_Style? setStyle,
  Identity? identityOverride,
}) async {
  final write = await _ObjectWrite.open(
    objectId,
    db,
    config,
    identityOverride: identityOverride,
  );

  final Uint8List eventBytes;
  final String description;
  if (setText != null) {
    // A body block's marks (links, bold and so on) are ranges over its
    // text, so they move with the edit instead of going stale.
    final current = blockId == 'title' ? null : (await write.blocks())[blockId];
    final marks = current != null && current.hasText()
        ? current.text.marks.marks
        : const <Block_Content_Text_Mark>[];
    eventBytes = marks.isEmpty
        ? buildBlockSetTextEvent(blockId, setText)
        : (Event_Message()
                ..blockSetText = (Event_Block_Set_Text()
                  ..id = blockId
                  ..text = (Event_Block_Set_Text_TextValue()..value = setText)
                  ..marks = (Event_Block_Set_Text_Marks()
                    ..value = Block_Content_Text_Marks(
                      marks: adjustMarksForTextEdit(
                        current!.text.text,
                        setText,
                        marks,
                      ),
                    ))))
              .writeToBuffer();
    description = blockId == 'title' ? 'rename' : 'set-text';
  } else if (setChecked != null) {
    eventBytes = buildBlockSetCheckedEvent(blockId, setChecked);
    description = 'set-checked=$setChecked';
  } else if (setStyle != null) {
    eventBytes = buildBlockSetStyleEvent(blockId, setStyle);
    description = 'set-style=${setStyle.name}';
  } else {
    throw StateError('editOffline requires setText, setChecked, or setStyle');
  }

  final changeId = await write.write([
    if (blockId == 'title' && setText != null)
      changes_proto.Change_Content(
        detailsSet: changes_proto.Change_DetailsSet(
          key: 'name',
          value: Value(stringValue: setText),
        ),
      ),
    changes_proto.Change_Content(
      blockUpdate: changes_proto.Change_BlockUpdate(events: [eventBytes]),
    ),
  ]);

  return EditOfflineResult(
    objectId: objectId,
    blockId: blockId,
    changeId: changeId,
    description: description,
  );
}

/// [marks] moved to fit [newText] after an edit of [oldText].
///
/// The edit is taken as one replaced run: the text both share at the start
/// and at the end is unchanged. A mark before the run keeps its place, one
/// after it shifts by the change in length, and one around it grows or
/// shrinks with it. Text typed right at a mark's start or end is left
/// outside the mark. Marks the edit removes entirely are dropped.
List<Block_Content_Text_Mark> adjustMarksForTextEdit(
  String oldText,
  String newText,
  Iterable<Block_Content_Text_Mark> marks,
) {
  final shortest = min(oldText.length, newText.length);
  var prefix = 0;
  while (prefix < shortest &&
      oldText.codeUnitAt(prefix) == newText.codeUnitAt(prefix)) {
    prefix++;
  }
  var suffix = 0;
  while (suffix < shortest - prefix &&
      oldText.codeUnitAt(oldText.length - 1 - suffix) ==
          newText.codeUnitAt(newText.length - 1 - suffix)) {
    suffix++;
  }
  final oldEnd = oldText.length - suffix;
  final delta = newText.length - oldText.length;

  int moveStart(int at) => at >= oldEnd
      ? at + delta
      : at <= prefix
      ? at
      : oldEnd + delta;
  int moveEnd(int at) => at <= prefix
      ? at
      : at >= oldEnd
      ? at + delta
      : prefix;

  return <Block_Content_Text_Mark>[
    for (final mark in marks)
      if (moveStart(mark.range.from) < moveEnd(mark.range.to))
        mark.deepCopy()
          ..range = Range(
            from: moveStart(mark.range.from),
            to: moveEnd(mark.range.to),
          ),
  ];
}

/// Link addresses ManyType writes and opens. Anything else, such as a
/// `javascript:` address, is refused.
bool isAllowedLinkAddress(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null) return false;
  return switch (uri.scheme.toLowerCase()) {
    'http' || 'https' => uri.host.isNotEmpty,
    'mailto' => uri.path.isNotEmpty,
    _ => false,
  };
}

/// What a person typed as a link address, made into one ManyType accepts,
/// or null when it cannot be.
///
/// A bare domain or path (`example.org/guide`) becomes an https address and
/// a bare email address becomes a mailto one. An https or http prefix typed
/// twice, as when a full address is pasted after a pre-filled `https://`,
/// counts once. Any other scheme (`javascript:`, `file:`, `data:`) is
/// refused, as is anything [isAllowedLinkAddress] refuses.
String? normalizeLinkAddress(String input) {
  var address = input.trim();
  if (address.isEmpty) return null;
  final doubled = RegExp(
    r'^https?://(?=https?://|mailto:)',
    caseSensitive: false,
  );
  address = address.replaceFirst(doubled, '');
  final scheme = RegExp(
    r'^([a-z][a-z0-9+.-]*):(.?)',
    caseSensitive: false,
  ).firstMatch(address);
  // "example.org:8080" and "localhost:3000" are hosts with a port.
  final hasScheme =
      scheme != null &&
      !scheme.group(1)!.contains('.') &&
      !RegExp(r'^[0-9]$').hasMatch(scheme.group(2)!);
  if (!hasScheme) {
    address = address.contains('@') && !address.contains('/')
        ? 'mailto:$address'
        : 'https://$address';
  }
  return isAllowedLinkAddress(address) ? address : null;
}

/// Links characters [start] to [end] of block [blockId] to [url], or to
/// the object [linkObjectId] with an Object mark as the official client
/// writes links between objects, or with neither removes any link over that
/// run, with a signed BlockUpdate that sets the block's marks. Other marks
/// are kept, and links that overlap the run are replaced. Offline like
/// [editOffline]. Only http, https and mailto addresses are accepted.
Future<EditOfflineResult> setBlockLinkOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String blockId,
  required int start,
  required int end,
  String? url,
  String? linkObjectId,
  Identity? identityOverride,
}) async {
  if (start < 0 || end <= start) {
    throw ArgumentError('The link needs a run of text: $start to $end');
  }
  if (url != null && linkObjectId != null) {
    throw ArgumentError('A link goes to an address or an object, not both');
  }
  final target = linkObjectId?.trim();
  if (target != null && target.isEmpty) {
    throw ArgumentError.value(linkObjectId, 'linkObjectId', 'is empty');
  }
  final address = url?.trim();
  if (address != null && !isAllowedLinkAddress(address)) {
    throw ArgumentError.value(
      url,
      'url',
      'is not an http, https or mailto address',
    );
  }
  final write = await _ObjectWrite.open(
    objectId,
    db,
    config,
    identityOverride: identityOverride,
  );
  final block = (await write.blocks())[blockId];
  if (block == null ||
      !block.hasText() ||
      _scaffoldBlockIds.contains(blockId)) {
    throw ArgumentError.value(blockId, 'blockId', 'is not a text block here');
  }
  if (end > block.text.text.length) {
    throw ArgumentError('The link runs past the end of the text');
  }
  final marks = <Block_Content_Text_Mark>[
    for (final mark in block.text.marks.marks)
      if ((mark.type != Block_Content_Text_Mark_Type.Link &&
              mark.type != Block_Content_Text_Mark_Type.Object_) ||
          mark.range.to <= start ||
          mark.range.from >= end)
        mark,
    if (address != null)
      Block_Content_Text_Mark(
        range: Range(from: start, to: end),
        type: Block_Content_Text_Mark_Type.Link,
        param: address,
      ),
    if (target != null)
      Block_Content_Text_Mark(
        range: Range(from: start, to: end),
        type: Block_Content_Text_Mark_Type.Object_,
        param: target,
      ),
  ];
  final event = Event_Message()
    ..blockSetText = (Event_Block_Set_Text()
      ..id = blockId
      ..marks = (Event_Block_Set_Text_Marks()
        ..value = Block_Content_Text_Marks(marks: marks)));
  final changeId = await write.write([
    changes_proto.Change_Content(
      blockUpdate: changes_proto.Change_BlockUpdate(
        events: [event.writeToBuffer()],
      ),
    ),
  ]);
  return EditOfflineResult(
    objectId: objectId,
    blockId: blockId,
    changeId: changeId,
    description: address != null
        ? 'link'
        : target != null
        ? 'link-object'
        : 'unlink',
  );
}

/// Block kinds [insertBlockOffline] can produce, mirroring
/// `createCommand`'s `checkbox`/`numberedList`/`toggle`/`quote`/`callout`
/// flags for new standalone objects but scoped to a block added to an
/// *existing* object. [heading] is a level-2 header (the title is the
/// page's top level), [bulleted] a bulleted list item, [code] a text block
/// in the Code style and [divider] a line divider (a `div` block, no text).
enum NewBlockKind {
  text,
  checkbox,
  numbered,
  toggle,
  quote,
  callout,
  heading,
  bulleted,
  code,
  divider,
}

/// Result of [insertBlockOffline].
class InsertBlockResult {
  const InsertBlockResult({
    required this.objectId,
    required this.blockId,
    required this.changeId,
  });

  final String objectId;
  final String blockId;
  final String changeId;
}

/// A new random block id for [kind], with the prefix ManyType uses for it.
String newBlockId(NewBlockKind kind) {
  final prefix = switch (kind) {
    NewBlockKind.checkbox => 'cb-',
    NewBlockKind.numbered => 'num-',
    NewBlockKind.toggle => 'tog-',
    NewBlockKind.quote => 'qt-',
    NewBlockKind.callout => 'co-',
    NewBlockKind.text => 'txt-',
    NewBlockKind.heading => 'h-',
    NewBlockKind.bulleted => 'li-',
    NewBlockKind.code => 'code-',
    NewBlockKind.divider => 'div-',
  };
  return '$prefix${Random.secure().nextInt(0xFFFFFF).toRadixString(16)}';
}

/// Everything a signed offline write to one object needs: its stored
/// changes, current heads, identity, tree key and write metadata.
class _ObjectWrite {
  _ObjectWrite._({
    required this.objectId,
    required this.db,
    required this.changes,
    required this.heads,
    required this.identity,
    required this.treeKey,
    required this.metadata,
  });

  final String objectId;
  final ManytypeDatabase db;
  final List<Change> changes;
  final List<String> heads;
  final Identity identity;
  final Uint8List treeKey;
  final TreeWriteMetadata metadata;

  static Future<_ObjectWrite> open(
    String objectId,
    ManytypeDatabase db,
    CliConfig config, {
    Identity? identityOverride,
  }) async {
    final changes = await db.getChangesForObject(objectId);
    if (changes.isEmpty) {
      throw StateError('Object not found locally: run `manytype sync` first');
    }
    final heads = await db.getObjectHeads(objectId);
    if (heads.isEmpty) {
      throw StateError('No heads found for object $objectId');
    }
    String? snapshotBaseId;
    for (final c in changes) {
      final parents = jsonDecode(c.parentHeads) as List;
      if (parents.isEmpty) {
        snapshotBaseId = c.id;
        break;
      }
    }
    if (snapshotBaseId == null) {
      throw StateError('Could not find root change for object $objectId');
    }

    final identity =
        identityOverride ?? await Identity.fromMnemonic(config.mnemonic);
    final spaceId = identity.spaceId;
    final allObjects = await db.getObjectsBySpace(spaceId);
    final fallbackAclHeadId = await findAclRootId(db, allObjects, spaceId);
    final accountPrivRaw = Uint8List(64)
      ..setRange(0, 32, identity.accountSeed)
      ..setRange(32, 64, identity.accountKeyPair.publicKey);
    final spaceKey = await deriveSpaceKey(accountPrivRaw);
    final treeKey = await deriveTreeKey(spaceKey, objectId);
    return _ObjectWrite._(
      objectId: objectId,
      db: db,
      changes: changes,
      heads: heads,
      identity: identity,
      treeKey: treeKey,
      metadata: resolveTreeWriteMetadata(
        changes,
        heads,
        fallbackAclHeadId: fallbackAclHeadId,
        fallbackSnapshotBaseId: snapshotBaseId,
      ),
    );
  }

  /// The object's current blocks, by id.
  Future<Map<String, Block>> blocks() async {
    final replayed = await replayObjectState(
      rawTreeChanges: changes
          .map((row) => Uint8List.fromList(row.rawBytes))
          .toList(growable: false),
      treeKey: treeKey,
    );
    return {for (final block in replayed.snapshot.blocks) block.id: block};
  }

  /// Signs [contents] as one change on top of the current heads and stores
  /// it. Returns the new change id.
  Future<String> write(List<changes_proto.Change_Content> contents) async {
    final treeChange = await buildTreeChange(
      currentHeads: heads,
      aclHeadId: metadata.aclHeadId,
      snapshotBaseId: metadata.snapshotBaseId,
      changesData: await aesGcmEncrypt(treeKey, marshalChangeContent(contents)),
      identityPrivateKey: identity.accountSeed,
      readKeyId: metadata.readKeyId,
    );
    await db.insertChange(
      treeChange.id,
      objectId,
      treeChange.rawChange,
      jsonEncode(heads),
    );
    return treeChange.id;
  }
}

/// Block ids a page keeps as scaffolding; they cannot be moved, removed or
/// used as a place to insert next to.
const _scaffoldBlockIds = <String>{'title', 'header', 'featuredRelations'};

/// The id of the page's root (smartblock) block: the object id for pages
/// ManyType and the official client create, or else the smartblock block.
String _pageRootId(Map<String, Block> blocks, String objectId) {
  if (blocks.containsKey(objectId)) return objectId;
  for (final block in blocks.values) {
    if (block.hasSmartblock()) return block.id;
  }
  return objectId;
}

/// Offline phase-2 follow-on to [editOffline]: adds one new typed block
/// (via `manytype_core`'s block-factory functions) to [objectId] with a
/// signed `BlockCreate` change. Offline like [editOffline]: no
/// `SyncService.sync()` calls, since those require a live coordinator
/// connection.
///
/// By default the block is added at the end of the page. Pass [targetId]
/// and [position] to place it elsewhere: `Top` or `Bottom` puts it before or
/// after the block [targetId], and `Inner` or `InnerFirst` makes it the last
/// or first child of [targetId] (for example inside a toggle).
///
/// `'header'` with `Inner` or `InnerFirst` names the page's content area,
/// not the header layout: the block becomes the last child of the page root,
/// or the first one after the header, which is where the official client
/// keeps a page's content. Pages written by older ManyType versions keep
/// their content inside the header; it still reads first.
///
/// [blockId] defaults to a fresh [newBlockId]. A caller can pass its own,
/// made with [newBlockId], to show the block before the write finishes.
/// [checked] makes a checkbox that is already ticked.
Future<InsertBlockResult> insertBlockOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String text,
  NewBlockKind kind = NewBlockKind.text,
  String targetId = 'header',
  Block_Position position = Block_Position.Inner,
  String? blockId,
  bool checked = false,
  Identity? identityOverride,
}) async {
  if (checked && kind != NewBlockKind.checkbox) {
    throw ArgumentError.value(checked, 'checked', 'applies to checkboxes');
  }
  if (!const {
    Block_Position.Top,
    Block_Position.Bottom,
    Block_Position.Inner,
    Block_Position.InnerFirst,
  }.contains(position)) {
    throw ArgumentError.value(position, 'position', 'is not supported');
  }
  final placingNextTo =
      position == Block_Position.Top || position == Block_Position.Bottom;
  if (placingNextTo && _scaffoldBlockIds.contains(targetId)) {
    throw ArgumentError.value(targetId, 'targetId', 'is page scaffolding');
  }
  final write = await _ObjectWrite.open(
    objectId,
    db,
    config,
    identityOverride: identityOverride,
  );
  if (targetId != 'header' || blockId != null) {
    final blocks = await write.blocks();
    if (targetId != 'header' && !blocks.containsKey(targetId)) {
      throw ArgumentError.value(targetId, 'targetId', 'is not in this object');
    }
    if (blocks.containsKey(blockId)) {
      throw ArgumentError.value(
        blockId,
        'blockId',
        'is already in this object',
      );
    }
  }
  blockId ??= newBlockId(kind);
  final newBlock = switch (kind) {
    NewBlockKind.checkbox => createListBlock(
      blockId,
      text,
      checkbox: true,
    )..text.checked = checked,
    NewBlockKind.numbered => createListBlock(blockId, text, numbered: true),
    NewBlockKind.toggle => createToggleBlock(blockId, text),
    NewBlockKind.quote => createQuoteBlock(blockId, text),
    NewBlockKind.callout => createCalloutBlock(blockId, text),
    NewBlockKind.text => createTextBlock(blockId, text),
    NewBlockKind.heading => createHeaderBlock(blockId, text, 2),
    NewBlockKind.bulleted => createListBlock(blockId, text),
    NewBlockKind.code => Block(
      id: blockId,
      text: Block_Content_Text(
        text: text,
        style: Block_Content_Text_Style.Code,
      ),
    ),
    NewBlockKind.divider => Block(
      id: blockId,
      div: Block_Content_Div(style: Block_Content_Div_Style.Line),
    ),
  };

  var writeTarget = targetId;
  var writePosition = position;
  if (targetId == 'header') {
    if (position == Block_Position.InnerFirst) {
      writePosition = Block_Position.Bottom;
    } else {
      writeTarget = _pageRootId(await write.blocks(), objectId);
    }
  }
  final changeId = await write.write([
    changes_proto.Change_Content(
      blockCreate: changes_proto.Change_BlockCreate(
        targetId: writeTarget,
        position: writePosition,
        blocks: [newBlock],
      ),
    ),
  ]);
  return InsertBlockResult(
    objectId: objectId,
    blockId: blockId,
    changeId: changeId,
  );
}

/// Result of [removeBlockOffline].
class RemoveBlockResult {
  const RemoveBlockResult({
    required this.objectId,
    required this.blockId,
    required this.changeId,
    this.removedIds = const <String>[],
  });

  final String objectId;
  final String blockId;
  final String changeId;

  /// Every block the change removed: [blockId] and the blocks nested in it.
  final List<String> removedIds;
}

/// Removes one content block, and the blocks nested in it (such as a
/// toggle's children), from [objectId] with a signed `BlockRemove` change,
/// offline like [insertBlockOffline]. The title and the structural
/// `header`/`featuredRelations` blocks cannot be removed.
Future<RemoveBlockResult> removeBlockOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String blockId,
  Identity? identityOverride,
}) async {
  if (_scaffoldBlockIds.contains(blockId)) {
    throw ArgumentError.value(blockId, 'blockId', 'cannot be removed');
  }
  final write = await _ObjectWrite.open(
    objectId,
    db,
    config,
    identityOverride: identityOverride,
  );
  final blocks = await write.blocks();
  final ids = <String>[];
  void collect(String id) {
    if (ids.contains(id)) return;
    ids.add(id);
    for (final child in blocks[id]?.childrenIds ?? const <String>[]) {
      collect(child);
    }
  }

  collect(blockId);
  final changeId = await write.write([
    changes_proto.Change_Content(
      blockRemove: changes_proto.Change_BlockRemove(ids: ids),
    ),
  ]);
  return RemoveBlockResult(
    objectId: objectId,
    blockId: blockId,
    changeId: changeId,
    removedIds: ids,
  );
}

/// Result of [moveBlockOffline].
class MoveBlockResult {
  const MoveBlockResult({
    required this.objectId,
    required this.blockId,
    required this.changeId,
  });

  final String objectId;
  final String blockId;
  final String changeId;
}

/// Moves one content block (with the blocks nested in it) next to or into
/// [targetId] with a signed `BlockMove` change, offline like
/// [insertBlockOffline]. [position] is `Top` or `Bottom` to put it before or
/// after [targetId], or `Inner`/`InnerFirst` to make it the last or first
/// child of [targetId]. Scaffolding blocks cannot be moved, and a block
/// cannot be moved into itself or a block nested in it.
Future<MoveBlockResult> moveBlockOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String blockId,
  required String targetId,
  required Block_Position position,
  Identity? identityOverride,
}) async {
  if (_scaffoldBlockIds.contains(blockId)) {
    throw ArgumentError.value(blockId, 'blockId', 'cannot be moved');
  }
  if (!const {
    Block_Position.Top,
    Block_Position.Bottom,
    Block_Position.Inner,
    Block_Position.InnerFirst,
  }.contains(position)) {
    throw ArgumentError.value(position, 'position', 'is not supported');
  }
  if ((position == Block_Position.Top || position == Block_Position.Bottom) &&
      _scaffoldBlockIds.contains(targetId)) {
    throw ArgumentError.value(targetId, 'targetId', 'is page scaffolding');
  }
  final write = await _ObjectWrite.open(
    objectId,
    db,
    config,
    identityOverride: identityOverride,
  );
  final blocks = await write.blocks();
  if (!blocks.containsKey(blockId)) {
    throw ArgumentError.value(blockId, 'blockId', 'is not in this object');
  }
  if (!blocks.containsKey(targetId)) {
    throw ArgumentError.value(targetId, 'targetId', 'is not in this object');
  }
  bool contains(String ancestor, String id) {
    if (ancestor == id) return true;
    return (blocks[ancestor]?.childrenIds ?? const <String>[]).any(
      (child) => contains(child, id),
    );
  }

  if (contains(blockId, targetId)) {
    throw ArgumentError.value(targetId, 'targetId', 'is inside the block');
  }
  // As in [insertBlockOffline], `header` with Inner/InnerFirst names the
  // page's content area, which is under the root after the header.
  var moveTarget = targetId;
  var movePosition = position;
  if (targetId == 'header') {
    if (position == Block_Position.InnerFirst) {
      movePosition = Block_Position.Bottom;
    } else {
      moveTarget = _pageRootId(blocks, objectId);
    }
  } else if (_scaffoldBlockIds.contains(targetId)) {
    throw ArgumentError.value(targetId, 'targetId', 'is page scaffolding');
  }
  final changeId = await write.write([
    changes_proto.Change_Content(
      blockMove: changes_proto.Change_BlockMove(
        targetId: moveTarget,
        position: movePosition,
        ids: [blockId],
      ),
    ),
  ]);
  return MoveBlockResult(
    objectId: objectId,
    blockId: blockId,
    changeId: changeId,
  );
}

/// Result of [collectionAddOffline].
class CollectionAddResult {
  const CollectionAddResult({
    required this.collectionId,
    required this.memberId,
    required this.changeId,
  });

  final String collectionId;
  final String memberId;

  /// The new change, or null when [memberId] was already a member.
  final String? changeId;
}

/// Offline variant of [editCommand]'s `collectionAddId` path: appends
/// [memberId] to the end of the collection [collectionId] as one signed
/// local change.
/// Adding a member that is already there writes nothing.
Future<CollectionAddResult> collectionAddOffline(
  String collectionId,
  ManytypeDatabase db,
  CliConfig config, {
  required String memberId,
  Identity? identityOverride,
}) async {
  final write = await _ObjectWrite.open(
    collectionId,
    db,
    config,
    identityOverride: identityOverride,
  );
  final state = await _loadCollectionState(write.changes, write.treeKey);
  if (state == null) {
    throw StateError('Object $collectionId is not a collection');
  }
  if (state.memberIds.contains(memberId)) {
    return CollectionAddResult(
      collectionId: collectionId,
      memberId: memberId,
      changeId: null,
    );
  }
  final changeId = await write.write([
    // An empty afterId puts the member first, so name the last one.
    buildStoreSliceUpdateAdd(
      key: state.storeKey,
      ids: [memberId],
      afterId: state.memberIds.isEmpty ? '' : state.memberIds.last,
    ),
  ]);
  return CollectionAddResult(
    collectionId: collectionId,
    memberId: memberId,
    changeId: changeId,
  );
}

/// Result of [editRelationOffline].
class EditRelationOfflineResult {
  const EditRelationOfflineResult({
    required this.objectId,
    required this.relationKey,
    required this.changeId,
  });

  final String objectId;
  final String relationKey;
  final String changeId;
}

/// Offline variant of [editCommand]'s relation `DetailsSet` write path:
/// writes a single typed [Value] for [relationKey] via a signed
/// `DetailsSet` change, without the two `SyncService.sync()` calls
/// `editCommand` brackets its write with. Mirrors `editOffline`/
/// `insertBlockOffline`'s offline-only pattern -- a new function, not a
/// skip-sync flag, so `editCommand`'s existing online behavior (sync +
/// post-write verify, plus its file-relation and tag-delta read-modify-
/// write branches) stays untouched.
///
/// Scope: the value kinds constructible without an extra replay read --
/// [stringValue], [stringListValue] (full replace, e.g. tag lists),
/// [boolValue], [dateValue] (unix seconds), [objectIdValue], and [status]
/// (single-value status write). File-relation values and tag-delta
/// (add/remove against the existing list) are out of scope
/// here, same as they'd need a network round-trip or an extra replay read
/// respectively -- callers needing those still go through `editCommand`.
/// Exactly one of the typed value parameters must be non-null.
Future<EditRelationOfflineResult> editRelationOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String relationKey,
  String? stringValue,
  List<String>? stringListValue,
  String? boolValue,
  String? dateValue,
  String? objectIdValue,
  String? status,
  Identity? identityOverride,
}) async {
  final changes = await db.getChangesForObject(objectId);
  if (changes.isEmpty) {
    throw StateError('Object not found locally: run `manytype sync` first');
  }

  final currentHeads = await db.getObjectHeads(objectId);
  if (currentHeads.isEmpty) {
    throw StateError('No heads found for object $objectId');
  }

  String? snapshotBaseId;
  for (final c in changes) {
    final parents = jsonDecode(c.parentHeads) as List;
    if (parents.isEmpty) {
      snapshotBaseId = c.id;
      break;
    }
  }
  if (snapshotBaseId == null) {
    throw StateError('Could not find root change for object $objectId');
  }

  final identity =
      identityOverride ?? await Identity.fromMnemonic(config.mnemonic);
  final spaceId = identity.spaceId;
  final allObjects = await db.getObjectsBySpace(spaceId);
  final fallbackAclHeadId = await findAclRootId(db, allObjects, spaceId);

  final accountPrivRaw = Uint8List(64)
    ..setRange(0, 32, identity.accountSeed)
    ..setRange(32, 64, identity.accountKeyPair.publicKey);
  final spaceKey = await deriveSpaceKey(accountPrivRaw);
  final treeKey = await deriveTreeKey(spaceKey, objectId);
  final treeWriteMetadata = resolveTreeWriteMetadata(
    changes,
    currentHeads,
    fallbackAclHeadId: fallbackAclHeadId,
    fallbackSnapshotBaseId: snapshotBaseId,
  );

  final Value relationValue;
  if (stringValue != null) {
    relationValue = Value(stringValue: stringValue);
  } else if (stringListValue != null) {
    relationValue = Value(
      listValue: ListValue(
        values: stringListValue
            .map((value) => Value(stringValue: value))
            .toList(),
      ),
    );
  } else if (boolValue != null) {
    relationValue = Value(boolValue: boolValue == 'true');
  } else if (dateValue != null) {
    relationValue = Value(numberValue: int.parse(dateValue).toDouble());
  } else if (objectIdValue != null) {
    relationValue = Value(stringValue: objectIdValue);
  } else if (status != null) {
    relationValue = Value(stringValue: status);
  } else {
    throw StateError(
      'editRelationOffline requires stringValue, stringListValue, '
      'boolValue, dateValue, objectIdValue, or status',
    );
  }

  final relationContent = changes_proto.Change_Content(
    detailsSet: changes_proto.Change_DetailsSet(
      key: relationKey,
      value: relationValue,
    ),
  );
  final relationData = marshalChangeContent([relationContent]);

  final relationTreeChange = await buildTreeChange(
    currentHeads: currentHeads,
    aclHeadId: treeWriteMetadata.aclHeadId,
    snapshotBaseId: treeWriteMetadata.snapshotBaseId,
    changesData: await aesGcmEncrypt(treeKey, relationData),
    identityPrivateKey: identity.accountSeed,
    readKeyId: treeWriteMetadata.readKeyId,
  );

  await db.insertChange(
    relationTreeChange.id,
    objectId,
    relationTreeChange.rawChange,
    jsonEncode(currentHeads),
  );

  return EditRelationOfflineResult(
    objectId: objectId,
    relationKey: relationKey,
    changeId: relationTreeChange.id,
  );
}

/// Removes [relationKey]'s value from [objectId] with a signed
/// `DetailsUnset` change, offline like [editRelationOffline]. Built-in
/// metadata such as the name cannot be removed this way.
Future<EditRelationOfflineResult> removeRelationValueOffline(
  String objectId,
  ManytypeDatabase db,
  CliConfig config, {
  required String relationKey,
  Identity? identityOverride,
}) async {
  if (structuralRelationKeys.contains(relationKey)) {
    throw ArgumentError.value(relationKey, 'relationKey', 'is built in');
  }
  final write = await _ObjectWrite.open(
    objectId,
    db,
    config,
    identityOverride: identityOverride,
  );
  final changeId = await write.write([
    changes_proto.Change_Content(
      detailsUnset: changes_proto.Change_DetailsUnset(key: relationKey),
    ),
  ]);
  return EditRelationOfflineResult(
    objectId: objectId,
    relationKey: relationKey,
    changeId: changeId,
  );
}

/// Renames and/or recolors one status or tag option (an STRelationOption
/// object) with a signed `DetailsSet` change, offline like
/// [editRelationOffline]. The name goes to `name` and `text`, as
/// `createCommand` writes them; [color] must be in [optionColorPalette].
Future<EditRelationOfflineResult> editRelationOptionOffline(
  String optionId,
  ManytypeDatabase db,
  CliConfig config, {
  String? name,
  String? color,
  Identity? identityOverride,
}) async {
  final trimmed = name?.trim();
  if (trimmed == null && color == null) {
    throw ArgumentError('editRelationOptionOffline needs a name or a color');
  }
  if (trimmed != null && trimmed.isEmpty) {
    throw ArgumentError.value(name, 'name', 'is empty');
  }
  if (color != null && !optionColorPalette.contains(color)) {
    throw ArgumentError.value(color, 'color', 'is not in the palette');
  }
  final write = await _ObjectWrite.open(
    optionId,
    db,
    config,
    identityOverride: identityOverride,
  );
  changes_proto.Change_Content set(String key, String value) =>
      changes_proto.Change_Content(
        detailsSet: changes_proto.Change_DetailsSet(
          key: key,
          value: Value(stringValue: value),
        ),
      );
  final changeId = await write.write([
    if (trimmed != null) ...[set('name', trimmed), set('text', trimmed)],
    // `relationOptionColor` is what the official client reads; `color` keeps
    // older ManyType readers in step.
    if (color != null) ...[
      set('relationOptionColor', color),
      set('color', color),
    ],
  ]);
  return EditRelationOfflineResult(
    objectId: optionId,
    relationKey: trimmed != null ? 'name' : 'relationOptionColor',
    changeId: changeId,
  );
}

Future<({String storeKey, List<String> memberIds})?> _loadCollectionState(
  List<Change> changes,
  Uint8List treeKey,
) async {
  final snapshot = await replayObjectSnapshot(
    rawTreeChanges: changes
        .map((change) => Uint8List.fromList(change.rawBytes))
        .toList(growable: false),
    treeKey: treeKey,
  );
  final collections = _collectionsFromSnapshot(snapshot.collections);

  Block? dataviewBlock;
  for (final block in snapshot.blocks) {
    if (block.hasDataview() && block.dataview.isCollection) {
      dataviewBlock = block;
      break;
    }
  }
  if (dataviewBlock == null || dataviewBlock.dataview.views.isEmpty) {
    return null;
  }

  final storeKey = resolveCollectionStoreKeyFromLists(
    dataviewBlock.dataview,
    collections,
  );
  return (
    storeKey: storeKey,
    memberIds: List<String>.from(collections[storeKey] ?? const <String>[]),
  );
}

bool _detailValuesEqual(Value? actual, Value? expected) {
  if (actual == null || expected == null) {
    return actual == expected;
  }
  if (actual.hasStringValue() && expected.hasStringValue()) {
    return actual.stringValue == expected.stringValue;
  }
  if (actual.hasBoolValue() && expected.hasBoolValue()) {
    return actual.boolValue == expected.boolValue;
  }
  if (actual.hasNumberValue() && expected.hasNumberValue()) {
    return actual.numberValue == expected.numberValue;
  }
  if (actual.hasListValue() && expected.hasListValue()) {
    final actualValues = actual.listValue.values
        .where((value) => value.hasStringValue())
        .map((value) => value.stringValue)
        .toList(growable: false);
    final expectedValues = expected.listValue.values
        .where((value) => value.hasStringValue())
        .map((value) => value.stringValue)
        .toList(growable: false);
    return _stringListsEqual(actualValues, expectedValues);
  }
  return false;
}

bool _stringListsEqual(List<String> a, List<String> b) {
  if (a.length != b.length) {
    return false;
  }
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) {
      return false;
    }
  }
  return true;
}

Map<String, List<String>> _collectionsFromSnapshot(Struct snapshotCollections) {
  final collections = <String, List<String>>{};
  for (final entry in snapshotCollections.fields.entries) {
    if (!entry.value.hasListValue()) continue;
    collections[entry.key] = entry.value.listValue.values
        .where((value) => value.hasStringValue())
        .map((value) => value.stringValue)
        .toList();
  }
  return collections;
}

Future<String?> _resolvePrimaryTextBlockId(
  List<Change> changes,
  Uint8List treeKey,
) async {
  final replayed = await replayObjectState(
    rawTreeChanges: changes
        .map((change) => Uint8List.fromList(change.rawBytes))
        .toList(growable: false),
    treeKey: treeKey,
  );
  return _primaryTextBlockId(replayed.snapshot);
}

String? _primaryTextBlockId(SmartBlockSnapshotBase snapshot) {
  for (final block in snapshot.blocks) {
    if (block.id == 'title' && block.hasText()) {
      return block.id;
    }
  }
  for (final block in snapshot.blocks) {
    if (block.hasText()) {
      return block.id;
    }
  }
  return null;
}

String? _extractPrimaryTextBlockText(SmartBlockSnapshotBase snapshot) {
  final blockId = _primaryTextBlockId(snapshot);
  if (blockId == null) {
    return null;
  }
  for (final block in snapshot.blocks) {
    if (block.id == blockId && block.hasText()) {
      return block.text.text.trim();
    }
  }
  return null;
}

class _TreeWriteMetadata {
  const _TreeWriteMetadata({
    required this.aclHeadId,
    required this.snapshotBaseId,
    required this.readKeyId,
  });

  final String aclHeadId;
  final String snapshotBaseId;
  final String readKeyId;
}

_TreeWriteMetadata _resolveTreeWriteMetadata(
  List<Change> changes,
  List<String> currentHeads, {
  required String fallbackAclHeadId,
  required String fallbackSnapshotBaseId,
}) {
  final currentHeadSet = currentHeads.toSet();

  for (final stored in changes.reversed) {
    if (!currentHeadSet.contains(stored.id)) {
      continue;
    }
    final decoded = _decodeStoredTreeChange(stored);
    if (decoded == null) {
      continue;
    }
    final aclHeadId = decoded.aclHeadId.isNotEmpty
        ? decoded.aclHeadId
        : fallbackAclHeadId;
    final snapshotBaseId = decoded.isSnapshot
        ? stored.id
        : decoded.snapshotBaseId.isNotEmpty
        ? decoded.snapshotBaseId
        : fallbackSnapshotBaseId;
    final readKeyId = decoded.readKeyId.isNotEmpty
        ? decoded.readKeyId
        : aclHeadId;
    return _TreeWriteMetadata(
      aclHeadId: aclHeadId,
      snapshotBaseId: snapshotBaseId,
      readKeyId: readKeyId,
    );
  }

  return _TreeWriteMetadata(
    aclHeadId: fallbackAclHeadId,
    snapshotBaseId: fallbackSnapshotBaseId,
    readKeyId: fallbackAclHeadId,
  );
}

TreeChange? _decodeStoredTreeChange(Change stored) {
  try {
    final rawTreeChange = RawTreeChange.fromBuffer(stored.rawBytes);
    if (rawTreeChange.payload.isEmpty) {
      return null;
    }
    return TreeChange.fromBuffer(rawTreeChange.payload);
  } catch (_) {
    return null;
  }
}

Future<String> _findAclRootId(
  ManytypeDatabase db,
  List<StoredObject> objects,
  String spaceId,
) async {
  for (final object in objects) {
    final changes = await db.getChangesForObject(object.id);
    if (changes.isEmpty) continue;
    for (final change in changes) {
      try {
        final aclRoot = tryDecodeAclRootFromRawRecordBytes(
          Uint8List.fromList(change.rawBytes),
        );
        if (aclRoot != null && aclRoot.spaceId == spaceId) {
          return object.id;
        }
      } catch (_) {
        continue;
      }
    }
  }
  throw StateError('Space bootstrap is missing an ACL root');
}

class _FileRelationWriteResult {
  const _FileRelationWriteResult({
    required this.fileObjectId,
    required this.cid,
    required this.fileName,
    required this.mime,
    required this.uploaded,
  });

  final String fileObjectId;
  final String cid;
  final String fileName;
  final String mime;
  final bool uploaded;
}

Future<_FileRelationWriteResult> _createFileObjectForRelation({
  required ManytypeDatabase db,
  required CliConfig config,
  String? networkConfigPath,
  String? networkConfigContent,
  required Identity identity,
  required String spaceId,
  required Uint8List spaceKey,
  required String aclHeadId,
  required Uint8List bytes,
  required String fileName,
}) async {
  final mime = _inferMimeType(fileName);
  final layout = _layoutForMime(mime);
  final fileType = _fileBlockTypeForMime(mime);
  final addedAt = Int64(DateTime.now().millisecondsSinceEpoch ~/ 1000);

  final rootChange = await buildRootChange(
    spaceId: spaceId,
    aclHeadId: aclHeadId,
    identityPrivateKey: identity.accountSeed,
    changePayload: _encodeObjectChangePayloadSmartblockType(
      SmartBlockType.FileObject.value,
    ),
  );
  final fileObjectId = rootChange.id;

  final uploadResult = await uploadBlobWithNetworkConfig(
    db,
    config,
    networkConfigPath: networkConfigPath,
    networkConfigContent: networkConfigContent,
    identity: identity,
    fileId: fileObjectId,
    bytes: bytes,
  );

  final snapshotBase = createMinimalPageSnapshotBase(
    objectId: fileObjectId,
    title: fileName,
  );
  snapshotBase.details = Struct()
    ..fields['name'] = Value(stringValue: fileName)
    ..fields['layout'] = Value(numberValue: layout.toDouble())
    ..fields['mime'] = Value(stringValue: mime)
    ..fields['sizeInBytes'] = Value(numberValue: bytes.length.toDouble())
    ..fields['tag'] = Value(listValue: ListValue())
    ..fields['internalFlags'] = Value(listValue: ListValue());
  snapshotBase.fileInfo = FileInfo(fileId: fileObjectId);

  final headerBlock = snapshotBase.blocks.firstWhere(
    (block) => block.id == 'header',
  );
  headerBlock.childrenIds.add('file');
  snapshotBase.blocks.add(
    Block(
      id: 'file',
      file: Block_Content_File(
        hash: uploadResult.cid,
        name: fileName,
        type: fileType,
        mime: mime,
        size: Int64(bytes.length),
        addedAt: addedAt,
        state: Block_Content_File_State.Done,
        style: Block_Content_File_Style.Auto,
        targetObjectId: fileObjectId,
      ),
    ),
  );

  final snapshotChangeBytes = Uint8List.fromList(
    changes_proto.Change(
      snapshot: changes_proto.Change_Snapshot(
        data: snapshotBase,
        fileKeys: [changes_proto.Change_FileKeys(hash: uploadResult.cid)],
      ),
    ).writeToBuffer(),
  );
  final fileTreeKey = await deriveTreeKey(spaceKey, fileObjectId);
  final snapshotChange = await buildTreeChange(
    currentHeads: [rootChange.id],
    aclHeadId: aclHeadId,
    snapshotBaseId: rootChange.id,
    changesData: await aesGcmEncrypt(fileTreeKey, snapshotChangeBytes),
    identityPrivateKey: identity.accountSeed,
    isSnapshot: true,
    readKeyId: aclHeadId,
  );

  await db.insertObject(fileObjectId, spaceId);
  await db.insertChange(
    rootChange.id,
    fileObjectId,
    rootChange.rawChange,
    jsonEncode([]),
  );
  await db.insertChange(
    snapshotChange.id,
    fileObjectId,
    snapshotChange.rawChange,
    jsonEncode([rootChange.id]),
  );
  await db.upsertAttachmentRef(
    spaceId: spaceId,
    objectId: fileObjectId,
    fileId: fileObjectId,
    cid: uploadResult.cid,
  );

  return _FileRelationWriteResult(
    fileObjectId: fileObjectId,
    cid: uploadResult.cid,
    fileName: fileName,
    mime: mime,
    uploaded: uploadResult.uploaded,
  );
}

String _inferMimeType(String fileName) {
  final extension = p.extension(fileName).toLowerCase();
  return switch (extension) {
    '.pdf' => 'application/pdf',
    '.png' => 'image/png',
    '.jpg' || '.jpeg' => 'image/jpeg',
    '.gif' => 'image/gif',
    '.webp' => 'image/webp',
    '.bmp' => 'image/bmp',
    '.svg' => 'image/svg+xml',
    '.tif' || '.tiff' => 'image/tiff',
    '.heic' => 'image/heic',
    '.heif' => 'image/heif',
    '.mp3' => 'audio/mpeg',
    '.wav' => 'audio/wav',
    '.ogg' => 'audio/ogg',
    '.m4a' => 'audio/mp4',
    '.aac' => 'audio/aac',
    '.flac' => 'audio/flac',
    '.mp4' => 'video/mp4',
    '.mov' => 'video/quicktime',
    '.m4v' => 'video/x-m4v',
    '.webm' => 'video/webm',
    '.mkv' => 'video/x-matroska',
    '.avi' => 'video/x-msvideo',
    _ => 'application/octet-stream',
  };
}

int _layoutForMime(String mime) {
  if (mime == 'application/pdf') {
    return 20;
  }
  if (mime.startsWith('image/')) {
    return 8;
  }
  if (mime.startsWith('audio/')) {
    return 15;
  }
  if (mime.startsWith('video/')) {
    return 16;
  }
  return 6;
}

Block_Content_File_Type _fileBlockTypeForMime(String mime) {
  if (mime == 'application/pdf') {
    return Block_Content_File_Type.PDF;
  }
  if (mime.startsWith('image/')) {
    return Block_Content_File_Type.Image;
  }
  if (mime.startsWith('audio/')) {
    return Block_Content_File_Type.Audio;
  }
  if (mime.startsWith('video/')) {
    return Block_Content_File_Type.Video;
  }
  return Block_Content_File_Type.File;
}

Uint8List _encodeVarint(int value) {
  var v = value;
  final out = <int>[];
  while (v >= 0x80) {
    out.add((v & 0x7f) | 0x80);
    v >>= 7;
  }
  out.add(v & 0x7f);
  return Uint8List.fromList(out);
}

Uint8List _encodeObjectChangePayloadSmartblockType(int smartBlockType) {
  final bytes = BytesBuilder()
    ..addByte(0x08)
    ..add(_encodeVarint(smartBlockType));
  return bytes.toBytes();
}
