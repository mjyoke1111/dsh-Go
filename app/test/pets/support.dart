// Shared setup for the pet tests: synthetic in-memory pack fixtures (no bundled
// mascot art required on disk), sheets decoded ahead, and a chat-bottom harness:
// a page with a list stand-in, the run strip, the composer and the pet stage
// over them, as on the chat page.

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;
import 'package:dsh_app/pets/pet_mood.dart';
import 'package:dsh_app/pets/pet_pack.dart';
import 'package:dsh_app/pets/pet_prefs.dart';
import 'package:dsh_app/pets/pet_sheets.dart';
import 'package:dsh_app/pets/pet_signals.dart';
import 'package:dsh_app/pets/pet_state.dart';
import 'package:dsh_app/state/hosts_state.dart';
import 'package:dsh_app/ui/chat/composer.dart';
import 'package:dsh_app/ui/chat/run_info.dart';
import 'package:dsh_app/ui/chat/widgets/activity_strip.dart';
import 'package:dsh_app/ui/chat/widgets/attachments.dart';
import 'package:dsh_app/ui/pets/pet_perch.dart';
import 'package:dsh_app/ui/pets/pet_stage.dart';
import 'package:dsh_app/ui/theme/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

export '../chat/support/harness.dart' show testApp, usePhoneView, testTheme;

Map<String, Object?> _animJson(
  String name, {
  required int x,
  required int y,
  required int w,
  required int h,
  required int scale,
  int cols = 4,
  int count = 4,
  int ms = 400,
  bool loop = true,
}) {
  final step = ms ~/ count;
  return {
    'sheet': '$name.png',
    'frameW': w * scale,
    'frameH': h * scale,
    'cols': cols,
    'box': {'x': x, 'y': y, 'w': w, 'h': h},
    'loop': loop,
    'ms': step * count,
    'frames': [
      for (var i = 0; i < count; i++) {'i': i, 'ms': step},
    ],
  };
}

