import 'package:anytype/anytype.dart';
import 'package:manytype_protocol/models.dart'
    show Block_Content_Text_Style, Block_Position;

/// The demo workspace: a short tour, two collections of typed objects with
/// coloured statuses and tags, a template and a note made from it.
///
/// [DemoWorkspaceSeeder] writes it with the same offline commands the editor
/// uses. Every step first looks for what an interrupted run already wrote,
/// so running the seeder again finishes the job without doubling anything.

/// Detail on the Start here page that marks the whole seed as complete.
const demoWorkspaceMarkerKey = '_manytypeGuestDemo';
const demoWorkspaceMarkerValue = 'v2';

/// Called before every write with a short description of it. Tests throw
/// from here to stop a seed part way through.
typedef DemoSeedWriteObserver = void Function(String step);

class DemoLink {
  const DemoLink(this.text, {this.objectKey, this.url})
    : assert((objectKey == null) != (url == null));

  /// The run of the block's text that carries the link.
  final String text;

  /// The demo object the run links to.
  final String? objectKey;
  final String? url;
}

class DemoBlock {
  const DemoBlock(
    this.kind,
    this.text, {
    this.checked = false,
    this.children = const <DemoBlock>[],
    this.links = const <DemoLink>[],
  });

  const DemoBlock.text(String text, {List<DemoLink> links = const []})
    : this(NewBlockKind.text, text, links: links);
  const DemoBlock.heading(String text) : this(NewBlockKind.heading, text);
  const DemoBlock.bullet(String text) : this(NewBlockKind.bulleted, text);
  const DemoBlock.numbered(String text) : this(NewBlockKind.numbered, text);
  const DemoBlock.check(String text, {bool checked = false})
    : this(NewBlockKind.checkbox, text, checked: checked);
  const DemoBlock.code(String text) : this(NewBlockKind.code, text);
  const DemoBlock.callout(String text) : this(NewBlockKind.callout, text);
  const DemoBlock.toggle(String text, List<DemoBlock> children)
    : this(NewBlockKind.toggle, text, children: children);
  const DemoBlock.divider() : this(NewBlockKind.divider, '');

  final NewBlockKind kind;
  final String text;
  final bool checked;
  final List<DemoBlock> children;
  final List<DemoLink> links;
}

enum DemoValueKind { text, status, tags, date, object }

class DemoValue {
  const DemoValue.text(this.relation, String value)
    : kind = DemoValueKind.text,
      values = const <String>[],
      text = value;
  const DemoValue.status(this.relation, String option)
    : kind = DemoValueKind.status,
      values = const <String>[],
      text = option;
  const DemoValue.tags(this.relation, this.values)
    : kind = DemoValueKind.tags,
      text = '';
  const DemoValue.date(this.relation, String isoDate)
    : kind = DemoValueKind.date,
      values = const <String>[],
      text = isoDate;
  const DemoValue.object(this.relation, String objectKey)
    : kind = DemoValueKind.object,
      values = const <String>[],
      text = objectKey;

  /// The relation's name, as in [DemoRelation.name].
  final String relation;
  final DemoValueKind kind;

  /// Text, the status option name, the date (YYYY-MM-DD) or the key of the
  /// linked object.
  final String text;

  /// Tag option names.
  final List<String> values;
}

class DemoRelation {
  const DemoRelation(
    this.name,
    this.format, {
    this.options = const <(String, String)>[],
  });

  final String name;

  /// A `createCommand` relation format: text, status, tag, date or object.
  final String format;

  /// Status or tag options as (name, colour).
  final List<(String, String)> options;
}

enum DemoObjectKind { page, collection, template, fromTemplate }

class DemoObject {
  const DemoObject({
    required this.key,
    required this.name,
    this.kind = DemoObjectKind.page,
    this.typeName,
    this.templateKey,
    this.blocks = const <DemoBlock>[],
    this.values = const <DemoValue>[],
    this.members = const <String>[],
  });

  final String key;
  final String name;
  final DemoObjectKind kind;

  /// The demo type the object has, or the type a template is for.
  final String? typeName;

  /// For [DemoObjectKind.fromTemplate]: the key of the template it copies.
  final String? templateKey;
  final List<DemoBlock> blocks;
  final List<DemoValue> values;

