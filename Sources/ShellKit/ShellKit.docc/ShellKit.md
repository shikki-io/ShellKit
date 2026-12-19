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

### Terminal signals

- ``TerminalSignal``

### Limiting concurrency

- ``AsyncSemaphore``
