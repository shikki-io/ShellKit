import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Writes `data` to the child's stdin and closes it, without blocking the caller.
/// Darwin: a `writeabilityHandler`. Elsewhere: a plain thread, because corelibs
/// runs the handler on its monitor queue and `closeFile()` syncs onto that same
/// queue, which traps.
func feedStdin(_ data: Data, into pipe: Pipe) {
    #if canImport(Darwin)
    pipe.fileHandleForWriting.writeabilityHandler = { handle in
        handle.write(data)
        handle.closeFile()
        handle.writeabilityHandler = nil
    }
    #else
    let writer = pipe.fileHandleForWriting
    Thread.detachNewThread {
        try? writer.write(contentsOf: data)
        try? writer.close()
    }
    #endif
}