/// Synthetic in-memory manifest matching the runtime pet-pack schema for test
/// pack [id] (`deepy-whale`, `whale-girl`, or `pink-fish`).
Map<String, Object?> diskPackJson(String id) => switch (id) {
  'deepy-whale' => {
    'schema': 1,
    'id': 'deepy-whale',
    'name': 'Deepy 小鲸鱼',
    'author': 'DSH-TUI',
    'license': 'Synthetic test fixture',
    'pixelArt': true,
    'scale': 5,
    'canvas': {'w': 52, 'h': 52},
    'anchor': {'x': 28, 'baseline': 48},
    'contentBox': {'x': 12, 'y': 26, 'w': 36, 'h': 22},
    'hitBoxes': {
      'default': {'x': 12, 'y': 26, 'w': 33, 'h': 22},
      'wide': {'x': 8, 'y': 18, 'w': 44, 'h': 31},
      'sleeping': {'x': 7, 'y': 23, 'w': 39, 'h': 25},
      'byAnim': {
        'typing': {'x': 0, 'y': 26, 'w': 52, 'h': 23},
        'conducting': {'x': 3, 'y': 27, 'w': 39, 'h': 22},
        'react-drag': {'x': 12, 'y': 6, 'w': 37, 'h': 26},
      },
      'wideAnims': [
        'idle-spout',
        'building',
        'music',
        'error',
        'happy',
        'notification',
        'carrying',
        'waking',
        'roam-hop',
        'react-double',
      ],
      'sleepingAnims': ['sleeping'],
    },
    'animations': {
      'idle': _animJson('idle', x: 12, y: 26, w: 36, h: 24, scale: 5, ms: 2400),
      'idle-look': _animJson('idle-look', x: 11, y: 11, w: 37, h: 39, scale: 5, ms: 3400),
      'idle-spout': _animJson('idle-spout', x: 8, y: 17, w: 39, h: 33, scale: 5, ms: 3200),
      'thinking': _animJson('thinking', x: 0, y: 6, w: 47, h: 44, scale: 5, ms: 2400),
      'typing': _animJson('typing', x: 0, y: 17, w: 52, h: 33, scale: 5, ms: 2400),
      'building': _animJson('building', x: 2, y: 0, w: 50, h: 50, scale: 5, ms: 2400),
      'music': _animJson('music', x: 2, y: 10, w: 48, h: 40, scale: 5, ms: 1600),
      'conducting': _animJson('conducting', x: 1, y: 0, w: 51, h: 50, scale: 5, ms: 2400),
      'error': _animJson('error', x: 4, y: 17, w: 45, h: 33, scale: 5, ms: 2400),
      'happy': _animJson('happy', x: 0, y: 5, w: 52, h: 45, scale: 5, ms: 2600),
      'notification': _animJson('notification', x: 3, y: 7, w: 47, h: 43, scale: 5, ms: 1600),
      'compacting': _animJson('compacting', x: 2, y: 14, w: 46, h: 36, scale: 5, ms: 2800),
      'carrying': _animJson('carrying', x: 9, y: 18, w: 40, h: 32, scale: 5, ms: 1600),
      'sleeping': _animJson('sleeping', x: 2, y: 2, w: 44, h: 48, scale: 5, ms: 3200),
      'waking': _animJson('waking', x: 8, y: 4, w: 44, h: 46, scale: 5, ms: 1500, loop: false),
      'roam-hop': _animJson('roam-hop', x: 10, y: 20, w: 37, h: 30, scale: 5, ms: 1200),
      'react-left': _animJson('react-left', x: 1, y: 16, w: 50, h: 34, scale: 5, ms: 2000, loop: false),
      'react-right': _animJson('react-right', x: 8, y: 16, w: 44, h: 34, scale: 5, ms: 2000, loop: false),
      'react-double': _animJson('react-double', x: 9, y: 17, w: 43, h: 33, scale: 5, ms: 2400, loop: false),
      'react-drag': _animJson('react-drag', x: 10, y: 4, w: 41, h: 46, scale: 5, ms: 1200),
    },
    'idlePool': {
      'everyMs': {'mean': 120000, 'min': 45000, 'max': 300000},
      'anims': [
        {'anim': 'idle-look', 'ms': 6800, 'weight': 1},
        {'anim': 'idle-spout', 'ms': 6400, 'weight': 1},
      ],
    },
    'states': {
      'idle': ['idle'],
      'thinking': ['thinking'],
      'working': ['typing'],
      'juggling': ['music'],
      'error': ['error'],
      'attention': ['happy'],
      'notification': ['notification'],
      'sweeping': ['compacting'],
      'carrying': ['carrying'],
      'sleeping': ['sleeping'],
      'waking': ['waking'],
      'roam': ['roam-hop'],
    },
    'bonus': <String, Object?>{},
    'tiers': {
      'working': [
        {'min': 3, 'anim': 'building'},
        {'min': 2, 'anim': 'music'},
        {'min': 1, 'anim': 'typing'},
      ],
      'juggling': [
        {'min': 2, 'anim': 'conducting'},
        {'min': 1, 'anim': 'music'},
      ],
    },
    'timings': {
      'minDisplay': {
        'attention': 5200,
        'error': 4800,
        'sweeping': 5600,
        'notification': 3200,
        'carrying': 3200,
        'working': 1000,
        'thinking': 1000,
      },
      'autoReturn': {'attention': 5200, 'error': 4800, 'sweeping': 300000, 'carrying': 3200},
      'wakeMs': 1500,
    },
    'reactions': {
      'tapLeft': 'react-left',
      'tapRight': 'react-right',
      'tickle': 'react-double',
      'drag': 'react-drag',
    },
    'roam': {'anim': 'roam-hop', 'faces': 'left'},
    'sleep': {'afterMs': 60000},
  },
  'whale-girl' => {
    'schema': 1,
    'id': 'whale-girl',
    'name': '鲸娘',
    'author': 'DSH-TUI',
    'license': 'Synthetic test fixture',
    'pixelArt': true,
    'scale': 1,
    'canvas': {'w': 69, 'h': 66},
    'anchor': {'x': 35.5, 'baseline': 60},
    'contentBox': {'x': 12, 'y': 12, 'w': 52, 'h': 49},
    'hitBoxes': {
      'default': {'x': 13, 'y': 12, 'w': 50, 'h': 48},
      'wide': {'x': 10, 'y': 12, 'w': 53, 'h': 48},
      'sleeping': {'x': 12, 'y': 12, 'w': 51, 'h': 49},
      'byAnim': {
        'swim': {'x': 2, 'y': 12, 'w': 66, 'h': 54},
      },
      'wideAnims': ['typing'],
      'sleepingAnims': ['sleeping'],
    },
    'animations': {
      'idle': _animJson('idle', x: 12, y: 12, w: 52, h: 49, scale: 1, ms: 2000),
      'idle-look': _animJson('idle-look', x: 13, y: 10, w: 51, h: 51, scale: 1, ms: 2000),
      'idle-spout': _animJson('idle-spout', x: 12, y: 4, w: 52, h: 57, scale: 1, ms: 2000),
      'thinking': _animJson('thinking', x: 12, y: 1, w: 55, h: 60, scale: 1, ms: 2000),
      'typing': _animJson('typing', x: 10, y: 4, w: 53, h: 57, scale: 1, ms: 2000),
      'building': _animJson('building', x: 0, y: 2, w: 63, h: 59, scale: 1, ms: 2000),
      'music': _animJson('music', x: 8, y: 11, w: 55, h: 50, scale: 1, ms: 1200),
      'conducting': _animJson('conducting', x: 0, y: 1, w: 68, h: 60, scale: 1, ms: 1800),
      'error': _animJson('error', x: 7, y: 3, w: 57, h: 57, scale: 1, ms: 1480),
      'happy': _animJson('happy', x: 5, y: 6, w: 59, h: 55, scale: 1, ms: 1520),
      'smile-hearts': _animJson('smile-hearts', x: 7, y: 11, w: 57, h: 50, scale: 1, ms: 1600),
      'thumbs-up': _animJson('thumbs-up', x: 9, y: 11, w: 55, h: 50, scale: 1, ms: 1960),
      'notification': _animJson('notification', x: 12, y: 8, w: 52, h: 52, scale: 1, ms: 880),
      'compacting': _animJson('compacting', x: 1, y: 2, w: 66, h: 59, scale: 1, ms: 1720),
      'carrying': _animJson('carrying', x: 0, y: 12, w: 64, h: 49, scale: 1, ms: 1120),
      'sleeping': _animJson('sleeping', x: 12, y: 4, w: 51, h: 57, scale: 1, ms: 1960),
      'waking': _animJson('waking', x: 9, y: 11, w: 55, h: 50, scale: 1, ms: 1880, loop: false),
      'swim': _animJson('swim', x: 2, y: 11, w: 66, h: 55, scale: 1, ms: 1200),
      'poke-left': _animJson('poke-left', x: 12, y: 8, w: 51, h: 52, scale: 1, ms: 2120, loop: false),
      'poke-right': _animJson('poke-right', x: 12, y: 8, w: 51, h: 52, scale: 1, ms: 2120, loop: false),
      'tickle': _animJson('tickle', x: 2, y: 4, w: 62, h: 57, scale: 1, ms: 1680, loop: false),
      'drag': _animJson('drag', x: 5, y: 10, w: 59, h: 51, scale: 1, ms: 900),
    },
    'idlePool': {
      'everyMs': {'mean': 120000, 'min': 45000, 'max': 300000},
      'anims': [
        {'anim': 'idle-look', 'ms': 6580, 'weight': 1},
        {'anim': 'idle-spout', 'ms': 4940, 'weight': 1},
      ],
    },
    'states': {
      'idle': ['idle'],
      'thinking': ['thinking'],
      'working': ['typing'],
      'juggling': ['music'],
      'error': ['error'],
      'attention': ['happy'],
      'notification': ['notification'],
      'sweeping': ['compacting'],
      'carrying': ['carrying'],
      'sleeping': ['sleeping'],
      'waking': ['waking'],
      'roam': ['swim'],
    },
    'bonus': {
      'attention': {
        'anims': ['smile-hearts', 'thumbs-up'],
        'chance': 0.2,
      },
    },
    'tiers': {
      'working': [
        {'min': 3, 'anim': 'building'},
        {'min': 2, 'anim': 'music'},
        {'min': 1, 'anim': 'typing'},
      ],
      'juggling': [
        {'min': 2, 'anim': 'conducting'},
        {'min': 1, 'anim': 'music'},
      ],
    },
    'timings': {
      'minDisplay': {
        'attention': 3040,
        'error': 1480,
        'sweeping': 1740,
        'notification': 2640,
        'carrying': 2240,
        'working': 1000,
        'thinking': 1000,
      },
      'autoReturn': {'attention': 3040, 'error': 1480, 'sweeping': 300000, 'carrying': 2240},
      'wakeMs': 1880,
    },
    'reactions': {'tapLeft': 'poke-left', 'tapRight': 'poke-right', 'tickle': 'tickle', 'drag': 'drag'},
    'roam': {'anim': 'swim', 'faces': 'front'},
    'sleep': {'afterMs': 60000},
  },
  'pink-fish' => {
    'schema': 1,
    'id': 'pink-fish',
    'name': '小粉鱼',
    'author': 'DSH Feather Test',
    'license': 'Synthetic test fixture',
    'pixelArt': false,
    'scale': 2,
    'canvas': {'w': 160, 'h': 160},
    'anchor': {'x': 86.5, 'baseline': 156.5},
    'contentBox': {'x': 9, 'y': 6, 'w': 143, 'h': 151},
    'hitBoxes': {
      'default': {'x': 9, 'y': 6, 'w': 143, 'h': 151},
      'wide': {'x': 4, 'y': 2, 'w': 153, 'h': 155},
      'sleeping': {'x': 4, 'y': 7, 'w': 154, 'h': 150},
      'byAnim': <String, Object?>{},
      'wideAnims': ['happy', 'swim', 'dangle'],
      'sleepingAnims': ['sleep'],
    },
    'animations': {
      'idle': _animJson('idle', x: 8, y: 5, w: 146, h: 153, scale: 2, ms: 2000),
      'think': _animJson('think', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 2000),
      'type': _animJson('type', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 1680),
      'conduct': _animJson('conduct', x: 2, y: 5, w: 150, h: 153, scale: 2, ms: 1900),
      'cry': _animJson('cry', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 1960),
      'happy': _animJson('happy', x: 8, y: 0, w: 144, h: 158, scale: 2, ms: 1500, loop: false),
      'wave': _animJson('wave', x: 8, y: 5, w: 147, h: 153, scale: 2, ms: 1660),
      'sweep': _animJson('sweep', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 2080),
      'carry': _animJson('carry', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 1880),
      'sleep': _animJson('sleep', x: 3, y: 6, w: 156, h: 152, scale: 2, ms: 2800),
      'stretch': _animJson('stretch', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 1760, loop: false),
      'swim': _animJson('swim', x: 1, y: 1, w: 156, h: 155, scale: 2, ms: 2080),
      'poke': _animJson('poke', x: 7, y: 5, w: 146, h: 153, scale: 2, ms: 800, loop: false),
      'tickle': _animJson('tickle', x: 8, y: 5, w: 145, h: 153, scale: 2, ms: 1500, loop: false),
      'annoyed': _animJson('annoyed', x: 8, y: 5, w: 144, h: 153, scale: 2, ms: 1400, loop: false),
      'dangle': _animJson('dangle', x: 6, y: 1, w: 150, h: 153, scale: 2, ms: 1920),
    },
    'states': {
      'idle': ['idle'],
      'thinking': ['think'],
      'working': ['type'],
      'juggling': ['conduct'],
      'error': ['cry'],
      'attention': ['happy'],
      'notification': ['wave'],
      'sweeping': ['sweep'],
      'carrying': ['carry'],
      'sleeping': ['sleep'],
      'waking': ['stretch'],
      'roam': ['swim'],
    },
    'reactions': {'tapLeft': 'poke', 'tapRight': 'poke', 'tickle': 'tickle', 'annoyed': 'annoyed', 'drag': 'dangle'},
    'roam': {'anim': 'swim', 'faces': 'front'},
    'sleep': {'afterMs': 60000},
  },
  _ => throw ArgumentError('Unknown test pet pack id: $id'),
};

