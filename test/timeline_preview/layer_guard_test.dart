import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('work/lib sources stay inside the read-only boundary contract', () {
    // Only the module's own two source trees are scanned: the host project
    // legitimately contains Slider/Focus/etc. outside these directories.
    const List<String> moduleRoots = <String>[
      'lib/services/timeline_preview',
      'lib/ui/widgets/timeline_preview',
    ];
    final List<File> dartFiles = <File>[];
    for (final String root in moduleRoots) {
      final Directory dir = Directory(root);
      expect(dir.existsSync(), isTrue, reason: '$root must exist');
      dartFiles.addAll(
        dir
            .listSync(recursive: true)
            .whereType<File>()
            .where((File f) => f.path.endsWith('.dart')),
      );
    }
    dartFiles.sort((File a, File b) => a.path.compareTo(b.path));
    expect(dartFiles, isNotEmpty);

    const List<String> forbidden = <String>[
      'video_player',
      'package:fvp',
      '.seekTo(',
      'Slider(',
      'Focus(',
      'GestureDetector(',
      'Listener(',
      'imageCache',
      'source.dispose',
      'source!.dispose',
    ];
    final List<String> violations = <String>[];
    for (final File file in dartFiles) {
      final String source = file.readAsStringSync();
      for (final String token in forbidden) {
        if (source.contains(token)) {
          violations.add('${file.path}: contains "$token"');
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
    // The guard must actually cover the preview layer and its helpers.
    final List<String> paths = dartFiles
        .map((File f) => f.path.replaceAll('\\', '/'))
        .toList();
    expect(
      paths.any((String p) => p.endsWith('timeline_preview_layer.dart')),
      isTrue,
    );
  });

  test('preview layer files exist and stay within the declared boundary', () {
    const List<String> expected = <String>[
      'lib/ui/widgets/timeline_preview/timeline_preview.dart',
      'lib/ui/widgets/timeline_preview/timeline_preview_layer.dart',
      'lib/services/timeline_preview/timeline_preview_contract.dart',
      'test/timeline_preview/contract_test.dart',
    ];
    for (final String path in expected) {
      expect(File(path).existsSync(), isTrue, reason: '$path must exist');
    }
    // The barrel is the only import used by tests outside this package's
    // public entry; the layer implementation re-exports nothing else.
    final String barrel = File(
      'lib/ui/widgets/timeline_preview/timeline_preview.dart',
    ).readAsStringSync();
    expect(
      barrel,
      contains(
        "export 'timeline_preview_layer.dart' show TimelinePreviewLayer;",
      ),
    );
  });
}
