# ShellKit

Canonical async subprocess primitives for the shikki ecosystem.

Extracted from `Sources/ShiKit/Shell/` per `features/shellkit-hoist-2026-06-04.md` W1.
Leaf package: Foundation only. Zero shikki / ShiKit deps.

## Requirements

Swift 6.2 or newer (`swift-tools-version: 6.2`, Swift 6 language mode, with
`NonisolatedNonsendingByDefault` and `InferIsolatedConformances` enabled).
Deployment target: macOS 14. Linux is covered by CI; Windows is not claimed —
see the comment in `Package.swift`.

Because a nonisolated `async` function now runs on its caller's executor, the
two spawn paths that must not be inherited onto a caller's actor —
`TimedShellExecutor.spawnAndWait` and `TerminalProcess.run` — are `@concurrent`.
Everything else either lives in an actor or is reached from one of those.

## Platform support

| Platform | Floor | Resolves | Compiles | Runs | Why |
|---|---|---|---|---|---|
| macOS | 14 | yes | yes | **yes** | the reference platform |
| Linux (musl/glibc) | n/a | yes | yes | **yes** | gated by `.woodpecker/linux-build.yml`, which runs the whole suite |
| iOS | 17 | yes | **yes** | no | compiles since 0.20.0; every spawn throws `ShellError.unsupportedPlatform` |
| tvOS | 18 | yes | **yes** | no | same |
| visionOS | 1 | yes | **yes** | no | same |
| watchOS | 10 | yes | **yes** | no | same |
| Windows | n/a | yes | unproven | unproven | `canImport(WinSDK)` branches exist but no Windows toolchain has compiled them (backlog afb8cd83) |

**0.20.0 changed the `Compiles` column, not the `Runs` column.** Until 0.20.0 the four
non-macOS Apple platforms resolved and then failed to build: 16 source files named `Process`
and none carried a platform guard, so a consumer that declared iOS could link ShellKit and not
compile it. That was documented rather than hidden — the table said `Compiles: no` — but a
documented hole is still a hole, and it was ShikkiMCP hitting it that found this.

They now COMPILE. They still cannot RUN a child process, because the platform has none: no
`Process`, no `posix_spawn`, no `fork`, no shell. Every entry point that would have spawned
throws `ShellError/unsupportedPlatform(args:platform:)`, which names both the command and the
platform. Nothing silently no-ops: `DetachedProcess` and `InteractiveProcess` refuse at
construction, so no instance exists to do nothing quietly, and a `ProcessStopRequest` records
the ask while reporting `outcome == nil` rather than claiming a stop it never observed.

MEASURED, every declared platform, 2026-12-27: macOS, iOS, tvOS, visionOS and watchOS each
BUILD SUCCEEDED with 0 errors (`xcodebuild -scheme ShellKit-Package`), and Linux built in a
`swift:6.4` container. The static musl SDK on this machine is 6.4.2 against a 6.4.4 toolchain
and cannot cross-compile at all — a container is the proof that works here.

**What "resolves but does not compile" means, and why it is deliberate.**
Declaring an Apple platform here is a RESOLUTION CONTRACT, not a support claim.
SwiftPM builds a dependency at the DEPENDENCY's own floor, never the app's, so a
package that omits a platform is resolved at SwiftPM's oldest version for it. That
is not hypothetical: before these floors existed, building a ShellKit consumer for
iOS failed with

    error: The package product 'CoreKit-product' requires minimum platform version
    17.0 for the iOS platform, but this target supports 15.0 (in target 'ShellKit')

— ShellKit defaulted to iOS 15.0, under CoreKit's 17.0, and resolution died before
any file compiled. A consuming app CANNOT fix this, which is why the floors live
here. CoreKit's own `Package.swift` records the same mechanism for tvOS.

Every floor above is CoreKit's own declared floor, never invented. The single
exception is **watchOS 10**, which CoreKit does not declare: it applies CoreKit's
stated rule for visionOS ("the release that matches iOS 17") to watchOS, whose iOS
17 contemporary is watchOS 10. The durable fix is for CoreKit to declare watchOS so
one source governs all consumers.

**Linking ShellKit from an app that also ships on iOS.** Gate the dependency edge
with `.when(platforms: [.macOS])`. The package then resolves everywhere and compiles
only where `Process` exists. A DIRECT iOS consumer gets missing-API errors rather
than a manifest refusal; the honest fix for that is a product split separating the
portable process-tracking vocabulary from the spawning implementation, which is a
fleet API decision tracked as backlog `def5d8af` and deliberately NOT taken here.
Today the portable half already exists: CoreKit 0.25.0 ships the neutral
`WorkLedger` / `TrackedWork` contract, and an iOS app that wants process-tracking
types links CoreKit rather than ShellKit.

## Types

| Type | Role |
|------|------|
| `TimedShellExecutor` | Main `public actor` — run subprocesses with hard timeout, bounded concurrency, correct pipe drain, and NSTask kqueue race fix. Default `maxConcurrent: 4`. |
| `ShellExecutorProtocol` | `public protocol` — inject a mock in tests; production code uses `TimedShellExecutor`. |
| `ShellCommandResult` | `public struct` — immutable result carrying `exitCode`, `stdout: Data`, `stderr: Data`, `duration`. |
| `ShellError` | `public enum` — `.timeout(args:limit:)` or `.launchFailed(args:underlying:)`. |
| `AsyncSemaphore` | `public actor` — bounded-concurrency semaphore (H7 GCD fix). Used internally by `TimedShellExecutor`; available publicly for custom executors. |

## Usage

```swift
import ShellKit

let shell = TimedShellExecutor(maxConcurrent: 4)

// Run a command, get full result
let result = try await shell.run(["git", "status"], cwd: repoPath, timeout: 10)
print(result.stdoutString)

// Convenience — stdout as trimmed string (returns "" on failure)
let branch = await shell.runString(["git", "branch", "--show-current"], cwd: repoPath)

// Inject in tests
struct MockShell: ShellExecutorProtocol {
    func run(_ args: [String], cwd: String?, env: [String: String]?,
             timeout: TimeInterval, stdin: Data?) async throws -> ShellCommandResult {
        ShellCommandResult(exitCode: 0, stdout: Data("ok\n".utf8), stderr: Data(), duration: 0)
    }
}
```

## Why a separate package?

`ShellKit` is a leaf — it depends only on Foundation. This lets:
- Non-shikki tools (Kagami, Kotoba, external plugins) depend on it without pulling in the full ShiKit graph.
- The subprocess correctness fixes (H1/H3/H6/H7/W1.1/W1.2/W1.3) ship in a single auditable boundary.

## Correctness fixes included

| Fix | Root cause | Solution |
|-----|-----------|---------|
| H6 | Pipe deadlock >64KB | Parallel `Task.detached` drain before `waitUntilExit` |
| H7 | GCD 64-thread starvation | `AsyncSemaphore(limit: 4)` caps concurrent spawns |
| W1.1 | Actor mailbox starvation on `signal()` | `defer { Task.detached { semaphore.signal() } }` |
| W1.2 | FD_CLOEXEC missing on pipe write-ends | `fcntl(fd, F_SETFD, FD_CLOEXEC)` on all 4 pipe FDs |
| W1.3 | NSTask kqueue EVFILT_PROC race on fast children | `terminationHandler` set BEFORE `proc.run()` |

## License

Apache-2.0 — see [LICENSE](LICENSE) and [NOTICE](NOTICE).