/// A synthetic test pack matching the historical schema/dimensions of [id].
PetPack diskPack(String id) => PetPack.parse(diskPackJson(id));

final deepy = diskPack('deepy-whale');
final girl = diskPack('whale-girl');

final _sheetPngCache = <String, Uint8List>{};

/// Builds a valid intact RGBA PNG for [anim] with opaque pixel-art blocks in
/// cell 0 aligned to [scale] × [scale] sheet pixels (so pixel-art sharp-block
/// and nearest-neighbour tests pass with zero on-disk mascot sprites).
Uint8List syntheticSheetPng(PetAnimation anim, {int scale = 1}) {
  final cells = anim.frames.map((f) => f.i).reduce((a, b) => a > b ? a : b) + 1;
  final usedCols = cells < anim.cols ? cells : anim.cols;
  final rows = (cells + anim.cols - 1) ~/ anim.cols;
  final w = usedCols * anim.frameWidth;
  final h = rows * anim.frameHeight;
  final cacheKey = '${w}x${h}_${anim.frameWidth}x${anim.frameHeight}_$scale';
  return _sheetPngCache.putIfAbsent(cacheKey, () {
    List<int> chunk(String type, List<int> data) {
      final body = [...ascii.encode(type), ...data];
      final length = ByteData(4)..setUint32(0, data.length);
      final crc = ByteData(4)..setUint32(0, getCrc32(body));
      return [...length.buffer.asUint8List(), ...body, ...crc.buffer.asUint8List()];
    }

    final header = ByteData(13)
      ..setUint32(0, w)
      ..setUint32(4, h)
      ..setUint8(8, 8) // 8-bit depth
      ..setUint8(9, 6) // RGBA
      ..setUint8(12, 0);

    final stride = w * 4 + 1;
    final raw = Uint8List(h * stride);
    final mx = ((anim.frameWidth ~/ 8) ~/ scale) * scale;
    final my = ((anim.frameHeight ~/ 8) ~/ scale) * scale;
    final x0 = mx;
    final x1 = anim.frameWidth - mx;
    final y0 = my;
    final y1 = anim.frameHeight - my;
    final ix0 = ((anim.frameWidth ~/ 3) ~/ scale) * scale;
    final ix1 = anim.frameWidth - ix0;
    final iy0 = ((anim.frameHeight ~/ 3) ~/ scale) * scale;
    final iy1 = anim.frameHeight - iy0;

    for (var y = y0; y < y1; y++) {
      final rowStart = y * stride + 1;
      final innerY = y >= iy0 && y < iy1;
      for (var x = x0; x < x1; x++) {
        final p = rowStart + x * 4;
        if (innerY && x >= ix0 && x < ix1) {
          raw[p] = 0xFF;
          raw[p + 1] = 0xFF;
          raw[p + 2] = 0xFF;
          raw[p + 3] = 0xFF;
        } else {
          raw[p] = 0x4D;
          raw[p + 1] = 0x6B;
          raw[p + 2] = 0xFE;
          raw[p + 3] = 0xFF;
        }
      }
    }

    return Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      ...chunk('IHDR', header.buffer.asUint8List()),
      ...chunk('IDAT', ZLibCodec(level: 1).encode(raw)),
      ...chunk('IEND', const []),
    ]);
  });
}

