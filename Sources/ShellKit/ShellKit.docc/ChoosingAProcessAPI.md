# Choosing a process API

Six ways to run a child, two options that modify any of them, and the one
wrong turn each is mistaken for.

## Overview

The six run shapes differ on two axes only: **what the child gets for stdin,
stdout and stderr**, and **who waits for it**. Everything else — the spawn,
the parallel drain, the `SIGTERM` → grace → `SIGKILL` ladder, exit detection —
is one shared core. So is the state a child starts in: default signal
dispositions and an empty signal mask, whichever shape spawned it. A parent that
ignores `SIGTERM` does not pass that on, so the child's own `trap` still fires.

Read the table on those two columns first. The last column is the mistake each
one is actually confused for in practice, which is usually more useful than the
description.

## The table

| API | stdin | stdout / stderr | Deadline | Cancellation | Sync or async | Reach for it when | Mistaken for |
|---|---|---|---|---|---|---|---|
| ``TimedShellExecutor/run(_:cwd:env:timeout:stdin:)`` | `/dev/null`, or one `Data` written then closed | captured to `Data`, drained in parallel | `timeout:`, default **10 s** | kills the child | `async` (actor) | you want a command's output and exit code | ``TerminalProcess`` — if the child is a TUI, `/dev/null` stdin makes it see no terminal |
| ``TimedShellExecutor/runStreaming(_:cwd:env:deadline:stdin:stop:onStdout:onStderr:onSpawn:)`` | same | captured **and** delivered to your sink as it arrives; `onSpawn` hands you the pid | ``ShellDeadline`` — `.after(_:)` or `.unbounded` | kills the child | `async` (actor) | a long build or test run you want to show progress for | ``InteractiveProcess`` — a sink is one-way; you cannot answer the child |
| ``TimedShellExecutor/runBlocking(_:cwd:env:deadline:stdin:stop:onSpawn:)`` | same | captured to `Data` | ``ShellDeadline`` | — the thread is parked, there is no task to cancel | **synchronous**, parks the calling thread | a synchronous entry point: a plain `main`, a `deinit`, an AppKit action | ``TimedShellExecutor/run(_:cwd:env:timeout:stdin:)`` — calling this from `async` code parks a cooperative thread |
| ``DetachedProcess`` | `/dev/null`, always | `.discard` or `.file(_:)` — **one sink for both** | none; it is not waited on | not cancellable; it is meant to outlive you | `init` is synchronous, ``DetachedProcess/exitCode()`` is `async` if you choose to wait | a daemon or background job that must survive this process | ``TimedShellExecutor`` — a captured run's deadline would kill the daemon, or the call would never return |
| ``InteractiveProcess`` | a pipe you write lines to, as often as you like | stdout read line by line with a per-read deadline; stderr captured to a 64 KiB ring (``InteractiveProcess/stderrText``) | per `readLine` deadline, not per run | not cancellable; you call ``InteractiveProcess/terminate()`` | synchronous calls on a `Sendable` handle | a REPL, a language server, an MCP peer — anything you hold a conversation with | ``TimedShellExecutor`` with `stdin:` — that writes one `Data` and closes the pipe; there is no second turn |
| ``TerminalProcess/run(_:cwd:env:deadline:attachment:forwardedSignals:stop:onSpawn:)`` | **this process's fd 0** — the operator's keyboard | **this process's fd 1 and 2** — nothing is captured | ``ShellDeadline``, default `.unbounded` | kills the child | `async` | `tmux attach`, `fzf`, an editor, a TUI, anything that draws on the screen | ``DetachedProcess`` — both decline to capture, but detached never waits and has no terminal |

If something else in your program must know which children are alive, run them
through ``TrackedShellExecutor``: see "A child you keep on a ledger" below.

### The two options

Both apply to any ``TimedShellExecutor`` run and to ``TerminalProcess``.

| Option | What it changes | What it does **not** change |
|---|---|---|
| ``ShellDeadline`` | `.after(_:)` sets a limit; `.unbounded` removes it | the parallel drain, the stop ladder, and cancellation all behave identically. `.unbounded` is not "no supervision" — it is "no clock" |
| ``ProcessStopRequest`` | a button the caller can press to end the child mid-run, from a sink or from another task | it is not cancellation: ``ProcessStopRequest/isRequested`` means *the caller asked*, and a cancelled task did not |

## Running a command for its output

The default case, and the one to reach for unless something below applies.

