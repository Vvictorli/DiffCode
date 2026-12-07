import XCTest
@testable import DifKit

final class GitProcessTests: XCTestCase {
    func testConcurrentRepositoryRefreshesComplete() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        _ = try await Git.run(["init", "-q", "-b", "main"], in: repo)

        let completed = expectation(description: "All repository refreshes finish")
        completed.expectedFulfillmentCount = 96
        let tasks = (0..<completed.expectedFulfillmentCount).map { _ in
            Task {
                do {
                    let status = try await Git.status(in: repo)
                    XCTAssertEqual(status.branch, "main")
                } catch {
                    XCTFail("Git status failed: \(error)")
                }
                completed.fulfill()
            }
        }
        await fulfillment(of: [completed], timeout: 15)
        tasks.forEach { $0.cancel() }
    }
}