  /// For a collection: the keys of its members, in order.
  final List<String> members;
}

class DemoWorkspaceSpec {
  const DemoWorkspaceSpec({
    required this.types,
    required this.relations,
    required this.objects,
    required this.landingKey,
  });

  final List<String> types;
  final List<DemoRelation> relations;

  /// In creation order. A template comes before the objects made from it.
  final List<DemoObject> objects;

  /// The object the demo opens on, which also carries the completion
  /// marker.
  final String landingKey;
}

const _startHere = 'start-here';
const _projects = 'projects';
const _readingList = 'reading-list';
const _syncServer = 'project-sync-server';
const _trip = 'project-trip';
const _bread = 'project-bread';
const _fence = 'project-fence';
const _meetingTemplate = 'meeting-template';
const _checkIn = 'meeting-check-in';
const _bookLoaf = 'book-loaf';
const _bookRooms = 'book-rooms';
const _bookBirds = 'book-birds';
const _bookLake = 'book-lake';

/// The demo workspace ManyType seeds for "Explore demo workspace".
const demoWorkspaceSpec = DemoWorkspaceSpec(
  landingKey: _startHere,
  types: <String>['Project', 'Book', 'Meeting note'],
  relations: <DemoRelation>[
    DemoRelation(
      'Status',
      'status',
      options: <(String, String)>[
        ('Planning', 'yellow'),
        ('Active', 'blue'),
        ('Done', 'lime'),
      ],
    ),
    DemoRelation(
      'Tags',
      'tag',
      options: <(String, String)>[
        ('Self-hosting', 'purple'),
        ('Travel', 'ice'),
        ('Learning', 'orange'),
        ('Home', 'teal'),
      ],
    ),
    DemoRelation('Due date', 'date'),
    DemoRelation('Author', 'text'),
    DemoRelation(
      'Reading status',
      'status',
      options: <(String, String)>[
        ('To read', 'grey'),
        ('Reading', 'blue'),
        ('Finished', 'lime'),
      ],
    ),
    DemoRelation('Project', 'object'),
  ],
  objects: <DemoObject>[
    DemoObject(
      key: _startHere,
      name: 'Start here',
      blocks: <DemoBlock>[
        DemoBlock.text(
          'This workspace is a small example of what ManyType holds. It is '
          'stored on this device, and you can change or delete any of it.',
        ),
        DemoBlock.heading('Pages'),
        DemoBlock.text(
          'A page is a document made of blocks: text, headings, lists, '
          'checkboxes, toggles, quotes, code and dividers. This page is one. '
          'Click any line to edit it, or add a block at the bottom.',
        ),
        DemoBlock.heading('Types and properties'),
        DemoBlock.text(
          'A type says what kind of object something is: projects, books and '
          'meeting notes each have one, listed under Types. A property is a '
          'named value such as a status, tags, a date or a link to another '
          'object. Open Properties at the end of a page to change them.',
        ),
        DemoBlock.heading('Collections'),
        DemoBlock.text(
          'A collection is a list of objects you pick. Projects and Reading '
          'list are collections, and the sidebar lists both.',
          links: <DemoLink>[
            DemoLink('Projects', objectKey: _projects),
            DemoLink('Reading list', objectKey: _readingList),
          ],
        ),
        DemoBlock.heading('Templates'),
        DemoBlock.text(
          'A template is a starting point for objects of one type. The Weekly '
          'check-in note was made from the Meeting notes template.',
          links: <DemoLink>[
            DemoLink('Weekly check-in', objectKey: _checkIn),
            DemoLink('Meeting notes template', objectKey: _meetingTemplate),
          ],
        ),
        DemoBlock.heading('Things to try'),
        DemoBlock.check('Open this page', checked: true),
        DemoBlock.check('Expand the toggle below'),
        DemoBlock.check("Change a project's status in its properties"),
        DemoBlock.check('Make a page of your own with New page'),
        DemoBlock.toggle('Where is my data?', <DemoBlock>[
          DemoBlock.text(
            'In this browser or on this device. Nothing leaves it unless you '
            'set up sync with a server you choose. Run my own sync server '
            'walks through running one.',
            links: <DemoLink>[
              DemoLink('Run my own sync server', objectKey: _syncServer),
            ],
          ),
        ]),
        DemoBlock.divider(),
        DemoBlock.text(
          'When you are done looking around, delete what you do not need and '
          'make something of your own.',
        ),
      ],
    ),
    DemoObject(
      key: _meetingTemplate,
      name: 'Meeting notes',
      kind: DemoObjectKind.template,
      typeName: 'Meeting note',
      blocks: <DemoBlock>[
        DemoBlock.heading('Agenda'),
        DemoBlock.numbered(''),
        DemoBlock.heading('Decisions'),
        DemoBlock.bullet(''),
        DemoBlock.heading('Action items'),
        DemoBlock.check(''),
      ],
    ),
    DemoObject(
      key: _syncServer,
      name: 'Run my own sync server',
      typeName: 'Project',
      values: <DemoValue>[
        DemoValue.status('Status', 'Active'),
        DemoValue.tags('Tags', <String>['Self-hosting']),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'A checklist for running manytype_server on a machine I control '
          'and pointing ManyType at it. Run the commands from the rust '
          'folder of the ManyType source.',
        ),
        DemoBlock.callout(
          'The server is for a private network. Keep its QUIC port behind a '
          'VPN or a firewall allowlist, never on the open internet.',
        ),
        DemoBlock.heading('Build and check'),
        DemoBlock.check('Build the release binary', checked: true),
        DemoBlock.code('cargo build --release --locked -p manytype_server'),
        DemoBlock.check('Run the deployment smoke test', checked: true),
        DemoBlock.code('./manytype_server/deploy/test-deployment.sh'),
        DemoBlock.heading('Install and configure'),
        DemoBlock.check('Create the service user and install the files'),
        DemoBlock.code(
          'sudo useradd --system --home-dir /var/lib/manytype --shell '
          '/usr/sbin/nologin manytype\n'
          'sudo install -d -o manytype -g manytype -m 0700 /var/lib/manytype\n'
          'sudo install -d -o root -g manytype -m 0750 /etc/manytype\n'
          'sudo install -o root -g root -m 0755 target/release/manytype_server '
          '/usr/local/bin/manytype_server\n'
          'sudo install -o root -g manytype -m 0640 '
          'manytype_server/deploy/server.toml.example '
          '/etc/manytype/server.toml\n'
          'sudo install -o root -g root -m 0644 '
          'manytype_server/deploy/manytype-server.service '
          '/etc/systemd/system/manytype-server.service',
        ),
        DemoBlock.check(
          'Fill in /etc/manytype/server.toml: the private quic_listen '
          'address, and one [[allowed_principals]] entry with the Device peer '
          'ID and Account identity from the Account page',
        ),
        DemoBlock.check('Check the configuration'),
        DemoBlock.code(
          'sudo -u manytype /usr/local/bin/manytype_server check-config '
          '--config /etc/manytype/server.toml',
        ),
        DemoBlock.heading('Serve'),
        DemoBlock.check(
          'Start the service, which runs the serve command below, and check '
          'that it is ready',
        ),
        DemoBlock.code(
          '/usr/local/bin/manytype_server serve --config '
          '/etc/manytype/server.toml',
        ),
        DemoBlock.code(
          'sudo systemctl daemon-reload\n'
          'sudo systemctl enable --now manytype-server.service\n'
          'curl --fail http://127.0.0.1:33021/healthz\n'
          'curl --fail http://127.0.0.1:33021/readyz',
        ),
        DemoBlock.check(
          'Copy network_address from the server_ready event into network_id, '
          'then restart',
        ),
        DemoBlock.code('journalctl -u manytype-server.service -o json-pretty'),
        DemoBlock.heading('Point ManyType at it'),
        DemoBlock.numbered(
          'Open Sync in the sidebar, or the sync button in the header on a '
          'phone.',
        ),
        DemoBlock.numbered(
          "Enter the server's private address and port 33020 as the "
          'coordinator address.',
        ),
        DemoBlock.numbered(
          'Enter peer_id from the server_ready event as the peer ID and '
          'network_id from server.toml as the network ID, then choose Use '
          'configuration.',
        ),
        DemoBlock.heading('Backups'),
        DemoBlock.check('Take an offline backup'),
        DemoBlock.code(
          'sudo systemctl stop manytype-server.service\n'
          'sudo -u manytype manytype_server backup --config '
          '/etc/manytype/server.toml --output '
          r'/srv/backups/manytype-$(date +%Y%m%dT%H%M%SZ)'
          '\n'
          'sudo systemctl start manytype-server.service',
        ),
        DemoBlock.check('Practise a restore'),
        DemoBlock.code(
          'sudo systemctl stop manytype-server.service\n'
          'sudo -u manytype manytype_server restore --config '
          '/etc/manytype/server.toml --input /srv/backups/manytype-SNAPSHOT '
          '--force\n'
          'sudo systemctl start manytype-server.service\n'
          'curl --fail http://127.0.0.1:33021/readyz',
        ),
        DemoBlock.text(
          "Snapshots leave out identity.key. Keep that file in the host's "
          'separate encrypted backup.',
        ),
      ],
    ),
    DemoObject(
      key: _trip,
      name: 'Weekend on the coast',
      typeName: 'Project',
      values: <DemoValue>[
        DemoValue.status('Status', 'Planning'),
        DemoValue.tags('Tags', <String>['Travel']),
        DemoValue.date('Due date', '2027-05-14'),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'Two nights by the sea in May. Train there, walk the cliff path, '
          'eat well.',
        ),
        DemoBlock.heading('Before we go'),
        DemoBlock.check('Book the train tickets', checked: true),
        DemoBlock.check('Book a room near the harbour', checked: true),
        DemoBlock.check('Check the tide times for the cliff walk'),
        DemoBlock.check('Ask a neighbour to water the plants'),
        DemoBlock.toggle('Packing', <DemoBlock>[
          DemoBlock.bullet('Walking boots and a rain jacket'),
          DemoBlock.bullet('Swimming things, in case it is warm'),
          DemoBlock.bullet('Charger, binoculars, a book'),
        ]),
        DemoBlock.text(
          'For the birds on the cliffs: A Field Guide to Coastal Birds.',
          links: <DemoLink>[
            DemoLink('A Field Guide to Coastal Birds', objectKey: _bookBirds),
          ],
        ),
      ],
    ),
    DemoObject(
      key: _bread,
      name: 'Learn to bake bread',
      typeName: 'Project',
      values: <DemoValue>[
        DemoValue.status('Status', 'Active'),
        DemoValue.tags('Tags', <String>['Learning', 'Home']),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'One loaf a week until a plain sourdough comes out right.',
        ),
        DemoBlock.heading('Plan'),
        DemoBlock.numbered('Weeks 1 and 2: a simple yeasted loaf'),
        DemoBlock.numbered('Weeks 3 and 4: start and feed a sourdough starter'),
        DemoBlock.numbered(
          'Weeks 5 to 8: one sourdough loaf a week, changing one thing at a '
          'time',
        ),
        DemoBlock(
          NewBlockKind.quote,
          'Basic sourdough: 500 g strong white flour, 350 g water, 100 g '
          'active starter, 10 g salt.',
        ),
        DemoBlock.heading('Log'),
        DemoBlock.check('Week 1: dense but edible', checked: true),
        DemoBlock.check('Week 2: better rise, pale crust', checked: true),
        DemoBlock.check('Week 3: the starter is bubbling'),
        DemoBlock.text(
          'Reading for this: The Patient Loaf.',
          links: <DemoLink>[DemoLink('The Patient Loaf', objectKey: _bookLoaf)],
        ),
      ],
    ),
    DemoObject(
      key: _fence,
      name: 'Fix the garden fence',
      typeName: 'Project',
      values: <DemoValue>[
        DemoValue.status('Status', 'Done'),
        DemoValue.tags('Tags', <String>['Home']),
        DemoValue.date('Due date', '2026-11-21'),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'Three panels came down in the autumn storm. Replaced them and '
          'stained the whole run.',
        ),
        DemoBlock.check('Measure the gaps between the posts', checked: true),
        DemoBlock.check('Buy three panels and a tin of stain', checked: true),
        DemoBlock.check('Fit the panels', checked: true),
        DemoBlock.check('Stain both sides', checked: true),
        DemoBlock.text('Spent about 140 on panels, stain and screws.'),
      ],
    ),
    DemoObject(
      key: _checkIn,
      name: 'Weekly check-in',
      kind: DemoObjectKind.fromTemplate,
      templateKey: _meetingTemplate,
      typeName: 'Meeting note',
      values: <DemoValue>[DemoValue.object('Project', _trip)],
      blocks: <DemoBlock>[
        DemoBlock.heading('Agenda'),
        DemoBlock.numbered('Budget for the coast weekend'),
        DemoBlock.numbered('Who books the room'),
        DemoBlock.heading('Decisions'),
        DemoBlock.bullet('Keep it to two nights and travel by train'),
        DemoBlock.heading('Action items'),
        DemoBlock.check('Book the train tickets', checked: true),
        DemoBlock.check('Look up tide times'),
      ],
    ),
    DemoObject(
      key: _bookLoaf,
      name: 'The Patient Loaf',
      typeName: 'Book',
      values: <DemoValue>[
        DemoValue.text('Author', 'Mara Linden'),
        DemoValue.status('Reading status', 'Reading'),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'Good chapters on starters and timing. Notes go in Learn to bake '
          'bread.',
          links: <DemoLink>[DemoLink('Learn to bake bread', objectKey: _bread)],
        ),
      ],
    ),
    DemoObject(
      key: _bookRooms,
      name: 'Small Rooms, Good Light',
      typeName: 'Book',
      values: <DemoValue>[
        DemoValue.text('Author', 'Theo Ashgrove'),
        DemoValue.status('Reading status', 'Finished'),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'Short essays about making a small flat work. The chapter on '
          'storage was the useful one.',
        ),
      ],
    ),
    DemoObject(
      key: _bookBirds,
      name: 'A Field Guide to Coastal Birds',
      typeName: 'Book',
      values: <DemoValue>[
        DemoValue.text('Author', 'Ines Harrow'),
        DemoValue.status('Reading status', 'To read'),
      ],
      blocks: <DemoBlock>[DemoBlock.text('To take on the coast weekend.')],
    ),
    DemoObject(
      key: _bookLake,
      name: 'The Long Way Round the Lake',
      typeName: 'Book',
      values: <DemoValue>[
        DemoValue.text('Author', 'Oskar Vell'),
        DemoValue.status('Reading status', 'To read'),
      ],
      blocks: <DemoBlock>[
        DemoBlock.text('A novel a friend lent me. Slow start, they say.'),
      ],
    ),
    DemoObject(
      key: _projects,
      name: 'Projects',
      kind: DemoObjectKind.collection,
      members: <String>[_syncServer, _trip, _bread, _fence],
      blocks: <DemoBlock>[
        DemoBlock.text(
          'Things I am working on. Each one is a Project with a status and '
          'tags.',
        ),
      ],
    ),
    DemoObject(
      key: _readingList,
      name: 'Reading list',
      kind: DemoObjectKind.collection,
      members: <String>[_bookLoaf, _bookRooms, _bookBirds, _bookLake],
      blocks: <DemoBlock>[
        DemoBlock.text('Books to read and books I have read.'),
      ],
    ),
  ],
);