<!-- snippet: capturingOutput — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let executor = TimedShellExecutor()
let result = try await executor.run([HostPath.echo, "hello"], timeout: 5)
return result.stdoutString
```

``ShellCommandResult`` carries `exitCode`, `stdout`, `stderr` and `duration`,
with ``ShellCommandResult/stdoutString`` and
``ShellCommandResult/stderrString`` for the common case. A non-zero exit code
is **returned, not thrown** — only a launch failure or a fired deadline throws
``ShellError``.

The deadline defaults to 10 seconds. That default is a deliberate floor, not a
guess at your command: anything that might legitimately run longer should say
so with ``ShellDeadline``.

## Streaming a long build

When the run is long enough that the operator needs to see it move, take
`onStdout` and let the bytes through as they arrive. They are still captured,
so ``ShellCommandResult`` is complete at the end — the sink is an addition, not
a diversion.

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

Two details worth knowing. The sink closures are `@Sendable` and are called
from the drain, not from your actor, which is why the lines above go into a
`LockedState` rather than a plain array. And `onSpawn` fires once, immediately
after the spawn, with the child's pid — that is the hook for a progress UI that
wants to name the process, or for a supervisor that records it.

## A synchronous bridge

``TimedShellExecutor/runBlocking(_:cwd:env:deadline:stdin:stop:onSpawn:)``
exists for the places where there is no `await` to be had.

<!-- snippet: synchronousBridge — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let result = try TimedShellExecutor.runBlocking([HostPath.echo, "ready"], timeout: 5)
return result.exitCode
```

> Important: It parks the calling thread until the child exits. From `async`
> code that is a misuse: a cooperative-pool thread is a scarce resource and
> parking one can starve unrelated work. If you have an `await`, use
> ``TimedShellExecutor/run(_:cwd:env:timeout:stdin:)``.

## A run with no deadline

Added in 0.11.0, because a bounded run is wrong for a whole class of commands:
model inference, `notarytool --wait`, `swift build`, a package-manager
install. Before it existed, callers hand-rolled `Process()` to escape the
mandatory limit and lost the drain and the stop ladder with it.

<!-- snippet: noDeadline — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let executor = TimedShellExecutor()
let result = try await executor.run([HostPath.sleep, "0.2"], deadline: .unbounded)
return result.exitCode
```

`.unbounded` removes the clock and nothing else. The pipes are still drained in
parallel, the child is still killed if the task is cancelled, and a
``ProcessStopRequest`` still works. What it does mean is that **cancellation
becomes the only way out**, so an unbounded run belongs in a task someone can
cancel.

## Stopping a child mid-stream

When the caller learns from the first bytes that it has what it needs — a
framing header, a byte cap, a daemon's "ready" line.

<!-- snippet: stoppingEarly — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let executor = TimedShellExecutor()
let stop = ProcessStopRequest()

let result = try await executor.runStreaming(
    [HostPath.sh, "-c", "echo header; sleep 30"],
    deadline: .unbounded,
    stop: stop,
    onStdout: { _ in
        stop.stop()
    }
)

return (result.stdoutString, stop.isRequested)
```

``ProcessStopRequest/stop()`` returns immediately and runs the ladder on a
detached task, which is what makes it safe to call from the drain. That has one
consequence worth stating plainly: ``ProcessStopRequest/isRequested`` is set
synchronously, but ``ProcessStopRequest/outcome`` is filled in **after** the
ladder finishes, so it can still be `nil` the instant the run returns. Read it
to log what happened, not to branch on immediately. A `nil` outcome means "no
stop has finished" — never "it stopped cleanly", which is the distinction
``ProcessStopOutcome`` exists to keep.

## When the command really needs a shell

Every API above takes an ARRAY of arguments, and an array needs no quoting: the
words go to the child exactly as written, and no shell ever sees them. That is
the reason to prefer them, and it is why most code here should never quote
anything.

A shell is needed only when the command uses shell syntax — a pipeline, a
redirection, `&&`. Then the whole script is one string, and any value
interpolated into it must be quoted or the shell will read it as syntax:

```swift
let script = "grep -c " + ShellQuoting.singleQuoted(pattern) + " < " + ShellQuoting.singleQuoted(path)
let result = try TimedShellExecutor.runBlocking([HostPath.sh, "-c", script], timeout: 10)
```

Without ``ShellQuoting``, a `pattern` of `$(rm -rf ~)` is not data — it is a
command the shell runs. Quoting is what makes it data again.

## A child that outlives the caller

<!-- snippet: detachedDaemon — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let daemon = try DetachedProcess(
    [HostPath.sh, "-c", "echo started; sleep 30"],
    output: .file(logFile)
)
let pid = daemon.processIdentifier
return (pid, daemon.terminate())
```

``DetachedProcess`` points stdin at `/dev/null` and both output streams at the
**same** sink — ``DetachedOutput/discard`` or ``DetachedOutput/file(_:)``. It
has no deadline because nothing is waiting: the whole point is that returning
from the scope does not reap the child. If you do want to wait, later and by
choice, ``DetachedProcess/exitCode()`` is there; ``DetachedProcess/terminate(grace:)``
runs the same ladder and reports a ``ProcessStopOutcome``.

## A child you talk to

<!-- snippet: talkingToAREPL — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let repl = try InteractiveProcess(executablePath: HostPath.cat)
defer { _ = repl.terminate() }

try repl.sendLine("ping")
return repl.readLineString(deadline: Date().addingTimeInterval(5))
```