class _SyntheticPetBundle extends CachingAssetBundle {
  @override
  Future<ByteData> load(String key) async {
    const prefix = 'assets/pets/';
    if (key.startsWith(prefix)) {
      final rest = key.substring(prefix.length);
      final slash = rest.indexOf('/');
      if (slash > 0) {
        final id = rest.substring(0, slash);
        final file = rest.substring(slash + 1);
        if (file == 'pack.json') {
          return ByteData.sublistView(Uint8List.fromList(utf8.encode(jsonEncode(diskPackJson(id)))));
        }
        final pack = diskPack(id);
        for (final anim in pack.animations.values) {
          if (anim.sheet == file) {
            return ByteData.sublistView(syntheticSheetPng(anim, scale: pack.scale));
          }
        }
      }
    }
    return rootBundle.load(key);
  }
}

/// Asset bundle that serves synthetic in-memory manifests & PNG sheets for
/// `assets/pets/*` without reading bundled mascots from disk.
final AssetBundle syntheticPetBundle = _SyntheticPetBundle();

/// Decodes [anims] of [pack] from synthetic in-memory PNG sheets.
Future<void> warmSheets(WidgetTester tester, PetPack pack, [Iterable<PetAnimation>? anims]) async {
  final all = anims ?? pack.animations.values;
  // Off for every other test (flutter_test_config.dart); the pet's own draw.
  PetSheets.enabled = true;
  PetSheets.instance.pin(pack, pack.animFor(PetStateName.idle));
  await tester.runAsync(() async {
    for (final anim in all) {
      final image = await PetSheets.instance.load(pack, anim, syntheticPetBundle);
      image.dispose();
    }
  });
}

