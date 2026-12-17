import Logging
import Testing
@testable import filmhort_server

@Suite struct JournalTests {
    @Test func prioritaeten() {
        #expect(JournalLogHandler.prioritaet(.error) == 3)
        #expect(JournalLogHandler.prioritaet(.warning) == 4)
        #expect(JournalLogHandler.prioritaet(.notice) == 5)
        #expect(JournalLogHandler.prioritaet(.info) == 6)
        #expect(JournalLogHandler.prioritaet(.debug) == 7)
    }

    @Test func zeilen() {
        #expect(JournalLogHandler.zeilen(.warning, "Quelle fehlt", [:]) == "<4>Quelle fehlt\n")
        #expect(JournalLogHandler.zeilen(.info, "a\nb", ["z": "1", "a": "2"]) == "<6>a\n<6>b a=2 z=1\n")
    }
}