/// The uniqueKey `createCommand` gives a type or relation named [name].
String demoUniqueKey(String name) => name
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
    .replaceAll(RegExp(r'-+'), '-')
    .replaceAll(RegExp(r'^-|-$'), '');

Block_Content_Text_Style _styleOf(NewBlockKind kind) => switch (kind) {
  NewBlockKind.text => Block_Content_Text_Style.Paragraph,
  NewBlockKind.heading => Block_Content_Text_Style.Header2,
  NewBlockKind.bulleted => Block_Content_Text_Style.Marked,
  NewBlockKind.numbered => Block_Content_Text_Style.Numbered,
  NewBlockKind.checkbox => Block_Content_Text_Style.Checkbox,
  NewBlockKind.toggle => Block_Content_Text_Style.Toggle,
  NewBlockKind.quote => Block_Content_Text_Style.Quote,
  NewBlockKind.callout => Block_Content_Text_Style.Callout,
  NewBlockKind.code => Block_Content_Text_Style.Code,
  NewBlockKind.divider => Block_Content_Text_Style.Paragraph,
};

bool _sameKind(ReplayedBlockView block, NewBlockKind kind) =>
    kind == NewBlockKind.divider
    ? block.isDivider
    : !block.isDivider && block.style == _styleOf(kind);

