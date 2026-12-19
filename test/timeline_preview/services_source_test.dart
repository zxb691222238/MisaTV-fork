import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/ui/widgets/timeline_preview/timeline_preview.dart';

void main() {
  final Uint8List pngA = Uint8List.fromList(<int>[1, 1, 1]);
  final Uint8List pngB = Uint8List.fromList(<int>[2, 2, 2, 2]);
  final Uint8List pngC = Uint8List.fromList(<int>[3, 3, 3, 3, 3]);

  TimelineUnitLoader unitLoader({
    required String identity,
    Uint8List? bytes,
    void Function(Duration target, TimelineCancel cancel)? onLoad,
    List<String>? identities,
  }) {
    return _FakeUnitLoader(
      identity: identity,
      bytes: bytes ?? pngA,
      onLoad: onLoad,
      identities: identities,
    );
  }

  group('tileIdentitiesFor priority and deduplication', () {
    test(
      'unit providers in order, then exact once when any plain provider exists',
      () {
        final source = createTimelineSource(
          trickplay: unitLoader(identity: 'trickplay:3'),
          chapter: unitLoader(identity: 'chapter:0:0-10000000'),
          cached: (target, cancel) async => pngB,
          onDemand: (target, cancel) async => pngC,
        ) as TimelineIdentifiedSource;
        expect(source.tileIdentitiesFor(const Duration(seconds: 5)), <Object>[
          'trickplay:3',
          'chapter:0:0-10000000',
          'exact:5000000',
        ]);
        source.dispose();
      },
    );

    test('deduplicates repeated identities preserving first order', () {
      final source = createTimelineSource(
        trickplay: unitLoader(
          identity: 'trickplay:0',
          identities: <String>['same', 'trickplay:0', 'same'],
        ),
        chapter: unitLoader(
          identity: 'chapter:x',
          identities: <String>['trickplay:0', 'chapter:x'],
        ),
      ) as TimelineIdentifiedSource;
      expect(source.tileIdentitiesFor(const Duration(seconds: 1)), <Object>[
        'same',
        'trickplay:0',
        'chapter:x',
      ]);
      source.dispose();
    });

    test('no providers yields an empty list, never throws', () {
      final source = createTimelineSource() as TimelineIdentifiedSource;
      expect(source.tileIdentitiesFor(Duration.zero), isEmpty);
      expect(
        source.tileIdentitiesFor(const Duration(microseconds: -5)),
        isEmpty,
      );
      source.dispose();
    });

    test('plain-only providers expose exactly one exact identity', () {
      final source = createTimelineSource(
        trickplay: (target, cancel) async => pngA,
        cached: (target, cancel) async => pngB,
      ) as TimelineIdentifiedSource;
      expect(
        source.tileIdentitiesFor(const Duration(microseconds: 1234567)),
        <Object>['exact:1234567'],
      );
      source.dispose();
    });

    test(
      'throwing unit provider is contained and other providers still listed',
      () {
        final source = createTimelineSource(
          trickplay: _ThrowingIdentitiesLoader(),
          chapter: unitLoader(identity: 'chapter:1:0-5000000'),
        ) as TimelineIdentifiedSource;
        expect(source.tileIdentitiesFor(const Duration(seconds: 1)), <Object>[
          'chapter:1:0-5000000',
        ]);
        source.dispose();
      },
    );

    test('disposed source lists no candidates', () {
      final source = createTimelineSource(
        trickplay: unitLoader(identity: 'trickplay:0'),
      ) as TimelineIdentifiedSource;
      source.dispose();
      expect(source.tileIdentitiesFor(Duration.zero), isEmpty);
    });

    test('real chapter loader passed directly keeps unit identities', () {
      final chapter = createChapterLoader(<TimelineChapterImage>[
        TimelineChapterImage(
          start: const Duration(seconds: 10),
          end: const Duration(seconds: 20),
          bytes: pngA,
        ),
      ]);
      final source = createTimelineSource(
        chapter: chapter,
        cached: (target, cancel) async => pngB,
      ) as TimelineIdentifiedSource;
      expect(source.tileIdentitiesFor(const Duration(seconds: 12)), <Object>[
        'chapter:0:10000000-20000000',
        'exact:12000000',
      ]);
      expect(source.tileIdentitiesFor(const Duration(seconds: 2)), <Object>[
        'exact:2000000',
      ]);
      source.dispose();
    });

    test('a unit loader that was already upcast to a plain function is exact-only', () {
      // Dart function types are structural: assigning a callable object to a
      // TimelineLoader typedef creates a closure tear-off, erasing the unit
      // capability before the source can inspect it. Passing the object itself
      // keeps unit identities (see the test above); document the boundary.
      final TimelineUnitLoader chapter = createChapterLoader(
        <TimelineChapterImage>[
          TimelineChapterImage(
            start: Duration.zero,
            end: const Duration(seconds: 20),
            bytes: pngA,
          ),
        ],
      );
      final TimelineLoader asPlain = chapter.call;
      final source =
          createTimelineSource(chapter: asPlain) as TimelineIdentifiedSource;
      expect(source.tileIdentitiesFor(const Duration(seconds: 2)), <Object>[
        'exact:2000000',
      ]);
      source.dispose();
    });
  });

  group('provider priority and short-circuiting', () {
    test('trickplay hit skips chapter, cached and onDemand', () async {
      final calls = <String>[];
      final trickplay = unitLoader(
        identity: 'trickplay:1',
        bytes: pngA,
        onLoad: (t, c) => calls.add('trickplay'),
      );
      final source = createTimelineSource(
        trickplay: trickplay,
        chapter: (target, cancel) async {
          calls.add('chapter');
          return pngB;
        },
        cached: (target, cancel) async {
          calls.add('cached');
          return pngB;
        },
        onDemand: (target, cancel) async {
          calls.add('onDemand');
          return pngC;
        },
      );
      final result = await source.load(
        const Duration(seconds: 8),
        TimelineCancelToken(),
      );
      expect(result, same(pngA));
      expect(calls, <String>['trickplay']);
      source.dispose();
    });

    test('chapter hit skips cached and onDemand', () async {
      final calls = <String>[];
      final source = createTimelineSource(
        trickplay: (target, cancel) async {
          calls.add('trickplay');
          return null;
        },
        chapter: unitLoader(
          identity: 'chapter:0:0-10000000',
          bytes: pngB,
          onLoad: (t, c) => calls.add('chapter'),
        ),
        cached: (target, cancel) async {
          calls.add('cached');
          return pngC;
        },
        onDemand: (target, cancel) async {
          calls.add('onDemand');
          return pngC;
        },
      );
      final identified = source as TimelineIdentifiedSource;
      final result = await identified.loadIdentified(
        const Duration(seconds: 4),
        TimelineCancelToken(),
      );
      expect(result!.bytes, same(pngB));
      expect(result.identity, 'chapter:0:0-10000000');
      expect(calls, <String>['trickplay', 'chapter']);
      source.dispose();
    });

    test(
      'cached hit skips onDemand and is reported as exact identity',
      () async {
        final calls = <String>[];
        final source = createTimelineSource(
          cached: (target, cancel) async {
            calls.add('cached');
            return pngB;
          },
          onDemand: (target, cancel) async {
            calls.add('onDemand');
            return pngC;
          },
        );
        final identified = source as TimelineIdentifiedSource;
        final result = await identified.loadIdentified(
          const Duration(milliseconds: 1500),
          TimelineCancelToken(),
        );
        expect(result!.bytes, same(pngB));
        expect(result.identity, 'exact:1500000');
        expect(calls, <String>['cached']);
        source.dispose();
      },
    );

    test('cached null falls through to onDemand', () async {
      final calls = <String>[];
      final source = createTimelineSource(
        cached: (target, cancel) async {
          calls.add('cached');
          return null;
        },
        onDemand: (target, cancel) async {
          calls.add('onDemand');
          return pngC;
        },
      );
      final result = await source.load(
        const Duration(seconds: 3),
        TimelineCancelToken(),
      );
      expect(result, same(pngC));
      expect(calls, <String>['cached', 'onDemand']);
      source.dispose();
    });

    test(
      'chapter missing, null, empty or throwing continues down the chain',
      () async {
        for (final String mode in <String>['null', 'empty', 'throw']) {
          final calls = <String>[];
          final source = createTimelineSource(
            chapter: (target, cancel) async {
              calls.add('chapter');
              if (mode == 'throw') throw StateError('chapter exploded');
              if (mode == 'empty') return Uint8List(0);
              return null;
            },
            cached: (target, cancel) async {
              calls.add('cached');
              return pngB;
            },
            onDemand: (target, cancel) async {
              calls.add('onDemand');
              return pngC;
            },
          );
          final result = await source.load(
            const Duration(seconds: 3),
            TimelineCancelToken(),
          );
          expect(result, same(pngB), reason: mode);
          expect(calls, <String>['chapter', 'cached'], reason: mode);
          source.dispose();
        }
      },
    );

    test(
      'unit loader returning null, empty bytes or throwing continues',
      () async {
        for (final String mode in <String>['null', 'empty', 'throw']) {
          final calls = <String>[];
          final chapter = _FakeUnitLoader(
            identity: 'chapter:0',
            bytes: Uint8List(0),
            onLoad: (t, c) => calls.add('chapter'),
            mode: mode,
          );
          final source = createTimelineSource(
            chapter: chapter,
            cached: (target, cancel) async {
              calls.add('cached');
              return pngB;
            },
          );
          final identified = source as TimelineIdentifiedSource;
          final result = await identified.loadIdentified(
            const Duration(seconds: 3),
            TimelineCancelToken(),
          );
          expect(result, isNotNull, reason: mode);
          expect(result!.identity, 'exact:3000000', reason: mode);
          expect(result.bytes, same(pngB), reason: mode);
          expect(calls, <String>['chapter', 'cached'], reason: mode);
          source.dispose();
        }
      },
    );

    test('trickplay loader returning wrong identity is still passed through as returned', () async {
      // The composite reports what the unit loader returned; validating the
      // identity against candidates is the layer/source caller's concern.
      final weird = _FakeUnitLoader(
        identity: 'trickplay:9',
        bytes: pngA,
        candidates: <String>['trickplay:1'],
      );
      final source =
          createTimelineSource(trickplay: weird) as TimelineIdentifiedSource;
      expect(source.tileIdentitiesFor(const Duration(seconds: 1)), <Object>[
        'trickplay:1',
      ]);
      final result = await source.loadIdentified(
        const Duration(seconds: 1),
        TimelineCancelToken(),
      );
      expect(result!.identity, 'trickplay:9');
      source.dispose();
    });

    test('all providers failing returns null without throwing', () async {
      final source = createTimelineSource(
        trickplay: (target, cancel) async => throw StateError('a'),
        chapter: (target, cancel) async => null,
        cached: (target, cancel) async => Uint8List(0),
        onDemand: (target, cancel) async => throw StateError('b'),
      );
      expect(
        await source.load(const Duration(seconds: 1), TimelineCancelToken()),
        isNull,
      );
      expect(
        await (source as TimelineIdentifiedSource).loadIdentified(
          const Duration(seconds: 1),
          TimelineCancelToken(),
        ),
        isNull,
      );
      source.dispose();
    });

    test(
      'exactly one call per provider per load and no caching inside the source',
      () async {
        final counts = <String, int>{
          'trickplay': 0,
          'chapter': 0,
          'cached': 0,
          'onDemand': 0,
        };
        final source = createTimelineSource(
          trickplay: (target, cancel) async {
            counts['trickplay'] = counts['trickplay']! + 1;
            return null;
          },
          chapter: (target, cancel) async {
            counts['chapter'] = counts['chapter']! + 1;
            return null;
          },
          cached: (target, cancel) async {
            counts['cached'] = counts['cached']! + 1;
            return null;
          },
          onDemand: (target, cancel) async {
            counts['onDemand'] = counts['onDemand']! + 1;
            return pngC;
          },
        );
        for (int i = 0; i < 3; i++) {
          final result = await source.load(
            const Duration(seconds: 2),
            TimelineCancelToken(),
          );
          expect(result, same(pngC));
        }
        expect(counts, <String, int>{
          'trickplay': 3,
          'chapter': 3,
          'cached': 3,
          'onDemand': 3,
        });
        source.dispose();
      },
    );
  });

  group('cancellation, timeout and disposal', () {
    test('pre-cancelled token starts no provider', () async {
      var calls = 0;
      final source = createTimelineSource(
        trickplay: (target, cancel) async {
          calls++;
          return pngA;
        },
        cached: (target, cancel) async {
          calls++;
          return pngB;
        },
      );
      final token = TimelineCancelToken()..cancel();
      expect(await source.load(const Duration(seconds: 1), token), isNull);
      expect(
        await (source as TimelineIdentifiedSource).loadIdentified(
          const Duration(seconds: 1),
          token,
        ),
        isNull,
      );
      expect(calls, 0);
      source.dispose();
    });

    test('cancel while a provider is pending stops the chain and flips the child token', () async {
      final calls = <String>[];
      final childTokens = <TimelineCancel>[];
      final gate = Completer<Uint8List?>();
      final source = createTimelineSource(
        trickplay: (target, cancel) async {
          calls.add('trickplay');
          childTokens.add(cancel);
          return gate.future;
        },
        chapter: (target, cancel) async {
          calls.add('chapter');
          return pngB;
        },
        cached: (target, cancel) async {
          calls.add('cached');
          return pngC;
        },
      );
      final token = TimelineCancelToken();
      final pending = source.load(const Duration(seconds: 5), token);
      await Future<void>.delayed(Duration.zero);
      expect(calls, <String>['trickplay']);
      expect(childTokens.single.cancelled, isFalse);
      token.cancel();
      expect(childTokens.single.cancelled, isTrue);
      final result = await pending;
      expect(result, isNull);
      expect(calls, <String>['trickplay']);
      // Completing the late provider does not restart the chain or leak.
      gate.complete(pngA);
      await Future<void>.delayed(Duration.zero);
      expect(calls, <String>['trickplay']);
      source.dispose();
    });

    test('cancelled provider returning bytes late still yields null', () async {
      final childTokens = <TimelineCancel>[];
      final gate = Completer<Uint8List?>();
      final source = createTimelineSource(
        cached: (target, cancel) {
          childTokens.add(cancel);
          return gate.future;
        },
        onDemand: (target, cancel) async => pngC,
      );
      final token = TimelineCancelToken();
      final pending = source.load(const Duration(seconds: 5), token);
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      gate.complete(pngB);
      expect(await pending, isNull);
      source.dispose();
    });

    test('a provider exceeding providerTimeout is cancelled and the next provider runs', () async {
      final calls = <String>[];
      TimelineCancel? slowChild;
      final slowGate = Completer<Uint8List?>();
      final source = createTimelineSource(
        trickplay: (target, cancel) {
          calls.add('trickplay');
          slowChild = cancel;
          return slowGate.future;
        },
        cached: (target, cancel) async {
          calls.add('cached');
          return pngB;
        },
        onDemand: (target, cancel) async {
          calls.add('onDemand');
          return pngC;
        },
      );
      final sw = Stopwatch()..start();
      final result = await source.load(
        const Duration(seconds: 5),
        TimelineCancelToken(),
      );
      sw.stop();
      expect(result, same(pngB));
      expect(calls, <String>['trickplay', 'cached']);
      expect(slowChild!.cancelled, isTrue);
      expect(
        sw.elapsedMilliseconds,
        greaterThanOrEqualTo(
          TimelineBudget.providerTimeout.inMilliseconds - 50,
        ),
      );
      expect(sw.elapsed, lessThan(const Duration(seconds: 4)));
      // Late completion after timeout is ignored.
      slowGate.complete(pngA);
      await Future<void>.delayed(Duration.zero);
      source.dispose();
    });

    test('timed-out unit loader is cancelled and falls back', () async {
      final calls = <String>[];
      TimelineCancel? child;
      final gate = Completer<TimelineLoadResult?>();
      final slowUnit = _GatedUnitLoader(
        identity: 'chapter:slow',
        gate: gate,
        onStart: (c) {
          calls.add('unit');
          child = c;
        },
      );
      final source = createTimelineSource(
        chapter: slowUnit,
        cached: (target, cancel) async {
          calls.add('cached');
          return pngB;
        },
      );
      final result = await (source as TimelineIdentifiedSource).loadIdentified(
        const Duration(seconds: 5),
        TimelineCancelToken(),
      );
      expect(result!.identity, 'exact:5000000');
      expect(result.bytes, same(pngB));
      expect(calls, <String>['unit', 'cached']);
      expect(child!.cancelled, isTrue);
      source.dispose();
    });

    test('dispose while pending makes the load settle null and skips remaining providers', () async {
      final calls = <String>[];
      final gate = Completer<Uint8List?>();
      TimelineCancel? child;
      final source = createTimelineSource(
        trickplay: (target, cancel) {
          calls.add('trickplay');
          child = cancel;
          return gate.future;
        },
        cached: (target, cancel) async {
          calls.add('cached');
          return pngB;
        },
      );
      final pending = source.load(
        const Duration(seconds: 5),
        TimelineCancelToken(),
      );
      await Future<void>.delayed(Duration.zero);
      source.dispose();
      source.dispose(); // idempotent
      gate.complete(pngA);
      expect(await pending, isNull);
      expect(calls, <String>['trickplay']);
      expect(child!.cancelled, isTrue);
      expect(
        await source.load(const Duration(seconds: 5), TimelineCancelToken()),
        isNull,
      );
      expect(
        await (source as TimelineIdentifiedSource).loadIdentified(
          const Duration(seconds: 5),
          TimelineCancelToken(),
        ),
        isNull,
      );
      expect(calls, <String>['trickplay']);
    });

    test('dispose after a completed load returns null afterwards', () async {
      var calls = 0;
      final source = createTimelineSource(
        cached: (target, cancel) async {
          calls++;
          return pngB;
        },
      );
      expect(
        await source.load(Duration.zero, TimelineCancelToken()),
        same(pngB),
      );
      source.dispose();
      expect(await source.load(Duration.zero, TimelineCancelToken()), isNull);
      expect(calls, 1);
    });
  });

  group('local VTT within the chain', () {
    test(
      'VTT candidates sit after chapter and before cached plain fallback',
      () async {
        final dir = Directory.systemTemp.createTempSync('misa_03cb_chain_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final video = '${dir.path}${Platform.pathSeparator}movie.mp4';
        File(video).writeAsBytesSync(<int>[0, 1]);
        File('${dir.path}${Platform.pathSeparator}movie.vtt').writeAsStringSync(
          'WEBVTT\n\n00:00.000 --> 00:00:10.000\nframe.png\n',
        );
        File('${dir.path}${Platform.pathSeparator}frame.png')
            .writeAsBytesSync(pngA);

        var cachedCalls = 0;
        var onDemandCalls = 0;
        final source = createTimelineSource(
          localVideoPath: video,
          cached: (target, cancel) async {
            cachedCalls++;
            return pngB;
          },
          onDemand: (target, cancel) async {
            onDemandCalls++;
            return pngC;
          },
        ) as TimelineIdentifiedSource;
        expect(source.tileIdentitiesFor(const Duration(seconds: 3)), <Object>[
          'vtt:0:0-10000000',
          'exact:3000000',
        ]);
        expect(source.tileIdentitiesFor(const Duration(seconds: 15)), <Object>[
          'exact:15000000',
        ]);
        source.dispose();
        expect(cachedCalls, 0);
        expect(onDemandCalls, 0);
      },
    );

    test(
      'local video without usable VTT still reaches cached and onDemand',
      () async {
        final dir = Directory.systemTemp.createTempSync(
          'misa_03cb_novtt_chain_',
        );
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final video = '${dir.path}${Platform.pathSeparator}movie.mp4';
        File(video).writeAsBytesSync(<int>[0, 1]);
        var cachedCalls = 0;
        var onDemandCalls = 0;
        final source = createTimelineSource(
          localVideoPath: video,
          cached: (target, cancel) async {
            cachedCalls++;
            return null;
          },
          onDemand: (target, cancel) async {
            onDemandCalls++;
            return pngC;
          },
        ) as TimelineIdentifiedSource;
        expect(source.tileIdentitiesFor(const Duration(seconds: 3)), <Object>[
          'exact:3000000',
        ]);
        expect(
          await source.load(const Duration(seconds: 3), TimelineCancelToken()),
          same(pngC),
        );
        expect(cachedCalls, 1);
        expect(onDemandCalls, 1);
        source.dispose();
      },
    );

    test(
      'local video alone with no VTT returns null and empty candidates',
      () async {
        final dir = Directory.systemTemp.createTempSync('misa_03cb_alone_');
        addTearDown(() {
          if (dir.existsSync()) dir.deleteSync(recursive: true);
        });
        final video = '${dir.path}${Platform.pathSeparator}movie.mp4';
        File(video).writeAsBytesSync(<int>[0, 1]);
        final source = createTimelineSource(
          localVideoPath: video,
        ) as TimelineIdentifiedSource;
        expect(source.tileIdentitiesFor(const Duration(seconds: 3)), isEmpty);
        expect(
          await source.load(const Duration(seconds: 3), TimelineCancelToken()),
          isNull,
        );
        source.dispose();
      },
    );
  });
}

class _FakeUnitLoader implements TimelineUnitLoader {
  _FakeUnitLoader({
    required this.identity,
    required this.bytes,
    this.onLoad,
    this.identities,
    this.candidates,
    this.mode = 'ok',
  });

  final String identity;
  final Uint8List bytes;
  final void Function(Duration target, TimelineCancel cancel)? onLoad;
  final List<String>? identities;
  final List<String>? candidates;

  /// ok | null | empty | throw
  final String mode;

  @override
  List<Object> tileIdentitiesFor(Duration target) => <Object>[
    ...(candidates ?? identities ?? <String>[identity]),
  ];

  @override
  Future<Uint8List?> call(Duration target, TimelineCancel cancel) async {
    final TimelineLoadResult? result = await loadIdentified(target, cancel);
    return result?.bytes;
  }

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async {
    onLoad?.call(target, cancel);
    if (mode == 'throw') throw StateError('fake unit loader failure');
    if (mode == 'null') return null;
    if (mode == 'empty') {
      return TimelineLoadResult(bytes: Uint8List(0), identity: identity);
    }
    return TimelineLoadResult(bytes: bytes, identity: identity);
  }
}

class _ThrowingIdentitiesLoader implements TimelineUnitLoader {
  @override
  List<Object> tileIdentitiesFor(Duration target) => throw StateError('boom');

  @override
  Future<Uint8List?> call(Duration target, TimelineCancel cancel) async => null;

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) async => null;
}

class _GatedUnitLoader implements TimelineUnitLoader {
  _GatedUnitLoader({required this.identity, required this.gate, this.onStart});

  final String identity;
  final Completer<TimelineLoadResult?> gate;
  final void Function(TimelineCancel cancel)? onStart;

  @override
  List<Object> tileIdentitiesFor(Duration target) => <Object>[identity];

  @override
  Future<Uint8List?> call(Duration target, TimelineCancel cancel) async {
    final TimelineLoadResult? result = await loadIdentified(target, cancel);
    return result?.bytes;
  }

  @override
  Future<TimelineLoadResult?> loadIdentified(
    Duration target,
    TimelineCancel cancel,
  ) {
    onStart?.call(cancel);
    return gate.future;
  }
}
