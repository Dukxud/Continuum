import 'dart:convert';
import 'dart:io';

import 'package:codex_resume_flutter/bridge.dart';
import 'package:codex_resume_flutter/scheduler_controller.dart';
import 'package:codex_resume_flutter/windows_scheduler_adapter.dart';
import 'package:flutter_test/flutter_test.dart';

const _sessionId = 'dddddddd-dddd-dddd-dddd-dddddddddddd';
const _verificationError = 'Selected CLI conversation could not be verified.';
const _unicodeResponse = '{"ok":true,"result":{"label":"élan 仓库"}}';
const _malformedStderrResponse = r'''
$errorStream = [Console]::OpenStandardError()
$errorStream.Write([byte[]]@(255, 254), 0, 2)
$errorStream.Flush()
$outputBytes = [Text.Encoding]::UTF8.GetBytes('{"ok":true,"result":{"label":"élan 仓库"}}')
$outputStream = [Console]::OpenStandardOutput()
$outputStream.Write($outputBytes, 0, $outputBytes.Length)
$outputStream.Flush()
''';

String? _findPowerShell() {
  final explicit = Platform.environment['CONTINUUM_TEST_PWSH'];
  if (explicit != null && File(explicit).existsSync()) return explicit;
  final name = Platform.isWindows ? 'pwsh.exe' : 'pwsh';
  final paths = (Platform.environment['PATH'] ?? '').split(
    Platform.isWindows ? ';' : ':',
  );
  if (Platform.isWindows) {
    paths.add(
      '${Platform.environment['ProgramFiles'] ?? r'C:\Program Files'}'
      r'\PowerShell\7',
    );
  }
  for (final path in paths) {
    final executable = File('$path${Platform.pathSeparator}$name');
    if (executable.existsSync()) return executable.path;
  }
  return null;
}

/// Selection crosses the same production process/JSON boundary as the Windows
/// host, with the actual dispatcher and backend. Only account quota is a fixture:
/// these tests neither query a user's account nor require Windows Task Scheduler.
class _ReadOnlyBridgeAdapter implements SchedulerAdapter {
  _ReadOnlyBridgeAdapter(this.powerShell, this.fixture);
  final String powerShell;
  final Directory fixture;

  @override
  Future<Map<String, dynamic>> call(
    String action, [
    Map<String, dynamic> payload = const {},
  ]) {
    if (action == 'usage') {
      return Future.value({
        'model': 'test-model',
        'models': [
          {
            'id': 'test-model',
            'efforts': ['medium'],
            'defaultEffort': 'medium',
          },
        ],
        'windows': [],
      });
    }
    return invokeSchedulerProcess(
      action,
      executable: powerShell,
      arguments: [
        '-NoLogo',
        '-NoProfile',
        '-NonInteractive',
        '-File',
        File('windows_bridge.ps1').absolute.path,
        '-Action',
        action,
        '-Payload',
        base64Encode(utf8.encode(jsonEncode(payload))),
      ],
      workingDirectory: Directory.current.absolute.path,
      environment: {
        'LOCALAPPDATA': '${fixture.path}/appdata',
        'CODEX_HOME': '${fixture.path}/codex',
      },
    );
  }
}

