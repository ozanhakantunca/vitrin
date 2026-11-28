import Darwin
import Testing
@testable import Vitrin

@Suite struct CLIAcceptFailureTests {
    @Test func onlyAnEmptyQueueEndsTheLoopWithoutAPause() {
        #expect(CLIAcceptFailure(errno: EAGAIN) == .drained)
        #expect(CLIAcceptFailure(errno: EWOULDBLOCK) == .drained)
        // One connection went wrong; the others are still served.
        #expect(CLIAcceptFailure(errno: EINTR) == .retry)
        #expect(CLIAcceptFailure(errno: ECONNABORTED) == .retry)
        // The pending connection keeps the read source firing: these must pause, not spin.
        for code in [EMFILE, ENFILE, ENOBUFS, ENOMEM, EBADF] {
            #expect(CLIAcceptFailure(errno: code) == .backOff)
        }
        #expect(CLIAcceptFailure.backOffMicroseconds >= 100_000)
    }
}