/// Writes [spec] into the open account, resuming whatever an earlier,
/// interrupted run left behind.
class DemoWorkspaceSeeder {
  DemoWorkspaceSeeder({
    required this.db,
    required this.config,
    required this.identity,
    this.spec = demoWorkspaceSpec,
    this.onWrite,
  });

  final ManytypeDatabase db;
  final CliConfig config;
  final Identity identity;
  final DemoWorkspaceSpec spec;
  final DemoSeedWriteObserver? onWrite;

  final _typeIds = <String, String>{};
  final _relationKeys = <String, String>{};
  final _optionIds = <String, String>{};
  final _objectIds = <String, String>{};

  /// How many writes this run made.
  int writes = 0;

  List<ObjectMeta> _metas = const <ObjectMeta>[];

  void _write(String step) {
    writes++;
    onWrite?.call(step);
  }

  /// Seeds the workspace and returns the id of the landing object.
  /// [metas] is the account's object list, if the caller already has it.
  Future<String> run({List<ObjectMeta>? metas}) async {
    // Each part is one transaction: an interrupted run keeps the parts it
    // finished, and the store syncs to disk once per part instead of once
    // per write, which is most of the time a seed takes. One object list
    // serves the whole run: listing replays every object, and nothing a
    // run writes changes what the list says about earlier runs.
    final listed = metas ?? await _list();
    _metas = listed;
    await db.transaction(() => _ensureSchema(listed));
    for (final object in spec.objects) {
      await db.transaction(() => _ensureObject(object, listed));
    }
    for (final object in spec.objects) {
      await db.transaction(() async {
        await _ensureValues(object);
        await _ensureMembers(object);
      });
    }
    final landingId = _objectIds[spec.landingKey]!;
    _write('mark complete');
    await editRelationOffline(
      landingId,
      db,
      config,
      relationKey: demoWorkspaceMarkerKey,
      stringValue: demoWorkspaceMarkerValue,
      identityOverride: identity,
    );
    return landingId;
  }

