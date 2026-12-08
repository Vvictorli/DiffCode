import XCTest
@testable import DifKit

final class LanguageServerProcessTests: XCTestCase {
    @MainActor
    func testRequestsHandleServerRequestsAndSplitResponses() async throws {
        let connection = try server()
        defer { connection.stop() }
        let data = try await connection.request("echo", parameters: ["text": "你好😀"])
        let result = try DefinitionLocation.response(data)["result"] as? [String: String]
        XCTAssertEqual(["text": "你好😀"], result)
    }

    @MainActor
    func testTimeoutAndCancellationFinishPendingRequests() async throws {
        let connection = try server()
        defer { connection.stop() }
        do {
            _ = try await connection.request("hang", parameters: [:], timeout: 0.05)
            XCTFail("A silent server must time out")
        } catch { XCTAssertTrue(error is LanguageServerError) }
        let task = Task { try await connection.request("hang", parameters: [:]) }
        await Task.yield()
        task.cancel()
        do { _ = try await task.value; XCTFail("Cancelled request must finish") }
        catch { XCTAssertTrue(error is CancellationError) }
        let response = try await connection.request("echo", parameters: ["after": "cancel"])
        XCTAssertNotNil(try DefinitionLocation.response(response)["result"])
    }

    @MainActor
    func testProcessExitFinishesTheRequest() async throws {
        let connection = try server()
        defer { connection.stop() }
        do {
            _ = try await connection.request("die", parameters: [:])
            XCTFail("An exited server cannot answer")
        } catch { XCTAssertTrue(error is LanguageServerError) }
    }

    @MainActor
    private func server() throws -> LSPConnection {
        let script = #"""
        import sys,json
        def send(obj):
            body=json.dumps(obj,ensure_ascii=False).encode()
            packet=b'Content-Length: '+str(len(body)).encode()+b'\r\n\r\n'+body
            for byte in packet:
                sys.stdout.buffer.write(bytes([byte]))
                sys.stdout.buffer.flush()
        def read():
            length=0
            while True:
                line=sys.stdin.buffer.readline()
                if not line: sys.exit(0)
                if line==b'\r\n': break
                if line.lower().startswith(b'content-length:'): length=int(line.split(b':')[1])
            return json.loads(sys.stdin.buffer.read(length))
        while True:
            msg=read()
            if msg.get('method')=='die': sys.exit(1)
            if msg.get('method')!='echo': continue
            send({'jsonrpc':'2.0','id':'config','method':'workspace/configuration','params':{'items':[{}]}})
            reply=read()
            while reply.get('method')=='$/cancelRequest': reply=read()
            assert reply['id']=='config' and reply['result']==[None]
            send({'jsonrpc':'2.0','id':msg['id'],'result':msg['params']})
        """#
        return try LSPConnection(executable: URL(fileURLWithPath: "/usr/bin/python3"),
                                 arguments: ["-u", "-c", script], root: FileManager.default.temporaryDirectory)
    }
}