/// A fixed clock the test moves by hand.
class TestClock {
  TestClock([DateTime? start]) : now = start ?? DateTime(2026, 10, 25, 15);

  DateTime now;

  DateTime call() => now;

  void advance(Duration d) => now = now.add(d);
}

/// Riverpod overrides that keep the pet off the network: [pack] already
/// loaded, fixed [signals], prefs with [size] / [position], the given clock.
List<Override> petOverrides({
  required PetPack pack,
  required TestClock clock,
  PetSignals? signals,
  PetSize size = PetSize.medium,
  double position = PetPrefs.defaultPosition,
  bool quiet = false,
}) => [
  petClockProvider.overrideWithValue(clock.call),
  petAssetBundleProvider.overrideWithValue(syntheticPetBundle),
  petPackProvider.overrideWith((ref, id) async => id == pack.id ? pack : diskPack(id)),
  petPrefsProvider.overrideWith(
    () => FixedPetPrefs(PetPrefs(packId: pack.id, size: size, position: position, quiet: quiet, loaded: true)),
  ),
  testSignalsProvider.overrideWith(() => TestSignals(signals ?? PetSignals(lastInteraction: clock.now))),
  // As the app's own signals do: the last touch on the page counts.
  petSignalsProvider.overrideWith((ref) {
    final s = ref.watch(testSignalsProvider);
    final touched = ref.watch(petInteractionProvider);
    return PetSignals(
      focus: s.focus,
      viewed: s.viewed,
      runs: s.runs,
      pending: s.pending,
      carrying: s.carrying,
      quiet: s.quiet,
      lastInteraction: touched.isAfter(s.lastInteraction) ? touched : s.lastInteraction,
    );
  }),
];