  Future<List<ObjectMeta>> _list() =>
      listCommand(db, config, identityOverride: identity);

  Future<void> _ensureSchema(List<ObjectMeta> metas) async {
    for (final name in spec.types) {
      final key = demoUniqueKey(name);
      final found = metas.where(
        (m) =>
            m.types.contains('ot-objectType') && m.details['uniqueKey'] == key,
      );
      if (found.isNotEmpty) {
        _typeIds[name] = found.first.id;
        continue;
      }
      _write('type $name');
      _typeIds[name] = (await createCommand(
        name,
        db,
        config,
        asType: true,
        identityOverride: identity,
      )).objectId;
    }
    for (final relation in spec.relations) {
      final key = demoUniqueKey(relation.name);
      _relationKeys[relation.name] = key;
      final found = metas.any(
        (m) => m.types.contains('ot-relation') && m.details['uniqueKey'] == key,
      );
      if (!found) {
        _write('relation ${relation.name}');
        await createCommand(
          relation.name,
          db,
          config,
          asRelation: true,
          format: relation.format,
          identityOverride: identity,
        );
      }
      for (final (option, color) in relation.options) {
        final existing = metas.where(
          (m) =>
              m.types.contains('ot-relationOption') &&
              m.details['relationKey'] == key &&
              m.name == option,
        );
        if (existing.isNotEmpty) {
          _optionIds['$key/$option'] = existing.first.id;
          continue;
        }
        _write('option ${relation.name} $option');
        _optionIds['$key/$option'] = (await createCommand(
          option,
          db,
          config,
          asRelationOption: true,
          name: option,
          forRelation: key,
          color: color,
          identityOverride: identity,
        )).objectId;
      }
    }
  }

