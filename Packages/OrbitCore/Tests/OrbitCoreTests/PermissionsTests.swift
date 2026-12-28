import Foundation
import Testing
@testable import OrbitCore

/// A missing file fails to open just like a blocked one, so access would always look off.
@Test func accessProbeFileExists() {
    var info = stat()
    #expect(lstat(Permissions.accessProbePath, &info) == 0)
}
