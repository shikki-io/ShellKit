# From Process() to ShellKit

The raw shapes, the wrapper each becomes, and the five bugs you stop writing.

## Overview

New to the package? <doc:ChoosingAProcessAPI> compares the run shapes side by
side; this page starts from the code you already have.

Every `Process()` in a codebase is one of a handful of shapes. This page maps
each onto its wrapper. The mapping is mechanical, but the reasons are not, and
the reasons are what keep the replacement from being re-hand-rolled six months
later.

What you gain in every case: pipes drained **in parallel** with the wait,
`SIGTERM` → grace → `SIGKILL` instead of a bare `terminate()`, exit detection
that does not race, a deadline you can choose, cancellation that reaches
the child, a stop that reaches its whole process group, and a child that starts
with default signal handling.

## Capture a command's output

```swift
// Before
let process = Process()
process.executableURL = URL(fileURLWithPath: "/bin/echo")
process.arguments = ["hello"]
let pipe = Pipe()
process.standardOutput = pipe
try process.run()
process.waitUntilExit()
let data = pipe.fileHandleForReading.readDataToEndOfFile()
```

<!-- snippet: capturingOutput — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let executor = TimedShellExecutor()
let result = try await executor.run([HostPath.echo, "hello"], timeout: 5)
return result.stdoutString
```

**The bug this shape has.** Reading the pipe after `waitUntilExit()` deadlocks
as soon as the child writes more than the pipe buffer — 64 KiB on macOS. The
child blocks writing, the parent blocks waiting, and neither moves. It works
on small output and hangs in production. ``TimedShellExecutor`` installs the
drain before the spawn, so the bytes are consumed while the wait is happening.

## Stream output as it arrives

```swift
// Before
let pipe = Pipe()
process.standardOutput = pipe
pipe.fileHandleForReading.readabilityHandler = { handle in
    print(String(decoding: handle.availableData, as: UTF8.self))
}
try process.run()
process.waitUntilExit()
```

<!-- snippet: streamingALongBuild — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let executor = TimedShellExecutor()
let lines = LockedState<[String]>([])
let pid = LockedState<Int32?>(nil)

_ = try await executor.runStreaming(
    [HostPath.sh, "-c", "echo configuring; echo compiling; echo linking"],
    deadline: .after(600),
    onStdout: { chunk in
        let text = String(bytes: chunk, encoding: .utf8) ?? ""
        lines.withLock { $0.append(contentsOf: text.split(separator: "\n").map(String.init)) }
    },
    onSpawn: { spawned in pid.withLock { $0 = spawned } }
)

return (lines.withLock { $0 }, pid.withLock { $0 })
```

**The bug this shape has.** The handler is never cleared and the final read is
never drained, so the last chunk can be lost and the handler can fire against a
closed descriptor after exit. The wrapper owns the handler's whole life and
drains what is left after the child is gone.

## Fire and forget

```swift
// Before
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/local/bin/mydaemon")
try process.run()
// no wait, no reap, no stdio decision
```

<!-- snippet: detachedDaemon — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let daemon = try DetachedProcess(
    [HostPath.sh, "-c", "echo started; sleep 30"],
    output: .file(logFile)
)
let pid = daemon.processIdentifier
return (pid, daemon.terminate())
```

**The bug this shape has.** Leaving stdio unset means the child **inherits the
parent's** descriptors. A daemon that outlives its launcher then writes into
whatever that terminal becomes, and holds the descriptor open — which is why a
shell sometimes will not exit after you start a background job. ``DetachedProcess``
forces the decision: ``DetachedOutput/discard`` or ``DetachedOutput/file(_:)``.

## Talk to a long-lived child

```swift
// Before
let inPipe = Pipe(), outPipe = Pipe()
process.standardInput = inPipe
process.standardOutput = outPipe
try process.run()
inPipe.fileHandleForWriting.write("ping\n".data(using: .utf8)!)
let reply = outPipe.fileHandleForReading.availableData
```

<!-- snippet: talkingToAREPL — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let repl = try InteractiveProcess(executablePath: HostPath.cat)
defer { _ = repl.terminate() }

try repl.sendLine("ping")
return repl.readLineString(deadline: Date().addingTimeInterval(5))
```

**The bug this shape has.** Two of them. `availableData` returns whatever has
arrived, which is not necessarily a whole line, so a reader that expects one
message gets half of one. And with no deadline, a child that never answers
hangs the caller forever. ``InteractiveProcess/readLine(deadline:)`` is
line-framed and bounded.

## Give the child the terminal

```swift
// Before
let process = Process()
process.executableURL = URL(fileURLWithPath: "/usr/bin/fzf")
try process.run()           // works by accident: unset stdio is inherited
process.waitUntilExit()
```