  static bool _isKind(DemoObject object, ObjectMeta meta) =>
      switch (object.kind) {
        DemoObjectKind.collection => meta.isCollection,
        DemoObjectKind.template => meta.types.contains('ot-template'),
        _ =>
          !meta.isCollection &&
              !meta.types.contains('ot-template') &&
              !meta.types.contains('ot-objectType') &&
              !meta.types.contains('ot-relation') &&
              !meta.types.contains('ot-relationOption'),
      };

  /// The object an earlier run made for [object], found by its name and
  /// kind. Only a fresh demo account is seeded, so names do not collide.
  ObjectMeta? _find(DemoObject object, List<ObjectMeta> metas) {
    for (final meta in metas) {
      if (meta.name == object.name && _isKind(object, meta)) return meta;
    }
    return null;
  }

  Future<void> _ensureObject(DemoObject object, List<ObjectMeta> metas) async {
    final existing = _find(object, metas);
    String id;
    if (existing != null) {
      id = existing.id;
    } else {
      _write('create ${object.key}');
      final typeId = object.typeName == null ? null : _typeIds[object.typeName];
      id = (await switch (object.kind) {
        DemoObjectKind.page => createCommand(
          object.name,
          db,
          config,
          assignedType: typeId,
          identityOverride: identity,
        ),
        DemoObjectKind.collection => createCommand(
          object.name,
          db,
          config,
          asCollection: true,
          identityOverride: identity,
        ),
        DemoObjectKind.template => createCommand(
          object.name,
          db,
          config,
          asTemplate: true,
          targetObjectType: typeId,
          identityOverride: identity,
        ),
        DemoObjectKind.fromTemplate => createCommand(
          object.name,
          db,
          config,
          templateId: _objectIds[object.templateKey],
          identityOverride: identity,
        ),
      }).objectId;
    }
    _objectIds[object.key] = id;
    await _ensureBlocks(object, id);
  }

