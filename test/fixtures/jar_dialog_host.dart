import 'dart:convert';
import 'dart:io';

Future<void> main(List<String> args) async {
  final scenario = args.single;
  final refreshed = scenario == 'refreshed';
  final scan = scenario == 'scan';
  stdout.writeln(
    jsonEncode({
      'ev': 'dialog',
      'id': scan ? 'qr' : 'settings',
      if (scan) 'title': 'Scan',
      if (scenario == 'list' || refreshed)
        'tree': {
          'type': 'Button',
          'id': refreshed ? 'new' : 'old',
          'text': refreshed ? 'Signed in' : 'Signed out',
        },
    }),
  );
  stdout.writeln(); // Empty action result after the first dialog event.
  if (scenario == 'list') {
    stdout.writeln('{"ev":"dialog","id":"qr","image":"png"}');
    stdout.writeln('{"ev":"dialogDismissed","id":"qr"}');
    stdout.writeln('{"ev":"dialog","id":"success","title":"Done"}');
    stdout.writeln('{"ev":"dialogDismissed","id":"success"}');
  }
  await stdout.flush();

  var cancelled = false;
  await for (final line
      in stdin.transform(utf8.decoder).transform(const LineSplitter())) {
    if (line == 'quit') return;
    final command = jsonDecode(line) as Map<String, dynamic>;
    if (scenario == 'playback' && command['cmd'] == 'playAgain') {
      stdout.writeln(
        jsonEncode({
          'ev': 'playResult',
          'id': command['id'],
          'ok': true,
          'data': command['args'].first,
        }),
      );
    }
    if (scan && command['cmd'] == 'click' && command['node'] == 'confirm') {
      stdout.writeln(
        '{"ev":"dialogTextChanged","nodes":["status"],"text":"Signed in"}',
      );
      stdout.writeln('{"ev":"dialogDismissed","id":"qr"}');
    }
    if (scenario == 'legacy' && command['dlg'] == 'settings') {
      // Observe cancel but only respond to the legacy dismiss command.
      if (command['cmd'] == 'cancel') cancelled = true;
      if (cancelled && command['cmd'] == 'dismiss') {
        stdout.writeln('{"ev":"dialogDismissed","id":"settings"}');
      }
    }
    await stdout.flush();
  }
}
