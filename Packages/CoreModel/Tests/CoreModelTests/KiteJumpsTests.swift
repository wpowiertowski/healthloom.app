// KiteJumpsTests.swift (WP-174)

import Foundation
import Testing
@testable import CoreModel

@Suite struct KiteJumpsTests {
    // catches: a jump lost or changed between the watch and the iPhone, or
    // written the way one device's locale does.
    @Test func throughAppleHealth() throws {
        let jumps = try #require(KiteJumps([
            KiteJump(start: 485.7, height: 4.1, airTime: 3.5, distance: 22),
            KiteJump(start: 511.5, height: 3.2, airTime: 2.6, distance: nil),
        ]))
        #expect(KiteJumps(workoutMetadata: jumps.workoutMetadata) == jumps)
        #expect(jumps.workoutMetadata == ["app.healthloom.kite.jumps": "485.7:4.1:3.5:22.0,511.5:3.2:2.6:"])
        let exact = KiteJumps([KiteJump(start: 485.6666, height: 4.06, airTime: 3.449, distance: 21.96)])
        #expect(exact?.workoutMetadata == ["app.healthloom.kite.jumps": "485.7:4.1:3.4:22.0"])
        #expect(jumps.highest == 4.1)
        #expect(jumps.longestAirTime == 3.5)
    }

    // catches: another app's value, or a cut-off one, read as jumps.
    @Test func somethingElse() {
        for text in ["", "4", "1:2:3", "1:2:3:x", "1:2:3:4,", "a:2:3:4"] {
            #expect(KiteJumps(workoutMetadata: ["app.healthloom.kite.jumps": text]) == nil, "\(text)")
        }
        #expect(KiteJumps(workoutMetadata: nil) == nil)
        #expect(KiteJumps([]) == nil)
    }
}