/// The pet's signals, set by hand.
class TestSignals extends Notifier<PetSignals> {
  TestSignals(this.initial);

  final PetSignals initial;

  @override
  PetSignals build() => initial;

  void set(PetSignals value) => state = value;
}

final testSignalsProvider = NotifierProvider<TestSignals, PetSignals>(
  () => TestSignals(PetSignals(lastInteraction: DateTime(2026))),
);

/// Prefs that start as given and keep changes in memory.
class FixedPetPrefs extends PetPrefsController {
  FixedPetPrefs(this.initial);

  final PetPrefs initial;

  @override
  PetPrefs build() => initial;

  @override
  Future<void> setPack(String id) async => state = state.copyWith(packId: id, clearHidden: true);

  @override
  Future<void> replacePack(String id) async => state = state.copyWith(packId: id, packExplicit: true);

  @override
  Future<void> setSize(PetSize v) async => state = state.copyWith(size: v);

  @override
  Future<void> setCustomHeight(double dp) async => state = state.copyWith(customHeight: dp);

  @override
  Future<void> setQuiet(bool v) async => state = state.copyWith(quiet: v);

  @override
  Future<void> setPosition(double v) async => state = state.copyWith(position: v.clamp(0.0, 1.0));

  @override
  Future<void> hideUntil(DateTime until) async => state = state.copyWith(hiddenUntil: until);

  @override
  Future<void> unhide() async => state = state.copyWith(clearHidden: true);
}

/// A running-strip activity for the harness.
final stripActivity = RunActivity(
  kind: ActivityKind.tool,
  title: '跑',
  detail: 'flutter test test/auth',
  detailIsCode: true,
  since: DateTime(2026, 10, 25, 14, 59, 50),
  turnStart: DateTime(2026, 10, 25, 14, 59, 13),
);

/// Which bars the harness shows (tests flip them through the container).
class HarnessConfig {
  const HarnessConfig({
    this.strip = false,
    this.dock = false,
    this.cover = false,
    this.avoid = false,
    this.aside = false,
  });

  /// A phone on its side typing: the bars fold toward the composer.
  final bool aside;
  final bool strip;
  final bool dock;
  final bool cover;
  final bool avoid;
}

class HarnessConfigController extends Notifier<HarnessConfig> {
  HarnessConfigController([this.initial = const HarnessConfig()]);

  final HarnessConfig initial;

  @override
  HarnessConfig build() => initial;

