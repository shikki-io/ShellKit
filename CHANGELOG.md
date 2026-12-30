# Changelog

Releases before 0.6.0 were tagged without a changelog; `git log v0.5.0..v0.5.1`
and the tags themselves are the record for those.

## 0.22.0 — 2026-12-30

MINOR, pre-1.0, **with no library change**. `Sources/` is byte-identical to
0.21.0 — a consumer moving to this tag gets the same code. The release exists
to carry a regression test and the changelog corrections.

- A timed run is now covered against a child that spawns a grandchild holding
  the write end of the pipe. Without process-group handling the parent waits on
  a pipe nobody closes: the child exits, the grandchild inherits the descriptor,
  and the read never reaches EOF, so the run hangs instead of timing out.
  `ShellKitProcessGroup`'s floor moves 12 -> 13 so the scope cannot lose it.
- The 0.20.0 and 0.21.0 entries, written on `main` during their own releases and
  never carried back, are now on `develop`; 0.20.0's "no source break" claim is
  corrected, since it added `ShellError.unsupportedPlatform(args:platform:)` and
  adding a case to a public enum breaks every exhaustive switch over it.

## 0.21.0 — 2026-12-29

MINOR, pre-1.0. The CoreKit requirement is unchanged (0.25.0). One behaviour
change, named below: `HostPath.Tool.sudo.path` now answers nil off macOS.

