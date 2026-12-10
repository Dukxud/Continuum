# Testing

Continuum tests the desktop, Windows bridge, worker, protocol, and reusable modules separately. Standard tests use fixture data, fake task providers, and a mock App Server. The optional genuine-Codex probe uses a separately supplied native runtime. Neither route requests live Codex turns.

## Portable checks

From the repository root with Node.js 22 or later:

```powershell
npm ci --ignore-scripts
if ($LASTEXITCODE -ne 0) { throw 'Dependency installation failed.' }
npm test
if ($LASTEXITCODE -ne 0) { throw 'Node tests failed.' }
npm run check:docs
if ($LASTEXITCODE -ne 0) { throw 'Documentation links failed.' }
npm run format:check
if ($LASTEXITCODE -ne 0) { throw 'JavaScript formatting differs.' }
```

Both `.test.js` and `.test.mjs` files are included. The documentation checker parses tracked Markdown, validates case-sensitive local paths and heading anchors, and ignores external URLs and code examples. It does not establish the availability of external websites.

## Windows checks

Use PowerShell 7.4 or newer, Windows x64, Node.js, Git, and the [desktop build prerequisites](../docs/GETTING-STARTED.md#prerequisites). From a complete checkout:

```powershell
pwsh -NoProfile -STA -File .\src\desktop\Run-WindowsReview.ps1 -TestsOnly
if ($LASTEXITCODE -ne 0) { throw 'Desktop checks failed.' }
pwsh -NoProfile -STA -File .\scripts\Invoke-LocalAcceptance.ps1
if ($LASTEXITCODE -ne 0) { throw 'Backend/component acceptance failed.' }
```

The desktop script generates the runner, installs the icon, checks the real bridge, restores locked dependencies, and runs strict Dart analysis and Flutter tests. Widget tests treat missed hit targets as failures.

The acceptance harness discovers tracked PowerShell, JavaScript, and ES-module test files. Each test process gets separate `LOCALAPPDATA` and `CODEX_HOME` directories; results and logs go into a unique `QA-results-local-*` folder. Native UI tests run in STA. The harness downloads the pinned WebView2 SDK when absent and verifies its digest.

For an auditable clean-checkout run, pass `-ExpectedCommit <full-sha>`. This checks both commit identity and a clean worktree. Omit it for local work in progress. Newly added tests must be staged so Git's inventory includes them.

## Coverage map

| Boundary | Checks |
| --- | --- |
| Desktop state and views | `src/desktop/test/`: schedule logic, quota shapes, view changes, errors, history selection races, appearance, Shared panel |
| JSON/Windows bridge | `flutter-port-bridge.test.ps1`: real subprocess responses with isolated application state |
| Repository runtime paths | `repository-runtime-paths.test.ps1`: real Git checkouts with official Codex opaque path URIs, malformed path hints, persisted shell calls and thread settings; no Codex turn or scheduled task |
| Desktop subprocess transport | `src/desktop/test/scheduler_process_test.dart`: actual PowerShell child and JSON dispatcher, exact fixture bytes, Unicode success/error output under OEM encoding, malformed stdout/stderr, exit/start failures, bounded termination, error retention and stale-response protection |
| Codex launch and shutdown | `codex-launch-runtime.test.js` and `shared-codex-launch.test.mjs`: native/npm entrypoints, bounded subprocess shutdown and inherited-pipe cleanup |
| Scheduled execution | Worker identity, immutable runtime, task registration, cancellation, model/effort, quota continuation, and durable results |
| Shared session protocol | Mock App Server, authenticated clients, routing, native client leases, completion and cleanup |
| Reusable modules | Unit contracts, independent consumers, native renderers, and standalone package integrity |
| Distribution | Native icon, version-derived preview names, preserved output, ZIP manifests, and bundled dependencies |
| Root launch routing | `root-launcher-decision.test.ps1`: source ZIP/checkout/worktree versus packaged runtime, incomplete folders and launcher-only fallback; uses production decision functions without running the Windows launch path |
| Build source identity | `flutter-preview-source-identity.test.ps1`: actual Git root, worktree, modified/untracked source, archive inside an unrelated repository and malformed Git metadata |
| Windows source prerequisites | `windows-build-prerequisites.test.ps1`: version/configuration contracts, Visual Studio result cardinality, actual bundled-Dart YAML and symbolic-link probes, distinct permission/filesystem failures |
| Windows runner generation | `flutter-runner-generation.test.ps1`: genuine pinned Flutter generation in a bracketed/Unicode path, unchanged application source and dependency lock, overlapping-generator rejection and restoration after a real failed tool process; does not compile Windows code |
| Bounded build processes | `flutter-build-process.test.ps1`: real subprocess output, no-newline bounds, concurrent streams, deadlines, descendant lifetime, locked/invalid exit-status files and stage/environment handling |
| Package paths and ZIP bytes | `flutter-package-paths.test.ps1`: real literal-path copies and archive extraction, spaces/brackets/Unicode/hidden payload, invalid release input, no overwrite and exact cleanup ownership |
| Complete runtime distribution | `flutter-preview-package.test.ps1`: one-to-one manifest coverage, required import/runtime payload, actual extracted bridge and the exact pinned legacy manifest |
| PowerShell host propagation | `powershell-host-selection.test.ps1` and `windows-task-host.test.ps1`: active-host task arguments and a harmless real WScript fixture where Windows is available |
| Repository quality | JavaScript and Dart formatting, strict analysis, documentation links, and architecture boundaries |

The `visual-capture` Flutter tag produces fixture images and is excluded from ordinary correctness tests. Fixture images are not live product acceptance.

The desktop subprocess suite uses `pwsh` on `PATH` or `CONTINUUM_TEST_PWSH`, and explicitly skips when neither is available. The native Windows adapter test explicitly skips on other operating systems. Running the shared subprocess helper against a real PowerShell bridge on Linux does not establish native Windows UI or Task Scheduler acceptance.

## Optional genuine Codex probe

`genuine-codex-repository-probe.ps1` is deliberately outside automatic `*.test.ps1` discovery. Supply a genuine installed native Codex executable explicitly:

```powershell
pwsh -NoProfile -File .\tests\genuine-codex-repository-probe.ps1 -CodexExecutable 'C:\absolute\path\to\codex.exe'
```

It runs the actual PowerShell dispatcher, installation resolver, Node helper, Codex App Server and Git against disposable local sessions and checkouts. It covers metadata, chooser load, selection, preferences and remote-based checkout matching. Codex gets a disposable home, empty file-based credential storage and no inherited tokens. Windows task enumeration is fixture-backed; the probe does not call account, model-turn, resume or scheduling operations. This is protocol/process verification, not target-device acceptance.

## CI and manual acceptance

[CI](../.github/workflows/ci.yml) runs portable checks on pull requests and pushes to `main`. Application changes also run the Windows suite, compile the release executable, verify the icon and package, then upload the unsigned preview. Documentation-only changes skip the Windows build.

Automated checks do not establish account compatibility, real task execution, retained terminal behavior, approval handling, native appearance, or release signing. Those observations belong in the [Windows acceptance ledger](../docs/CONTINUUM-WINDOWS-ACCEPTANCE.md), with exact build identity and operator authorization.