``InteractiveProcess`` is the only shape with a *conversation*: three live
pipes, ``InteractiveProcess/sendLine(_:)-(String)`` as often as you need, and
``InteractiveProcess/readLine(deadline:)`` with a deadline **per read** rather
than per run — which is the right shape for a protocol peer, where each
exchange has its own patience. stderr is captured to a 64 KiB ring you can
read at any time with ``InteractiveProcess/stderrText``, so a child that fails
on its third message still tells you why.

## A child that owns the terminal

<!-- snippet: childOwnsTheTerminal — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
let result = try await TerminalProcess.run([HostPath.sh, "-c", "exit 3"])
return result.exitCode
```

The one deliberate inheritance in the package: ``TerminalAttachment/inherited``
hands the child this process's fd 0, 1 and 2. There is no `stdout` on
``TerminalRunResult``, and that absence is the type's statement — the bytes
went to the screen as they were produced.

The deadline defaults to ``ShellDeadline/unbounded``, which is the honest answer
for `tmux attach`: it ends when the operator ends it. Terminal signals are
forwarded while the child holds the terminal, and
``TerminalRunResult/forwardedSignals`` reports which ones **actually** were —
it can be fewer than you asked for, because a signal a platform cannot ignore
cannot be forwarded either.

> Note: A non-zero exit code here is a result, not an error. `fzf` exits 130
> when the operator presses Ctrl-C and 1 when they pick nothing, and both are
> answers the caller needs.

## A child you keep on a ledger

<!-- snippet: trackingChildren — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
actor Ledger: ProcessTracking {
    private(set) var events: [String] = []
    func register(pid: Int32) { events.append("register \(pid)") }
    func unregister(pid: Int32) { events.append("unregister \(pid)") }
}

let ledger = Ledger()
let executor = TrackedShellExecutor(tracker: ledger)
_ = try await executor.run([HostPath.echo, "hello"], cwd: nil, env: nil, timeout: 5, stdin: nil)
return await ledger.events
```

``TrackedShellExecutor`` is a ``ShellExecutorProtocol``, so it drops in where an
executor is already injected. It tells your ``ProcessTracking`` the pid once the
child has launched, and releases it once after the child exits, times out or
fails. A child that never launched is never registered. A `nil` stdin gives the
child `/dev/null`, as everywhere else.

## A child you keep on a persistent ledger

<!-- snippet: keepingALedger — kept identical to DocumentationSnippetTests.swift by DocumentationFenceRatchetTests -->
```swift
struct Forget: ProcessTracking {
    func register(pid: Int32) {}
    func unregister(pid: Int32) {}
}

let ledger = FileProcessLedger(directory: directory)
let executor = TrackedShellExecutor(
    tracker: Forget(),
    ledger: ledger,
    owner: ProcessOwner(lane: "build", spec: "docs"),
    verb: "greet",
    intent: "say hello"
)
_ = try await executor.run([HostPath.echo, "hello"], cwd: nil, env: nil, timeout: 5, stdin: nil)

return try ledger.entries().first
```

``ProcessTracking`` knows which children are alive while your process runs. A
``ProcessLedger`` is the record that outlives it: ``FileProcessLedger`` writes one
JSON file per child into a directory you supply, so a supervisor that was itself
killed can read what was running. ``TrackedShellExecutor`` writes the entry when
the child launches and closes it when the child ends. A ledger that fails to
write never fails the command; the error goes to `onLedgerFailure`.

A ``ProcessLedgerEntry`` carries the pid, the process group, the process start
time, the verb and the command, the working directory, who asked
(``ProcessOwner``: lane, session, flow, spec and wave), the deadline and the
free-text intent. Closing it adds the end time, the exit status when there was
one, and a ``ProcessEndReason``: `exited`, `timedOut`, `cancelled` or `failed`.

Every child leads a process group of its own, so an entry's `pgid` is its `pid`,
including for a child that exits before anyone reads its group: the entry never
records `-1`. A stop signals that whole group, grandchildren included.
``ProcessGroupStopper`` stops the group an entry names, and
``ProcessIdentity/verdict(for:)`` first checks the entry's start time against the
live process, so a pid the system has reused is read as gone and never signalled.
``FileProcessLedger/unreadableEntries()`` lists the files that exist but cannot be
decoded, so a damaged record is reported and not skipped.

## Where to go next

- Previous: <doc:ShellKit>, the overview.
- Next: <doc:MigratingFromProcess>, if you are replacing a `Process()` you already have.

## Topics

### The run shapes

- ``TimedShellExecutor``
- ``DetachedProcess``
- ``InteractiveProcess``
- ``TerminalProcess``

### Tracking live children

- ``TrackedShellExecutor``
- ``ProcessTracking``

### Keeping a ledger

- ``ProcessLedger``
- ``FileProcessLedger``
- ``ProcessLedgerEntry``
- ``ProcessOwner``
- ``ProcessEndReason``
- ``ProcessIdentity``
- ``ProcessGroupStopper``

### The options

- ``ShellDeadline``
- ``ProcessStopRequest``
- ``ProcessStopOutcome``

### Results and errors

- ``ShellCommandResult``
- ``TerminalRunResult``
- ``ShellError``