  void set(HarnessConfig value) => state = value;
}

final harnessConfigProvider = NotifierProvider<HarnessConfigController, HarnessConfig>(HarnessConfigController.new);

/// The bottom of the chat page as a test sees it: a list stand-in behind
/// (taking every tap that falls through), then the column above the
/// composer, inside a [PetStage].
class ChatBottomHarness extends ConsumerWidget {
  const ChatBottomHarness({super.key, this.onListTap, this.onComposerTap, this.composerController});

  final ValueChanged<Offset>? onListTap;
  final VoidCallback? onComposerTap;
  final TextEditingController? composerController;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(harnessConfigProvider);
    return Scaffold(
      backgroundColor: Colors.transparent,
      resizeToAvoidBottomInset: true,
      body: AppBackdrop(
        child: PetStage(
          aside: config.aside,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (d) => onListTap?.call(d.globalPosition),
                  child: const _ListStandIn(),
                ),
              ),
              if (config.avoid)
                const Positioned(
                  right: 12,
                  bottom: 96 + 12,
                  child: PetAvoid(child: SizedBox.square(key: ValueKey('jump'), dimension: 44)),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: SafeArea(
                  top: false,
                  minimum: const EdgeInsets.only(bottom: 8),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                    child: Center(
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: AppSpace.floatingWidth),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (config.dock)
                              const Padding(
                                padding: EdgeInsets.only(bottom: 6),
                                child: PetPerch(
                                  kind: PerchKind.dock,
                                  child: GlassSurface(
                                    key: ValueKey('dock'),
                                    tier: GlassTier.chrome,
                                    stadium: true,
                                    child: SizedBox(height: 36),
                                  ),
                                ),
                              ),
                            if (config.strip)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 6),
                                child: PetPerch(
                                  kind: PerchKind.strip,
                                  // As ActivityStripSlot does: the whale
                                  // steps aside while the pet stands here.
                                  child: Builder(
                                    builder: (context) => ValueListenableBuilder<PerchKind?>(
                                      valueListenable: PetPerchScope.maybeOf(context)!.occupied,
                                      builder: (context, occupied, _) => ActivityStrip(
                                        key: const ValueKey('strip'),
                                        activity: stripActivity,
                                        todoProgress: false,
                                        whale: occupied != PerchKind.strip,
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            PetCover(
                              active: config.cover,
                              child: GestureDetector(
                                behavior: HitTestBehavior.translucent,
                                onTap: onComposerTap,
                                child: Composer(
                                  controller: composerController ?? TextEditingController(),
                                  connected: true,
                                  running: false,
                                  onSend: () {},
                                  onStop: () {},
                                  leading: AttachButton(onPressed: () {}),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A few lines of conversation so goldens show the pet over real content.
class _ListStandIn extends StatelessWidget {
  const _ListStandIn();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('改好了。登录按钮在请求返回前会保持禁用，重复点击不会再发出第二次请求。', style: theme.textTheme.bodyLarge),
          const SizedBox(height: 12),
          Text('测试 12 项全部通过。', style: theme.textTheme.bodyLarge),
        ],
      ),
    );
  }
}

/// The pet layer's state (foot, perch, hop).
PetLayerState petLayer(WidgetTester tester) => tester.state<PetLayerState>(find.byType(PetLayer));

/// The pet's canvas on screen.
Rect petCanvas(WidgetTester tester) => tester.getRect(find.byKey(const ValueKey('pet-body')));

/// Logical px per art px at [size] on the test view.
double petScaleOn(WidgetTester tester, PetPack pack, [PetSize size = PetSize.medium]) {
  final dpr = tester.view.devicePixelRatio;
  int k(PetSize s) => (s.bodyHeight * dpr / pack.contentBox.height).round().clamp(1, 1 << 20);
  final small = k(PetSize.small);
  final medium = [small + 1, k(PetSize.medium)].reduce((a, b) => a > b ? a : b);
  final large = [medium + 1, k(PetSize.large)].reduce((a, b) => a > b ? a : b);
  return switch (size) {
        PetSize.small => small,
        PetSize.medium => medium,
        PetSize.large || PetSize.custom => large,
      } /
      dpr;
}

/// A local conversation target.
PetTarget target(String id) => PetTarget(HostRef.local, id);