**New — the process-group helpers are public API** (#75). `ProcessGroup.signalIfLeader(_:_:)`, `ProcessGroup.sweep(_:)` and `ProcessGroup.leadsOwn(_:)` were correct and `internal`, so every consumer outside ShellKit had to re-derive them. A child that forks its own children leaves grandchildren a pid-targeted kill never reaches; signalling the GROUP is what reaches them, and ShellKit is the fleet's process SSoT, so the rule belongs here rather than in each caller. `signalIfLeader` refuses to signal the caller's own group and refuses `-1`, the two values that turn a group kill into a weapon pointed at the caller.

**New — the host-binary table is enumerable, and verifiable** (#76). `HostPath.Tool` is a `CaseIterable` enum over the tools ShellKit names, each answering `path` and `commandName`. The paths were named constants before, which cannot be walked, so no test could ask the machine whether they were right and a wrong location surfaced as a launch failure in whichever caller used it first.

**Changed — `Tool.sudo` has no fixed path off macOS** (#76). It answered `/usr/bin/sudo` on every platform, which is false on a Linux image that does not install sudo. Off macOS it now answers nil, which is what a nil means in this type: the platform has no guaranteed fixed home for that tool, so resolve it through `ExecutableResolver`. `HostPath.sudo`, the named constant, is unchanged.

**New — one shell-escaping primitive** (#77). `ShellQuoting.singleQuoted(_:)` renders a string as a single shell word that `/bin/sh` passes through unchanged. The fleet spelled this algorithm nine times; eight were byte-identical POSIX single-quote wrapping differing only in the parameter name. The ninth escaped backslashes and newlines, which is a different quoting context and deliberately not what this type does.

**Fix — `Platform/ProcessGroup.swift` names every libc, and its suite runs on musl** (#75). The new shim carried none of the three `canImport` guards its siblings do, and its test gated on Darwin or glibc only, which excludes musl — the only Linux the fleet ships. Both are repaired, so the portability ratchet and the Linux suite pass.

**Fix — the macOS-only `HostPath` cases state their Linux arm** (#76). Three path cases and their test named only an Apple condition, which leaves the non-Apple behaviour unstated.

## 0.20.0 — 2026-12-27

MINOR, pre-1.0, **with a source break**. Recorded here after the fact: 0.20.0 was tagged without a changelog entry, and the tag sat on `develop` rather than on `main`.

**The break.** `ShellError` gains an `unsupportedPlatform(args:platform:)` case. Adding a case to a public enum breaks every exhaustive `switch` over it, so a consumer that switches on `ShellError` without a `default` stops compiling until it handles the new case. This entry first recorded "no source break", which was wrong: AIKit's `ShellRunner.describe(_:command:)` is such a switch and fails to build against 0.20.0 or later.

**New — the four non-macOS Apple platforms compile, and refuse at runtime with a typed error** (#74). 0.19.0 declared iOS, tvOS, visionOS and watchOS so a dependent app could resolve this package; it did not make them build. The platform shims now compile everywhere and the entry points refuse with a typed error on a platform that has no `Process`, instead of failing to build.

## 0.19.0 — 2026-12-26

MINOR, pre-1.0, with no source break and no behaviour change. The CoreKit requirement is unchanged (0.25.0). This release adds platform DECLARATIONS and the documentation that says what they do and do not mean; not one line of runtime code changed.

**New — every Apple platform the fleet ships on is declared** (#72). `platforms` now carries macOS 14, iOS 17, tvOS 18, visionOS 1 and watchOS 10. The first four are copied from CoreKit's own manifest and never invented. watchOS 10 is the single DERIVED floor, because CoreKit declares no watchOS: it applies CoreKit's stated rule for visionOS — "the release that matches iOS 17" — whose watchOS answer is 10. The durable fix is for CoreKit to declare watchOS so one source governs every consumer.

**Why a declaration is needed at all.** SwiftPM builds a dependency at the DEPENDENCY's own floor, never the app's, so a platform this package omits is resolved at SwiftPM's oldest version for it. Measured, not argued — before this release, building a ShellKit consumer for iOS failed with `error: The package product 'CoreKit-product' requires minimum platform version 17.0 for the iOS platform, but this target supports 15.0 (in target 'ShellKit')`. ShellKit defaulted to iOS 15.0, under CoreKit's 17.0, and resolution died before any file compiled. A consuming app cannot override a dependency's floor.

**What this release does NOT claim.** A declaration is a RESOLUTION CONTRACT, not a support claim. `Process` does not exist on iOS, tvOS, watchOS or visionOS, and most of this package is about `Process`, so those four resolve and then fail to compile, by design. Measured at the release tree with `xcodebuild -destination 'generic/platform=...'`:

| Platform | Floor | Resolves | Compiles | Runs | Why |
|---|---|---|---|---|---|
| macOS | 14 | yes | yes | **yes** | the reference platform |
| Linux (musl/glibc) | n/a | yes | yes | **yes** | `.woodpecker/linux-build.yml` runs the whole suite |
| iOS | 17 | yes | no | no | no `Process`, no `fork`/`posix_spawn`, no shell, sandboxed filesystem |
| tvOS | 18 | yes | no | no | same |
| visionOS | 1 | yes | no | no | same |
| watchOS | 10 | yes | no | no | same |
| Windows | n/a | yes | unproven | unproven | `canImport(WinSDK)` branches exist, no Windows toolchain has compiled them (backlog afb8cd83) |

A consumer links ShellKit from a multi-platform app by gating the edge with `.when(platforms: [.macOS])`. A DIRECT consumer on one of the four gets missing-API errors rather than a manifest refusal; the fix for that is a product split separating the portable process-tracking vocabulary from the spawning implementation, which is a fleet API decision tracked as backlog `def5d8af` and deliberately not taken here. The portable half already exists: CoreKit 0.25.0 ships the neutral `WorkLedger` / `TrackedWork` contract, so an app that wants process-tracking types on iOS links CoreKit.

**Docs — a Platform support table** (#72), in the README and on the DocC landing page, carrying the table above with the reason per row.

**Internal — the floors are pinned by tests** (#72). New scope `ShellKitPlatformDeclaration` (5 tests), one per platform family, plus a check that reads CoreKit's floors out of `.build/checkouts` and compares — so a CoreKit floor rise reds here instead of reaching a consumer as a resolution error.

**Internal — the manifest's rationale moved from the package body to a `///` header** (#72). `line_comment_not_doc` counts prose inside a body; the platform notes are now a doc comment on `let package`, where DocC can reach them. No baseline was raised and no rule disabled.

## 0.18.0 — 2026-12-25

MINOR, pre-1.0, with no source break. The CoreKit requirement is unchanged (0.25.0).

**New — a child can be given its whole environment** (#64). A launch can replace the host's environment entirely instead of only merging extras over it, so a child sees exactly the variables it is handed. `InteractiveProcess` can also close the child's stdin.

**Fix — the activity a run accumulated is flushed when it ends** (#68). The last activity seen before a run closed was dropped when it arrived inside the publish throttle; the close now writes it, so a follower reads the final state. This is the fix that was prepared as 0.17.1, folded into this release.

**Fix — the musl build of `ProcessLivenessTests`** (#64). The Linux musl arm compiles.

**Internal — the `ShellKitDocs` scope asks for the 16 tests it has, not 17** (#70).

**Internal — generated artefacts are worktree-local files and leave the branch** (#64).

## 0.17.0 — 2026-12-25

MINOR, pre-1.0, with no source break. Requires CoreKit 0.25.0.

**New — liveness that sees a zombie, on both platforms** (#65). `ProcessLiveness.isGone(_:) -> Bool?` answers gone, alive, or `nil` when it cannot tell. Darwin reads `kinfo_proc.p_stat == SZOMB` through `sysctl`; Linux reads the state letter in `/proc/<pid>/stat`; `EPERM` counts as alive, never gone. Before this, the zombie check sat behind a `/proc` read, so on Darwin a zombie was reported alive. `ProcessTree.descendants(of:)` and `hasLiveDescendant(of:)` walk the tree below a pid and answer `nil` when the process table cannot be read. The old `processIsGone` stays as a shim that answers `false` on doubt.

**New — a ledger entry is tracked work, and a run publishes what it sees** (#65). `ProcessOwner` is now a typealias of CoreKit's `WorkOwner`. `ProcessLedgerEntry` carries a `WorkActivity`, filled by `TrackedShellExecutor` from the streaming sinks, and `ActivityPublisher` rewrites the open entry on a throttle (`publishEvery`, default 2 s) so another process can follow a running child. `ProcessEntryLiveness.isGone(_:)` checks a closed entry, then the pid, then the recorded start time, so a recycled pid is never taken for the recorded work. `ProcessLedgerLiveness` conforms to CoreKit's `WorkLivenessProbe`, and `ProcessLedgerEntry.trackedWork` declares `WorkRequirement.shell`. `ProcessEndReason.workEndReason` bridges to CoreKit's end reason: map the pair `(endReason, endStatus)`, never the reason alone.

**Fix — entries written before 0.17.0 still decode** (#65). The entry decoder reads `activity` with `decodeIfPresent`, so adding the field does not make every older entry disappear from `entries()`.

**Internal — a call through `ShellExecutorProtocol` reaches the real executor's streaming sinks** (#63), now covered by a test.

**Changed — CoreKit floor is 0.25.0** (#65).

## 0.16.0 — 2026-12-19

MINOR, pre-1.0, with no source break. The CoreKit requirement is unchanged.

**New — `MarkdownTable` in `ShellKitTerminal`** (#61). A GitHub-flavoured markdown table, for output read in a PR, an issue or a report. `BoxedTable` stays the terminal form. Columns carry an alignment, a `|` inside a cell is escaped, a newline becomes `<br>`, a short row is padded and a long one is cut to the header's width.

**Fix — a `ShellError` says what happened** (#60). It conforms to `LocalizedError`: a timeout names the command and the limit it passed, and a failed launch names the command and the underlying error, instead of Foundation's "The operation couldn't be completed".

**Docs — a DocC catalog** (#36). Choosing a process API, migrating from `Process()`, and examples that are checked against compiled code.

## 0.15.0 — 2026-12-16

MINOR, pre-1.0, with **one source break in the process ledger API**. Requires CoreKit 0.21.0. Nothing in shikki, AIKit, ShikkiMCP or shikki-chat-mcp references the ledger, so no fleet consumer is affected.

**BREAKING — `ProcessLedger.close` takes the reason the entry ended** (#52). `close(id:exitStatus:ended:)` becomes `close(id:exitStatus:reason:ended:)`, on the `ProcessLedger` protocol and on `FileProcessLedger`. A conformer must add the parameter, and a caller must pass a `ProcessEndReason`: `exited`, `timedOut`, `cancelled` or `failed` (`ProcessEndReason(error:)` maps an error to one). An entry carries it as `endReason`.

**New — `ShellKitTerminal`, a product for terminal output** (#54). The renderer extracted from shikki's `TerminalTable`, with widths measured in display columns instead of `Character`s, so a `日本語テスト` cell or a `🚀🚀🚀` cell no longer pushes a box's right edge out. It depends on ShellKit and CoreKit. It ships `BoxedTable` and `TerminalTableLayout` (columns by priority, narrowed and dropped to fit), `TerminalColumn`, `DisplayWidth` (columns, padding, truncation with escapes preserved), `TerminalInfo` (size and colour, resolved once at the edge of a command), `PageRequest`, `Page` and `PageEnvelope`, `TerminalPager` (a pure decision and a spawn through `TerminalProcess`), and `TerminalTheme` with `PlainTheme` and `ANSITheme`. The host injects its own palette; the module takes no dependency on shikki-plugin-api.

**New — a process identity verdict, and a ledger that says why it ended and what it could not read** (#52). `ProcessIdentity.verdict(for:)` answers `gone`, `sameProcess`, `differentProcess` or `unverifiable`, with a named `startTimeTolerance`. A pid that runs but cannot be compared is `unverifiable` and is never signalled; `ProcessGroupStopper` and `isAlive` use the same verdict. `FileProcessLedger.unreadableEntries()` lists the files it skipped, so one undecodable entry no longer fails every later `close`, which now reads its entry by id.

**Fix — a spawned child starts with default signal dispositions** (#56). swift-corelibs-foundation's `Process` passes only `POSIX_SPAWN_SETPGROUP`, so on Linux a child inherited every signal this process had ignored at that instant, and a non-interactive `sh` cannot trap a signal ignored on entry. Every spawn now empties the signal mask and swaps each ignored signal to a no-op handler for the length of the spawn, under one lock the forwarder's own changes also take, so the child starts with defaults and the parent is never left with a default action.

**Fix — `TerminalProcess` forwards signals on every run, not only the first, on Linux** (#56). The forwarder used libdispatch signal sources, which on Linux install a handler that is never uninstalled; the forwarder's restore overwrote it and libdispatch never reinstalled it, so the second run in a process lost forwarding for good. Signals now go through one pipe that a plain handler writes and the forwarder reads, and the previous disposition returns when the last forwarder leaves. A signal that cannot be caught, such as SIGKILL, is still not reported as forwarded.

**Fix — the process ledger records a child's group even when the child is already gone** (#58). `TrackedShellExecutor` read the group with `getpgid` from the spawn callback, and a child that exits at once can be reaped before that call, which answers `-1`, so the entry was written with `pgid -1`. Every spawn gives the child a group of its own, so the group is now the pid when the read fails. `ProcessGroupStopper` still checks the recorded start time before it signals, so a recorded group for a gone process is never acted on.

**Internal — `DetachedProcess` and `InteractiveProcess` build their child through the shared `makeChildProcess` seam** (#55). The working directory and environment merge are decided in one place. No behaviour changes for an absolute executable; a relative `InteractiveProcess.executablePath`, which its documentation excludes, would now go through the launch plan. The temporary `ProcessBypassTimedShell` exemptions on the two wrappers are gone.

**Internal — the Linux test run is reliable** (#56). Develop's Linux build was red from pipeline 89 with failures that moved between runs. Four causes were found and fixed: the two items above; `ProcessGroupStopperTests` spawned through a raw `Process().run()` on a pool thread that blocks signals, so two tests waited out `sleep 60` and pinned the cooperative pool (120.8 s for the suite, now 0.45 s); and `processIsGone` could report a reaped process as alive. Measured in the CI image on a Linux VM, a whole parallel run went from 60 s with failing tests to about 4 s, 200 of 200.

**Changed — CoreKit floor is 0.21.0** (#53).

## 0.14.0 — 2026-12-11

MINOR: additive API, and the fix for what 0.13.0 broke. Nothing is removed. 0.13.1 was prepared but never tagged, so its fix ships here.

**New — a stop kills the whole process group** (#48). Stopping a child, by deadline, by `ProcessStopRequest` or by task cancellation, now sends SIGTERM to the group the child leads, and the SIGKILL escalation and a final sweep go to the group too. Before, the escalation hit the leader only and `stopProcess` reported `.graceful` as soon as the leader exited, so a grandchild that ignored SIGTERM outlived its parent: three orphan `swiftpm-testing-helper` processes survived a timeout that had killed `swift test`. A child that is not its own group leader never causes the caller's own group to be signalled, and a child that exits by itself is not swept. All three subprocess shapes share `stopProcess` / `stopProcessAsync`, so all three get it.

**New — the process ledger** (#48). Every process a `TrackedShellExecutor` starts can be written down and found again:
- `ProcessLedgerEntry` (pid, pgid, start time, verb, command, cwd, owner, started, deadline, intent, ended, exit status) and `ProcessOwner` (lane, session, flow correlation, spec, wave; `.unknown` when unowned).
- `FileProcessLedger(directory:)`, one JSON file per entry through the fleet `JSONCodec`, behind the `ProcessLedger` protocol. The caller supplies the directory.
- `ProcessIdentity`: a process's start time (sysctl on Darwin), so a reused pid is read as gone, not as the old process.
- `ProcessGroupStopper.stop(_:grace:poll:)`: stops the group a ledger entry names (SIGTERM, the grace, then SIGKILL to the group). It is addressed by the entry, never by name or pattern, and answers `.alreadyExited` when the pid was reused or the group is the caller's own.
- `TrackedShellExecutor.init(tracker:ledger:owner:verb:intent:onLedgerFailure:)` writes the entry at spawn and closes it on exit or timeout. A ledger failure never fails the command; it goes to `onLedgerFailure`. The existing `init(tracker:)` is unchanged and writes no ledger.

**Fix — `runStreaming` called through `any ShellExecutorProtocol` compiles again.** 0.13.0 replaced the protocol requirement `runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:)` with `runStreaming(_:options:)` and said "no API change". A caller holding the existential and using the old shape (shi-qa's Go runner, `GoScopeRunner`) stopped compiling, and any package that resolves ShellKit without a committed lockfile picked it up the day 0.13.0 shipped. The old shape is back as a caller overload that forwards into `ShellStreamOptions`. It is not a requirement, so conformers implement nothing new, and `TimedShellExecutor`'s own overloads still win on the concrete type. 0.13.0's release notes carry the same correction.

## 0.13.0 — 2026-12-10

MINOR. **Requires a Swift 6.2 or newer toolchain.** **Correction (see 0.13.1): 0.13.0 is not "no API change".** It replaced the protocol requirement `ShellExecutorProtocol.runStreaming(_:cwd:env:timeout:stdin:onStdout:onStderr:)` with `runStreaming(_:options:)`, which broke every caller that used the old shape through an `any ShellExecutorProtocol`. 0.13.1 restores the old call shape.

**Swift 6.2 language mode** (spec 4179a346 W2): `swift-tools-version: 6.2`, with
`NonisolatedNonsendingByDefault` (SE-0461) and `InferIsolatedConformances`
(SE-0470) enabled on both targets. No deployment target moved — `platforms` is
still `[.macOS(.v14)]`, and the Linux/Windows gating is unchanged. The tools
version is a compiler floor, not an OS one; a consumer on a 6.0 or 6.1
toolchain can no longer resolve this package.

**`@concurrent` on the two heavy nonisolated paths.** Under SE-0461 a
nonisolated `async` function runs on its CALLER's executor instead of hopping
to the concurrent one, so the spawn paths had to say where they belong:

- `TimedShellExecutor.spawnAndWait` — a `static` member, therefore nonisolated
  even though the actor's `run`/`runStreaming` are not. Without the attribute
  the pipe creation, the `FD_CLOEXEC` loop, `posix_spawn` and the drain task
  group would have moved onto the `TimedShellExecutor` actor's own serial
  executor — the actor that hands out `AsyncSemaphore` permits — serialising
  the spawns that `maxConcurrent` exists to keep in flight (the H7 fix).
- `TerminalProcess.run` — a `static` member of an `enum`. A `@MainActor` caller
  would otherwise have run `posix_spawn`, installed the process-wide
  `sigaction` dispositions, and held the main actor for as long as the child
  owned the terminal.

Everything else that spawns or waits is already inside an actor
(`TimedShellExecutor`, `PipeDrain`, `AsyncSemaphore`), reached from one of the
two `@concurrent` frames above (`launchAndAwaitExit`, `stopProcessAsync`), or
already off-executor by construction (`DetachedProcess.exitCode()` waits on a
global dispatch queue). Each of those carries a comment saying so, so the
absence of `@concurrent` is a recorded decision rather than an oversight.

**Fix — on Linux, a child spawned from async code could not be sent SIGTERM or SIGWINCH** (#44). A child inherits the signal mask of the thread that spawns it, and libdispatch worker threads block nearly every signal, so it started with them blocked. The mask is now cleared around `run()` at the four spawn sites.

**Fix — on Linux, feeding stdin crashed the process** (#44). The writer closed the pipe from inside Foundation's own handler queue, which traps. Stdin is now written from a plain thread off Darwin, one helper for both executors.

**Fix — `SignalForwarder.remove()` could leave the host's signal disposition reset** (#44). It restored the disposition before libdispatch finished cancelling the source; it now waits for the cancel handler first.

**CI — the Windows workflow admits only a manual run** (#44). A label with no agent is still scheduled, so the pipeline and the pull request status stayed pending behind it. It stays manual until a `windows/amd64` agent is registered.

**Lint — fleet lint 0.4.0** (#41, #43): review rule 24 (no prose `//` inside a code body) is enforced, with the findings that already existed baselined.

## 0.12.1 — 2026-12-08

PATCH: a deadlock fix, no API change.

**Fix — `runBlocking` could deadlock the process.** It started the run as a `Task.detached` and blocked the calling thread on a semaphore. When enough cooperative-pool threads were inside it at once (a synchronous function reached from many tasks), no thread was left to run the task that would wake them. The blocking path now spawns, drains and waits on the calling thread with no Swift concurrency, and `ProcessStopRequest` delivers a stop on a Dispatch queue instead of a task.

A caller on a pool thread still occupies that thread while the child runs. From async code, prefer `run(_:)`.

## 0.12.0 — 2026-12-08

MINOR: additive API, no breaking change.

**`TrackedShellExecutor(tracker:)` and `ProcessTracking`** (#38): a `ShellExecutorProtocol` that registers the child's pid with your tracker on spawn and releases it on every exit; `nil` stdin gives `/dev/null`. The tracker implementation stays with the consumer.

**CI — the Windows workflow no longer rejects every pipeline** (#37): its two steps named no `image`, and Woodpecker lints the whole config set, so `linux-build` and `musl-cross` had never run. One timing-dependent test in `DetachedProcessTests` waits on the condition instead.

## 0.11.0 — 2026-12-04

MINOR: additive API, one bug fix, no breaking change.

**`ShellDeadline`**: `.after(TimeInterval)` or `.unbounded`. A run can now have no deadline, for a child that legitimately runs as long as it needs to (an agent, a server, an interactive tool). (#34)

**`ProcessStopRequest`**: stop a running child early, from any thread, with the same SIGTERM→SIGKILL grace as a deadline. `outcome` reports how it ended. (#34)

**`TerminalProcess.run` / `runBlocking`**: the one deliberate inheritance. The child gets the terminal itself (stdin, stdout, stderr), and the terminal signals (`TerminalSignal.terminalDefaults`: INT, TERM, HUP, QUIT, WINCH) are forwarded to it. `TerminalRunResult.forwardedSignals` says what was actually forwarded; it is empty on Windows. (#34)

**Fix — cancelling a run did not stop its child.** The task-cancellation handler was empty, so a cancelled `run` returned while the child kept running. Cancellation now terminates the child with the SIGTERM→SIGKILL ladder. (#34)

**Fix — ShellKit did not compile for Linux since 0.10.0.** `PipePump.start()` captured a non-`Sendable` `Thread` in a `@Sendable` closure. (#34)

**Internal:** one wait core (`launchAndAwaitExit`) serves the captured, streaming, blocking and terminal paths, and the launch arguments travel as one `ChildSpec`. Every ShellKit suite now belongs to a kagami scope. (#34)

## 0.10.0 — 2026-12-03

MINOR: additive API, one bug fix, no breaking change.

**`runStreaming(…, onSpawn:)`** reports the child's pid once, after launch and before
the wait. The default `nil` keeps every existing caller source-compatible. (#30, #23 gap 1)

**`TimedShellExecutor.runBlocking`** is the synchronous bridge, on the same spawn core
as `runStreaming`: drain, deadline, SIGTERM→SIGKILL, `/dev/null` stdin, `onSpawn`. It is
`@available(*, noasync)`, so calling it from an `async` context does not compile. (#30, #23 gap 2)

**`DetachedProcess.terminate(grace:)`**: the SIGTERM→SIGKILL grace is a parameter.
The default stays `terminationGrace` (2 s). (#30)

**Fix — `PipePump` spun at EOF on macOS.** The readability handler was never cleared at
end of file, so Foundation kept firing it on the closed pipe: a busy loop (~900 % CPU in
a live sample) that also repeated `onEnd()`. It is now cleared at EOF, and `onEnd` fires
once. (#30)

**Tooling:** swift-lint-fleet-template v0.2.0 (config + hooks). (#31)


## 0.9.0 — 2026-12-03

MINOR: one new dependency, no public API change.

**The lock primitive is CoreKit's `LockedState`.** The ShellKit library now depends
on CoreKit (from 0.18.0); before, CoreKit was a test-only dependency. ShellKit's own
`LockedBox` and `PlatformLock` are deleted; every guarded value is a CoreKit
`LockedState`, and the run-once latch is an extension on it. CoreKit depends only on
swift-crypto and swift-log, so the graph stays acyclic. (#28, spec 610d808a W4)

A ratchet now forbids declaring a lock type, or using a raw lock primitive (`NSLock`,
`os_unfair_lock`, `OSAllocatedUnfairLock`, `pthread_mutex_t`, `Mutex<`), anywhere in
ShellKit's sources; it is proven to refuse a planted `NSLock`.

**Compatibility:** consumers now resolve CoreKit ≥ 0.18.0 transitively. `LockedBox`
was internal, so no consumer code changes.


## 0.8.0 — 2026-12-03

MINOR: a behaviour change in one parameter's meaning, no API change.

**`TimedShellExecutor`: `stdin: nil` now gives the child `/dev/null`** instead of the
caller's own stdin. Inheriting fd 0 handed the child a terminal, a launchd socket or a
pipe that never closes; a child that reads stdin to EOF before it answers (`claude -p`)
then waited until the deadline killed it. Measured: 5 s with `/dev/null`, a timeout
with an inherited open stdin. This is what killed every `shi pickup` verdict at its
45 s budget. `DetachedProcess` already did this; the two now agree. (#27)

**Compatibility:** a caller that relied on `nil` to forward an interactive terminal
must use `InteractiveProcess`. No fleet caller does: the 196 `stdin: nil` call sites
across 10 repos were checked, none expects input.


## 0.7.0 — 2026-11-30

MINOR, by operator ruling: *"We just change minor and we gonna fix the delta on
shikki."* The public API is in fact unchanged — see "Compatibility" — so the bump
is conservative rather than permissive.

**Linux consumers: this is the first usable release.** `v0.6.0` contains zero musl
content, so 0.7.0 is not an increment for them, it is the start.

### Added

- `ShellKitPortability` scope (floor 16) gates `PlatformPathsTests.swift` and the
  new portability suites, which belonged to no scope before and so were gated by
  nothing on macOS.
- `scripts/kagami-floors.sh` enforces every `expected_test_min` floor in
  `.kagami/scopes.override.toml` on Linux CI. The Linux pipeline previously ran a
  bare `swift test`, which is green whether 35 tests ran or 3 — a gate that could
  not fail. The script READS the registry rather than restating it, so a floor
  raised in the TOML is enforced on the next run with no second copy to drift.
  kagami stays the macOS entry point: its `Package.swift` declares
  `platforms: [.macOS(.v14)]` and cannot build in the CI container.
- `LockedBox` and an internal `PipeDrain` actor — the one documented home for
  lock-guarded state, replacing hand-rolled `@unchecked Sendable` boxes.

### Changed

- `DetachedProcess.terminate()` and `InteractiveProcess.terminate()` now return
  `ProcessStopOutcome` (`.alreadyExited` / `.graceful` / `.hardTerminated`) so a
  caller that cares whether the child ran its cleanup can ask instead of assuming.
  Both are `@discardableResult`: **existing callers keep compiling unchanged.**
- The kill ladder — graceful request, grace period, escalate — is now ONE shared
  implementation (`stopProcess` / `stopProcessAsync`) instead of three hand-rolled
  copies, one of which wrapped its escalation in `#if canImport(Darwin)` while
  another did not.
- Scratch directories in the test suite come from CoreKitTestSupport's
  `TestScratch` and are removed, asserted by a test that fails if the cleanup is
  skipped. `NSTemporaryDirectory()` call sites: 3 before, 0 now. `CoreKit` is a
  TEST-ONLY dependency; the `ShellKit` library target names no dependency, so a
  consumer links exactly what it linked before.

### Fixed

- `DetachedProcess.terminate()` held its lock across SIGTERM, the 2 s grace AND
  SIGKILL, so a second caller blocked for the whole grace period only to do
  nothing. The latch is now claimed under the lock and the kill runs outside it.
- musl is the Linux target that ships; `v0.6.0` could not reach it.
- A stop reports hard-terminated vs graceful and never mislabels a kill.

### Compatibility

Measured, not asserted: the public surface is **46 declarations before and after**,
with **0 added, 0 removed and 0 changed** apart from the two `@discardableResult`
return types above. `LockedBox` and `PipeDrain` are internal. No consumer needs a
source change.

Concurrency BEHAVIOUR does change — that is the point of the continuation and
pipe-drain fixes — so a consumer with timing-sensitive or cancellation-sensitive
use of `TimedShellExecutor` should exercise it rather than assume parity. That is a
runtime consideration, not a source one.

## 0.6.0 — 2026-11-13

Additive. No existing public API changed, so no consumer needs a source change.

### Fixed

- `DetachedProcess.exitCode()` could hang forever on macOS. It waited with
  `Process.waitUntilExit()` on a GCD worker thread; that call spins the current
  run loop, which a GCD worker does not have. `waitForExit()` now polls
  `isRunning` on Darwin and Windows, as it already polled on Linux. Measured
  before the fix: the `DetachedProcessTests` run sat at 0% CPU for 10 minutes
  and, in another run, 9 h 40 min after the child had exited. After: three
  consecutive runs, 47/47 each.

### Added

- `PlatformPaths` — the path spellings that differ per platform, named once so
  no call site carries a literal: `pathSeparator`, `searchPathSeparator`,
  `isAbsolute(_:)`, `searchPath()`, `executableSuffixes()`.
- `canImport(WinSDK)` branches in `InteractiveProcess`, `PipeReading` and
  `ProcessExit`, plus the `DetachedProcess` and `TimedShellExecutor` call sites
  that reached for POSIX directly. The package previously could not compile on
  Windows at all: every platform branch tested `canImport(Darwin)` or
  `canImport(Glibc)`, and neither module exists there.
  - `Process.forceKill()` names the final escalation step once —
    `SIGKILL` on POSIX, `OpenProcess` + `TerminateProcess` on Windows.
  - `WindowsPipeReader` reads a pipe without blocking via `PeekNamedPipe`,
    which is what lets `PipePump.stop(waiting:)` keep promising that no read is
    in flight when the caller closes the descriptor. Windows has neither
    `poll(2)` for pipes nor `O_NONBLOCK`.
  - `PipePump` uses the Linux thread shape on Windows. A dispatch read source
    is not an option there: libdispatch's Windows port backs those with
    sockets, not anonymous pipes.
  - `ExecutableResolver` resolves through `PATHEXT` on Windows, so `git` finds
    `git.exe`, and reads `PATH` case-insensitively (the Windows environment
    block spells it `Path`, and `ProcessInfo.environment` is an ordinary
    case-sensitive dictionary).
  - `TimedShellExecutor.launchPlan` no longer routes a bare name through
    `/usr/bin/env` on Windows, which has no such binary; it resolves the name
    instead. POSIX behaviour is byte-for-byte unchanged.

### Platform status

| Platform | State |
|---|---|
| macOS | proven — `kagami test --scope ShellKitTests --strict` |
| Linux | proven — `.woodpecker/linux-build.yml`, build and full suite |
| Windows | **NOT SUPPORTED YET.** The branches exist and are marked `// STATUS: compiles by inspection, unproven on Windows`. No Windows toolchain has compiled them and no test has run on Windows. `.woodpecker/windows-build.yml` is committed but dormant: it needs an agent labelled `platform: windows/amd64`, and none is registered. Backlog afb8cd83. |

Two Windows gaps are documented in code rather than worked around:

1. `forceKill()` terminates the child, not its tree. A tree kill needs the
   child assigned to a Job Object at creation time, and Foundation's `Process`
   owns the spawn and exposes no hook for it.
2. The pipe reader assumes `_get_osfhandle` round-trips the descriptor that
   swift-corelibs-foundation produced from its HANDLE through
   `_open_osfhandle`. That assumption is unverified.

### Changed

- The short blocking waits in the teardown loops are `Thread.sleep` rather than
  `usleep`, which has no Windows equivalent. Same durations, same behaviour.