void main() {
  final powerShell = _findPowerShell();
  group(
    'real PowerShell process boundary',
    () {
      late Directory fixture;
      late _ReadOnlyBridgeAdapter adapter;

      setUp(() {
        fixture = Directory.systemTemp.createTempSync('continuum-transport-');
        Directory('${fixture.path}/appdata').createSync();
        Directory('${fixture.path}/codex/sessions').createSync(recursive: true);
        adapter = _ReadOnlyBridgeAdapter(powerShell!, fixture);
      });
      tearDown(() => fixture.deleteSync(recursive: true));

      SchedulerController selectedController() => SchedulerController(adapter)
        ..ready = true
        ..sessions = [
          {'Id': _sessionId},
        ]
        ..sessionId = _sessionId;

      List<String> scriptArguments(String script) {
        final file = File('${fixture.path}/response.ps1')
          ..writeAsStringSync(script);
        return ['-NoLogo', '-NoProfile', '-NonInteractive', '-File', file.path];
      }

      Map<String, String> fixtureEnvironment() => {
        'LOCALAPPDATA': '${fixture.path}/appdata',
        'CODEX_HOME': '${fixture.path}/codex',
      };

      Future<Map<String, dynamic>> runScript(
        String script, {
        String action = 'select',
        Duration? responseTimeout,
      }) {
        return invokeSchedulerProcess(
          action,
          executable: powerShell!,
          arguments: scriptArguments(script),
          workingDirectory: fixture.path,
          environment: fixtureEnvironment(),
          responseTimeout: responseTimeout,
        );
      }

      test(
        'the real dispatcher error survives a successful quota refresh',
        () async {
          final controller = selectedController();
          addTearDown(controller.dispose);

          await controller.selectSession(_sessionId);
          expect(controller.error, contains(_verificationError));
          await controller.readUsage();

          expect(controller.error, isNull);
          expect(controller.repositoryWarning, contains(_verificationError));
          expect(controller.repo, isEmpty);
        },
      );

      test(
        'a delayed real process failure cannot replace a manual selection',
        () async {
          final controller = selectedController();
          addTearDown(controller.dispose);

          final lookup = controller.selectSession(_sessionId);
          controller.edit(repository: r'C:\manual\checkout');
          await lookup;
          // Also drain any real isolated preference write the debounce began
          // on a busy host before removing the fixture directory.
          expect(await controller.flushPreferences(), isTrue);

          expect(controller.repo, r'C:\manual\checkout');
          expect(controller.repositoryWarning, isNull);
          expect(controller.error, isNull);
        },
      );

      test('real JSON bridge resolves local Git when App Server metadata is absent', () async {
        final repository = Directory('${fixture.path}/Horizon-élan')
          ..createSync();
        final initialized = await Process.run('git', [
          'init',
          '-q',
          repository.path,
        ]);
        expect(initialized.exitCode, 0, reason: initialized.stderr.toString());
        File(
          '${fixture.path}/codex/sessions/rollout-$_sessionId.jsonl',
        ).writeAsStringSync(
          '${jsonEncode({
            'type': 'session_meta',
            'payload': {'id': _sessionId, 'source': 'cli', 'cwd': repository.path},
          })}\n',
        );

        final result = await adapter.call('select', {'sessionId': _sessionId});
        final found = Map<String, dynamic>.from(result['found'] as Map);
        expect(
          // Windows TEMP may use an 8.3 alias while Git returns the long name.
          await FileSystemEntity.identical(
            found['Root'] as String,
            repository.path,
          ),
          isTrue,
        );
      });

      test('the response fixture emits exact UTF-8 stdout and malformed stderr bytes', () async {
        final result = await Process.run(
          powerShell!,
          scriptArguments(_malformedStderrResponse),
          workingDirectory: fixture.path,
          environment: fixtureEnvironment(),
          stdoutEncoding: null,
          stderrEncoding: null,
        );
        expect(result.exitCode, 0);
        expect(result.stdout, utf8.encode(_unicodeResponse));
        expect(result.stderr, [255, 254]);
      });

      test(
        'non-UTF8 stderr cannot discard an otherwise valid JSON response',
        () async {
          final result = await runScript(_malformedStderrResponse);
          expect(result['label'], 'élan 仓库');
        },
      );

      test(
        'the production bridge emits UTF-8 despite an inherited OEM encoding',
        () async {
          final settings = File(
            '${fixture.path}/appdata/CodexResumeScheduler/settings.json',
          );
          settings.parent.createSync(recursive: true);
          settings.writeAsStringSync(
            jsonEncode({
              'draft': {'message': 'élan 仓库'},
            }),
          );
          final bridge = File('windows_bridge.ps1').absolute.path
              .replaceAll("'", "''");
          final result = await runScript('''
if (\$IsWindows) { [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(437) }
function Get-ScheduledTask { param(\$TaskName) @() }
& '$bridge' -Action load
''', action: 'load');
          final saved = result['settings'] as Map;
          expect((saved['draft'] as Map)['message'], 'élan 仓库');
        },
      );

      test('a nonzero exit rejects even a valid success response', () async {
        await expectLater(
          runScript('$_malformedStderrResponse\nexit 7'),
          throwsA(
            isA<SchedulerException>().having(
              (error) => error.message,
              'exit status',
              contains('exit 7'),
            ),
          ),
        );
      });

      test(
        'a structured Unicode error survives malformed diagnostic bytes',
        () async {
          final script = _malformedStderrResponse.replaceFirst(
            _unicodeResponse,
            '{"ok":false,"error":"fixture élan 仓库"}',
          );
          for (final exit in [0, 9]) {
            await expectLater(
              runScript('$script\nexit $exit'),
              throwsA(
                isA<SchedulerException>().having(
                  (error) => error.message,
                  'bridge error',
                  'fixture élan 仓库',
                ),
              ),
            );
          }
        },
      );

      test(
        'the production bridge preserves Unicode in an error response',
        () async {
          final blocked = File('${fixture.path}/blocked-élan 仓库')
            ..writeAsStringSync('an isolated file, not a settings directory');
          final bridge = File('windows_bridge.ps1').absolute.path
              .replaceAll("'", "''");
          final payload = base64Encode(
            utf8.encode(
              jsonEncode({
                'draft': {'access': 'read-only'},
              }),
            ),
          );
          await expectLater(
            runScript('''
if (\$IsWindows) { [Console]::OutputEncoding = [Text.Encoding]::GetEncoding(437) }
\$env:LOCALAPPDATA = '${blocked.path.replaceAll("'", "''")}'
& '$bridge' -Action save -Payload '$payload'
''', action: 'save'),
            throwsA(
              isA<SchedulerException>().having(
                (error) => error.message,
                'Unicode filesystem error',
                contains('élan 仓库'),
              ),
            ),
          );
        },
      );

      for (final invalid in ['{', '[]', 'null']) {
        test('malformed JSON response $invalid is rejected', () async {
          await expectLater(
            runScript("[Console]::Out.Write('$invalid')"),
            throwsA(
              isA<SchedulerException>().having(
                (error) => error.message,
                'JSON validation',
                contains('JSON response'),
              ),
            ),
          );
        });
      }

      test(
        'missing stdout retains exit status despite malformed stderr',
        () async {
          await expectLater(
            runScript(r'''
$stream = [Console]::OpenStandardError()
$stream.Write([byte[]]@(255), 0, 1)
$stream.Flush()
exit 7
'''),
            throwsA(
              isA<SchedulerException>().having(
                (error) => error.message,
                'response',
                contains('No Scheduler select response (exit 7)'),
              ),
            ),
          );
        },
      );

      test(
        'process startup failures do not expose payload arguments',
        () async {
          await expectLater(
            invokeSchedulerProcess(
              'select',
              executable: '${fixture.path}/missing-pwsh',
              arguments: ['private-payload-marker'],
              workingDirectory: fixture.path,
            ),
            throwsA(
              isA<SchedulerException>()
                  .having(
                    (error) => error.message,
                    'startup',
                    contains('Unable to start'),
                  )
                  .having(
                    (error) => error.message,
                    'payload',
                    isNot(contains('private-payload-marker')),
                  ),
            ),
          );
        },
      );

      test(
        'a silent child is still bounded by its response deadline',
        () async {
          await expectLater(
            runScript(
              'Start-Sleep -Seconds 10',
              responseTimeout: const Duration(seconds: 1),
            ),
            throwsA(
              isA<SchedulerException>().having(
                (error) => error.message,
                'deadline',
                contains('timed out'),
              ),
            ),
          );
        },
      );

      test(
        'invalid stdout reports a transport error without echoing process data',
        () async {
          await expectLater(
            runScript(r'''
[Console]::Out.Write('private-payload-marker')
$outputStream = [Console]::OpenStandardOutput()
$outputStream.Write([byte[]]@(255), 0, 1)
$outputStream.Flush()
'''),
            throwsA(
              isA<SchedulerException>()
                  .having(
                    (error) => error.message,
                    'message',
                    contains('UTF-8'),
                  )
                  .having(
                    (error) => error.message,
                    'untrusted process output',
                    isNot(contains('private-payload-marker')),
                  ),
            ),
          );
        },
      );

      test(
        'a mutating request timeout retains its uncertain-outcome type',
        () async {
          await expectLater(
            runScript(
              'Start-Sleep -Seconds 10',
              action: 'save',
              responseTimeout: const Duration(seconds: 1),
            ),
            throwsA(isA<SchedulerOutcomeUncertain>()),
          );
        },
      );

      test('truncated multibyte stdout is rejected', () async {
        await expectLater(
          runScript(r'''
$stream = [Console]::OpenStandardOutput()
$stream.Write([byte[]]@(195), 0, 1)
$stream.Flush()
'''),
          throwsA(
            isA<SchedulerException>().having(
              (error) => error.message,
              'strict decoding',
              contains('Invalid UTF-8'),
            ),
          ),
        );
      });
    },
    skip: powerShell == null
        ? 'PowerShell 7 is required; set CONTINUUM_TEST_PWSH to its executable.'
        : false,
  );
}
