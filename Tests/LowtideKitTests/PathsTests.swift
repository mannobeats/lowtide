import Foundation
import Testing
@testable import LowtideKit

@Suite struct PathsTests {
    @Test func onlyTheRealAppUsesTheRealFolder() {
        #expect(Paths.root(environment: [:], bundle: "dev.lowtide.app") == nil)
        #expect(Paths.root(environment: [:], bundle: nil) == nil)
        #expect(Paths.root(environment: [:], bundle: "dev.lowtide.app.test-ng")?.path.hasSuffix("/Library/Developer/Lowtide/home-ng") == true)
        #expect(Paths.root(environment: ["LOWTIDE_HOME": "/tmp/x"], bundle: "dev.lowtide.app.test-ng")?.path == "/tmp/x")
    }
}