  /// Brings [objectId]'s blocks in line with [object]'s. Blocks already
  /// there in order are kept, empty template lines are filled in, and the
  /// rest are added after the block before them.
  Future<void> _ensureBlocks(DemoObject object, String objectId) async {
    if (object.blocks.isEmpty) return;
    final replayed = await replayObjectBlocks(
      db,
      config,
      objectId,
      identityOverride: identity,
    );
    final existing = <ReplayedBlockView>[
      for (final block in replayed?.blocks ?? const <ReplayedBlockView>[])
        if (block.id != 'title') block,
    ];
    final used = <String>{};
    // Each block with its id, the links it has and whether it is ticked.
    final placed = <(DemoBlock, String, List<ReplayedLink>, bool)>[];

    Future<void> place(List<DemoBlock> blocks, {String? parentId}) async {
      String? previousId;
      for (final block in blocks) {
        final candidates = existing.where(
          (e) => e.parentId == parentId && !used.contains(e.id),
        );
        final next = candidates.isEmpty ? null : candidates.first;
        String id;
        var links = const <ReplayedLink>[];
        var checked = block.checked;
        if (next != null &&
            _sameKind(next, block.kind) &&
            next.text == block.text) {
          id = next.id;
          links = next.links;
          checked = next.checked ?? false;
          used.add(id);
        } else if (next != null &&
            _sameKind(next, block.kind) &&
            next.text.isEmpty &&
            block.text.isNotEmpty) {
          _write('fill ${object.key}');
          await editOffline(
            objectId,
            db,
            config,
            blockId: next.id,
            setText: block.text,
            identityOverride: identity,
          );
          id = next.id;
          checked = next.checked ?? false;
          used.add(id);
        } else {
          final (target, position) = previousId != null
              ? (previousId, Block_Position.Bottom)
              : parentId != null
              ? (
                  parentId,
                  next == null
                      ? Block_Position.Inner
                      : Block_Position.InnerFirst,
                )
              : (
                  'header',
                  next == null
                      ? Block_Position.Inner
                      : Block_Position.InnerFirst,
                );
          _write('block ${object.key}');
          id = (await insertBlockOffline(
            objectId,
            db,
            config,
            text: block.text,
            kind: block.kind,
            targetId: target,
            position: position,
            checked: block.checked,
            identityOverride: identity,
          )).blockId;
        }
        placed.add((block, id, links, checked));
        previousId = id;
        if (block.children.isNotEmpty) {
          await place(block.children, parentId: id);
        }
      }
    }

    await place(object.blocks);

    for (final (block, id, links, checked) in placed) {
      if (block.kind == NewBlockKind.checkbox && checked != block.checked) {
        _write('check ${object.key}');
        await editOffline(
          objectId,
          db,
          config,
          blockId: id,
          setChecked: block.checked,
          identityOverride: identity,
        );
      }
      for (final link in block.links) {
        final start = block.text.indexOf(link.text);
        if (start < 0) {
          throw StateError('Link text "${link.text}" is not in its block');
        }
        final end = start + link.text.length;
        final targetId = link.objectKey == null
            ? null
            : _objectIds[link.objectKey];
        final present = links.any(
          (l) =>
              l.start == start &&
              l.end == end &&
              (link.url != null ? l.url == link.url : l.objectId == targetId),
        );
        if (present) continue;
        if (link.objectKey != null && targetId == null) {
          // The target comes later in the spec; the second pass links it.
          continue;
        }
        _write('link ${object.key}');
        await setBlockLinkOffline(
          objectId,
          db,
          config,
          blockId: id,
          start: start,
          end: end,
          url: link.url,
          linkObjectId: targetId,
          identityOverride: identity,
        );
      }
    }
  }

