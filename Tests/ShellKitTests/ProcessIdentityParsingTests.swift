import Foundation
import Testing
@testable import ShellKit

/// The Linux half of `ProcessIdentity.startTime(of:)` is two pure parsers over `/proc` text, so they are tested here on every platform:
/// the Linux CI runs the real read through `ProcessLedgerTests`, and this suite is what fails first, with a readable reason, when a parse is wrong.
@Suite("ProcessIdentity reads a start time out of /proc text")
struct ProcessIdentityParsingTests {

    /// Field 22 of a real `/proc/<pid>/stat` line is 123456 ticks. Fields 3 onward follow the command name; index 19 after it is field 22.
    private func stat(command: String, startTicks: Int) -> String {
        let afterName = ["S", "1", "1", "1", "0", "-1", "4194560", "100", "0", "0", "0", "1", "2", "0", "0", "20", "0", "1", "0", "\(startTicks)", "9999"]
        return "4242 (\(command)) " + afterName.joined(separator: " ")
    }

    @Test("the start time is the boot time plus field 22 over the tick rate")
    func startTimeIsBootPlusTicks() {
        #expect(ProcessIdentity.startTime(procPidStat: stat(command: "sleep", startTicks: 123_456), bootTime: 1_700_000_000, ticksPerSecond: 100) == 1_700_001_234.56)
    }

    @Test("a command name holding spaces and parentheses does not shift the fields")
    func commandNameWithSpacesAndParentheses() {
        let plain = ProcessIdentity.startTime(procPidStat: stat(command: "sleep", startTicks: 500), bootTime: 0, ticksPerSecond: 100)
        let awkward = ProcessIdentity.startTime(procPidStat: stat(command: "a b) (c d", startTicks: 500), bootTime: 0, ticksPerSecond: 100)
        #expect(plain == 5)
        #expect(awkward == plain, "the fields are counted after the LAST closing parenthesis")
    }

    @Test("a stat line that is cut short, or a zero tick rate, is unknown, never zero")
    func malformedIsNil() {
        #expect(ProcessIdentity.startTime(procPidStat: "4242 (sleep) S 1 1 1", bootTime: 0, ticksPerSecond: 100) == nil)
        #expect(ProcessIdentity.startTime(procPidStat: "no parenthesis at all", bootTime: 0, ticksPerSecond: 100) == nil)
        #expect(ProcessIdentity.startTime(procPidStat: stat(command: "sleep", startTicks: 500), bootTime: 0, ticksPerSecond: 0) == nil)
        #expect(ProcessIdentity.startTime(procPidStat: stat(command: "sleep", startTicks: -1).replacingOccurrences(of: "-1 9999", with: "x 9999"), bootTime: 0, ticksPerSecond: 100) == nil)
    }

    @Test("the boot time is the btime line of /proc/stat, wherever it sits")
    func bootTimeIsTheBtimeLine() {
        let procStat = "cpu  1 2 3 4\ncpu0 1 2 3 4\nintr 99\nctxt 5\nbtime 1700000000\nprocesses 77\n"
        #expect(ProcessIdentity.bootTime(procStat: procStat) == 1_700_000_000)
        #expect(ProcessIdentity.bootTime(procStat: "cpu 1 2 3 4\nprocesses 77\n") == nil, "no btime line: unknown")
        #expect(ProcessIdentity.bootTime(procStat: "btime soon\n") == nil)
    }

    @Test("this process has a start time, and a pid that does not exist has none")
    func realReadAgreesWithTheOS() {
        #expect(ProcessIdentity.startTime(of: getpid()) != nil)
        #expect(ProcessIdentity.startTime(of: Int32.max) == nil)
    }
}
