import Logging
import Testing
@testable import cinevia_server

@Suite struct JournalTests {
    @Test func priorities() {
        #expect(JournalLogHandler.priority(.error) == 3)
        #expect(JournalLogHandler.priority(.warning) == 4)
        #expect(JournalLogHandler.priority(.notice) == 5)
        #expect(JournalLogHandler.priority(.info) == 6)
        #expect(JournalLogHandler.priority(.debug) == 7)
    }

    @Test func lines() {
        #expect(JournalLogHandler.lines(.warning, "Source missing", [:]) == "<4>Source missing\n")
        #expect(JournalLogHandler.lines(.info, "a\nb", ["z": "1", "a": "2"]) == "<6>a\n<6>b a=2 z=1\n")
    }
}
