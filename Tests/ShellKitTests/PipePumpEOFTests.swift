import CoreKit
import Foundation
import Testing
@testable import ShellKit

@Suite("PipePump — end of file ends the pump once, then it goes quiet")
struct PipePumpEOFTests {

    @Test("after EOF, onEnd fires exactly once and the handler stops firing")
    func eofEndsOnceAndGoesQuiet() throws {
        let pipe = Pipe()
        let ends = LockedState(0)
        let chunks = LockedState(0)
        let pump = PipePump(
            handle: pipe.fileHandleForReading,
            onChunk: { _ in chunks.withLock { $0 += 1 } },
            onEnd: { ends.withLock { $0 += 1 } }
        )
        pump.start()
        pipe.fileHandleForWriting.write(Data("payload".utf8))
        try pipe.fileHandleForWriting.close()
        Thread.sleep(forTimeInterval: 0.5)
        #expect(chunks.withLock { $0 } >= 1)
        #expect(ends.withLock { $0 } == 1)
        pump.stop(waiting: false)
    }
}
