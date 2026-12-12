import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:kniephos/services/jar_spider/payload_shim_repair.dart';

void main() {
  late Directory temp;
  late File output;
  final synthesized = Uint8List.fromList([1, 2, 3]);
  final repaired = Uint8List.fromList([4, 5, 6]);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('payload-shim-repair-');
    output = File('${temp.path}/payload.shim4.jar');
  });

  tearDown(() => temp.delete(recursive: true));

  test('publishes valid repaired output', () async {
    await publishPayloadShim(
      output: output,
      bytes: synthesized,
      repair: (input, fixed) async {
        expect(await input.readAsBytes(), synthesized);
        await fixed.writeAsBytes(repaired);
        return true;
      },
      isValidRepair: (file) async => file.exists(),
    );

    expect(await output.readAsBytes(), repaired);
  });

  test('keeps synthesized output when no repair is needed', () async {
    await publishPayloadShim(
      output: output,
      bytes: synthesized,
      repair: (_, _) async => false,
      isValidRepair: (_) async => throw StateError('no output to validate'),
    );

    expect(await output.readAsBytes(), synthesized);
  });

  test('keeps synthesized output after timeout or startup failure', () async {
    for (final error in [
      TimeoutException('repair timed out'),
      const ProcessException('java', [], 'failed to start'),
    ]) {
      await publishPayloadShim(
        output: output,
        bytes: synthesized,
        repair: (_, fixed) async {
          await fixed.writeAsBytes(repaired);
          throw error;
        },
        isValidRepair: (_) async => true,
      );

      expect(await output.readAsBytes(), synthesized);
      expect(await temp.list().toList(), hasLength(1));
    }
  });

  test('keeps synthesized output when repair has no valid jar', () async {
    await publishPayloadShim(
      output: output,
      bytes: synthesized,
      repair: (_, _) async => true,
      isValidRepair: (file) async => file.exists(),
    );

    expect(await output.readAsBytes(), synthesized);
  });
}