<!-- snippet: childOwnsTheTerminal — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let result = try await TerminalProcess.run([HostPath.sh, "-c", "exit 3"])
return result.exitCode
```

**Why this one is not just tidier.** The raw version works, by accident, and
then stops: add a `Pipe()` to capture something and the picker reads EOF
instead of keys. ``TerminalProcess`` states the inheritance in the type, adds
the deadline and the stop ladder, and forwards terminal signals — so Ctrl-C
reaches the child instead of killing its parent out from under it.

## A synchronous caller

```swift
// Before — in a plain main(), with no await available
let process = Process()
// … configure …
try process.run()
process.waitUntilExit()
let code = process.terminationStatus
```

<!-- snippet: synchronousBridge — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let result = try TimedShellExecutor.runBlocking([HostPath.echo, "ready"], timeout: 5)
return result.exitCode
```

This is the one case where the raw shape is nearly right. What you gain is the
drain (so it cannot deadlock on large output) and the deadline. What you must
keep is the context: parking a thread is fine in a synchronous `main`, and a
misuse from `async` code.

## The `/dev/null` stdin rule

**Every captured run gives the child `/dev/null` on stdin unless you pass
`stdin:` explicitly.** That is ``TimedShellExecutor``,
``TimedShellExecutor/runBlocking(_:cwd:env:deadline:stdin:stop:onSpawn:)`` and
``DetachedProcess``. Only ``TerminalProcess`` inherits fd 0, and
``InteractiveProcess`` gives you a pipe to write to.

This is the rule most worth understanding before you fight it, because the
default it replaces is genuinely dangerous.

**What the raw default does.** An unset `standardInput` is *inherited*. So a
captured command — one whose output you are collecting, running somewhere
inside a larger program — holds a live read end of the operator's terminal. If
it ever reads, it consumes keystrokes meant for your program. Two processes
reading one terminal is a race with no winner: input is silently split between
them, and which one gets a given keypress is timing. The symptom is a CLI that
occasionally drops a character, and the cause is a subprocess three layers down
that nobody thought of as interactive.

**Why `/dev/null` and not a closed descriptor.** Closing fd 0 is worse, not
better. A child that opens any file then gets fd 0 for it, and a later write to
what it believes is a fresh descriptor goes to its own stdin. `/dev/null` keeps
the slot occupied and gives a well-defined answer: a read returns 0 bytes, so
`cat` ends, `read` sees EOF, and a tool that prompts gives up instead of
waiting.

**It also makes hangs loud.** A command that unexpectedly wants input fails
immediately on EOF, with a deadline as the backstop, instead of blocking
forever on a terminal nobody is watching — the classic silent CI hang, where a
build waits on a password prompt that no log ever shows.

**When you need the other behaviour, say so.** Pass `stdin:` to write one
`Data` and close; use ``InteractiveProcess`` for a conversation; use
``TerminalProcess`` when the child should genuinely own the keyboard. Each is
explicit at the call site, which is the point: terminal inheritance is a
decision, not a default.

## Finding the executable

`Process` requires an absolute `executableURL`, so raw sites tend to hardcode
`/bin/sh` — which is not where `sh` lives on every platform this package
builds for.

```swift
// Before
process.executableURL = URL(fileURLWithPath: "/bin/sh")
```

<!-- snippet: findingTheExecutable — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let args = [HostPath.sh, "-c", "echo hello"]
let result = try await TimedShellExecutor().run(args, timeout: 5)
return result.stdoutString
```

``HostPath`` is the typed table of host binaries and ``HostPath/absolute(_:)``
composes a platform-correct absolute path from components. An `args[0]` that is
already absolute is exec'd directly; a bare name goes through
``ExecutableResolver``, which follows the platform's own lookup — including
`PATHEXT` on Windows via ``PlatformPaths``.

## A signal state the child can rely on

```swift
// Before
let process = Process()
process.executableURL = URL(fileURLWithPath: "/bin/sh")
process.arguments = ["-c", "trap 'echo trapped' TERM; kill -TERM $$"]
try process.run()
```

<!-- snippet: trappingASignal — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let script = "trap 'echo trapped' TERM; kill -TERM $$; echo after"
let result = try await TimedShellExecutor().run([HostPath.sh, "-c", script], timeout: 5)
return result.stdoutString
```

**The bug this shape has.** On Linux, Foundation's `Process` spawns with
`POSIX_SPAWN_SETPGROUP` and nothing else: no signal-default set and no signal
mask. A parent that ignores `SIGTERM`, or has blocked it, hands that state to
every child, and a shell cannot `trap` a signal that was ignored when it
started, so the handler above never runs. It works on macOS, where the spawn
resets the state, and fails on a Linux agent whose supervisor ignores `SIGTERM`.
Every ShellKit shape resets each ignored signal to its default and clears the
mask around the spawn, so the same script traps on both.

## Where to go next

- Previous: <doc:ChoosingAProcessAPI>, which also covers tracking live children with ``TrackedShellExecutor``.
- Back to <doc:ShellKit>, the overview.

## Topics

### The wrappers

- ``TimedShellExecutor``
- ``DetachedProcess``
- ``InteractiveProcess``
- ``TerminalProcess``

### Paths and lookup

- ``HostPath``
- ``ExecutableResolver``
- ``PlatformPaths``
