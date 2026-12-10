import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cleanup policy with controlled exit acknowledgement and stream failures', () async {
    // Process.start has no IOOverrides seam. Compile the actual function bodies
    // with only the Process binding substituted; do not copy their algorithm.
    // This proves policy, not Windows' ability to kill an arbitrary process.
    final source = File('lib/windows_scheduler_adapter.dart')
        .readAsStringSync();
    final start = source.indexOf(
      'Future<Map<String, dynamic>> invokeSchedulerProcess(',
    );
    expect(start, greaterThan(0));
    final body = source
        .substring(start)
        .replaceAll(RegExp(r'\bProcess\b'), 'ControlledProcess');
    final fixture = Directory.systemTemp.createTempSync(
      'continuum-cleanup-policy-',
    );
    try {
      final script = File('${fixture.path}/policy.dart');
      script.writeAsStringSync(
        '''
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import '${File('lib/bridge.dart').absolute.uri}';
$body
'''
        r'''
class ControlledInput { Future<void> close() async {} }
class ControlledProcess {
  static bool acknowledge = true;
  static bool ioFailure = false;
  static int kills = 0;
  final completion = Completer<int>();
  final stdin = ControlledInput();
  Future<int> get exitCode => completion.future;
  Stream<List<int>> get stdout => ioFailure
      ? Stream.error(FileSystemException('controlled read failure'))
      : const Stream.empty();
  Stream<List<int>> get stderr => const Stream.empty();
  bool kill() {
    kills++;
    if (acknowledge) completion.complete(-1);
    return acknowledge;
  }
  static Future<ControlledProcess> start(String executable, List<String> args,
      {String? workingDirectory, Map<String,String>? environment}) async => ControlledProcess();
}
Future<void> main() async {
  for (final action in ['select', 'save']) {
    for (final io in [false, true]) {
      for (final ack in [true, false]) {
        ControlledProcess.acknowledge = ack;
        ControlledProcess.ioFailure = io;
        ControlledProcess.kills = 0;
        final watch = Stopwatch()..start();
        SchedulerException? caught;
        try {
          await invokeSchedulerProcess(action, executable:'fixture', arguments:[],
              workingDirectory:'.', responseTimeout: const Duration(milliseconds:20));
        } on SchedulerException catch (error) { caught = error; }
        final uncertain = !ack || action == 'save';
        if (caught == null || (caught is SchedulerOutcomeUncertain) != uncertain ||
            ControlledProcess.kills != 1 || watch.elapsedMilliseconds > 7500) {
          throw StateError('Incorrect outcome: $action io=$io ack=$ack / $caught');
        }
        if (!ack && (!caught.message.contains('exit could not be confirmed') || watch.elapsedMilliseconds < 4900)) {
          throw StateError('Acknowledgement deadline was not actually exercised');
        }
        if (ack && !caught.message.contains(io ? 'transport failed' : action == 'save' ? 'response limit' : 'timed out')) {
          throw StateError('Original failure semantics lost: $caught');
        }
        print('PASS $action io=$io ack=$ack uncertain=$uncertain');
      }
    }
  }
}
''',
      );
      final result = await Process.run(
        File.fromUri(
          File(Platform.resolvedExecutable).parent.uri.resolve(
            '../../../dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
          ),
        ).path,
        [script.path],
      );
      expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
      expect('PASS '.allMatches(result.stdout as String).length, 8);
    } finally {
      fixture.deleteSync(recursive: true);
    }
  }, timeout: const Timeout(Duration(seconds: 45)));
}
