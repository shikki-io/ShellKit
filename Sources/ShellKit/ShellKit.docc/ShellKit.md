# ``ShellKit``

Run a child process without hand-rolling `Process`: six run shapes, each with a
deadline you choose, cancellation that actually kills the child, and one spawn
core underneath them all.

## Overview

Every API here spawns through the same code path — the same `posix_spawn`, the
same parallel pipe drain, the same `SIGTERM` → grace → `SIGKILL` ladder, the
same exit detection. What differs between them is only this: **what the child
gets for stdin, stdout and stderr, and who waits for it.** Pick on those two
axes and the rest follows. A child also starts with default signal handling, and
a stop reaches its whole process group.

If you are about to write `Process()`, the question is which of six shapes you
want, and <doc:ChoosingAProcessAPI> answers it in a table. If you are replacing
an existing `Process()`, <doc:MigratingFromProcess> maps the raw shapes onto
the wrappers line by line.

Reading in order: this overview, then <doc:ChoosingAProcessAPI>, then
<doc:MigratingFromProcess>. Each page links to the next and back.

### The rule that surprises people

A captured run gives the child **`/dev/null` on stdin**, never your terminal.
That is deliberate and it is the reason ``TerminalProcess`` exists as a
separate type: a command whose output you are capturing must not be able to
silently steal the operator's keyboard. The full reasoning is in
<doc:MigratingFromProcess>.

### Everything compiles

Every example in this catalog is pasted from a function in
`DocumentationSnippetTests.swift` and kept identical to it by a test that
fails the build if the two drift apart. A documentation example that does not
compile is a lie, and one that compiled only on the day it was written is a lie
with a delay on it.

## Topics

### Getting started

- <doc:ChoosingAProcessAPI>
- <doc:MigratingFromProcess>

### Running a child and capturing its output

- ``TimedShellExecutor``
- ``ShellCommandResult``
- ``ShellError``
- ``ShellExecutorProtocol``

### Running a child that needs no capture

- ``DetachedProcess``
- ``DetachedOutput``
- ``TerminalProcess``
- ``TerminalAttachment``
- ``TerminalRunResult``

### Tracking live children

- ``TrackedShellExecutor``
- ``ProcessTracking``

### Keeping a ledger

- ``ProcessLedger``
- ``FileProcessLedger``
- ``ProcessLedgerEntry``
- ``ProcessOwner``
- ``ProcessEndReason``

### Talking to a child

- ``InteractiveProcess``

### Choosing when a run ends

- ``ShellDeadline``
- ``ProcessStopRequest``
- ``ProcessStopOutcome``

### Finding the executable

- ``HostPath``
- ``ExecutableResolver``
- ``PlatformPaths``

### Quoting a word for a shell

- ``ShellQuoting``

### Terminal signals

- ``TerminalSignal``

### Limiting concurrency

- ``AsyncSemaphore``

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