  Future<void> _ensureValues(DemoObject object) async {
    final id = _objectIds[object.key]!;
    // Links to objects created after this one.
    if (object.blocks.any((b) => _hasLinks(b))) {
      await _ensureBlocks(object, id);
    }
    if (object.values.isEmpty) return;
    final current = await replayObjectRelations(
      db,
      config,
      id,
      identityOverride: identity,
    );
    final byKey = <String, ReplayedRelationView>{
      for (final view in current?.relations ?? const <ReplayedRelationView>[])
        view.key: view,
    };
    for (final value in object.values) {
      final key = _relationKeys[value.relation]!;
      final view = byKey[key];
      switch (value.kind) {
        case DemoValueKind.text:
          if (view?.stringValue == value.text) continue;
          _write('value ${object.key} $key');
          await editRelationOffline(
            id,
            db,
            config,
            relationKey: key,
            stringValue: value.text,
            identityOverride: identity,
          );
        case DemoValueKind.status:
          final optionId = _optionIds['$key/${value.text}']!;
          if (view?.statusOptionId == optionId) continue;
          _write('value ${object.key} $key');
          await editRelationOffline(
            id,
            db,
            config,
            relationKey: key,
            status: optionId,
            identityOverride: identity,
          );
        case DemoValueKind.tags:
          final optionIds = <String>[
            for (final name in value.values) _optionIds['$key/$name']!,
          ];
          final present = <String>[
            for (final option
                in view?.tagOptions ?? const <ReplayedTagOption>[])
              option.optionId,
          ];
          if (present.join(',') == optionIds.join(',')) continue;
          _write('value ${object.key} $key');
          await editRelationOffline(
            id,
            db,
            config,
            relationKey: key,
            stringListValue: optionIds,
            identityOverride: identity,
          );
        case DemoValueKind.date:
          final seconds =
              DateTime.parse(
                '${value.text}T00:00:00Z',
              ).millisecondsSinceEpoch ~/
              1000;
          if (view?.dateValue == seconds) continue;
          _write('value ${object.key} $key');
          await editRelationOffline(
            id,
            db,
            config,
            relationKey: key,
            dateValue: '$seconds',
            identityOverride: identity,
          );
        case DemoValueKind.object:
          final targetId = _objectIds[value.text]!;
          if (view?.objectIdValue == targetId) continue;
          _write('value ${object.key} $key');
          await editRelationOffline(
            id,
            db,
            config,
            relationKey: key,
            objectIdValue: targetId,
            identityOverride: identity,
          );
      }
    }
  }

  bool _hasLinks(DemoBlock block) =>
      block.links.any((l) => l.objectKey != null) ||
      block.children.any(_hasLinks);

  Future<void> _ensureMembers(DemoObject object) async {
    if (object.members.isEmpty) return;
    final id = _objectIds[object.key]!;
    // Only this step adds members, so the list from the start of the run
    // is current for them.
    final collection = _metas.where((m) => m.id == id).firstOrNull;
    final present = collection?.collectionMemberIds ?? const <String>[];
    for (final key in object.members) {
      final memberId = _objectIds[key]!;
      if (present.contains(memberId)) continue;
      _write('member ${object.key} $key');
      await collectionAddOffline(
        id,
        db,
        config,
        memberId: memberId,
        identityOverride: identity,
      );
    }
  }
}
