import AppKit
import os

/// UI 线程只处理小消息；管道写入排队，语言服务导入项目时不能阻塞窗口。
@MainActor
final class LSPConnection {
    private struct Pending {
        let continuation: CheckedContinuation<Data, Error>
        let deadline: Task<Void, Never>
    }
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private let writes = DispatchQueue(label: "DiffCode.language-server.write")
    private var framer = LSPFramer()
    private var pending: [Int: Pending] = [:]
    private var nextID = 0
    private var stopped = false
    // Foundation 的观察者令牌不是 Sendable；所有访问与销毁都由同一把锁保护。
    private let terminationObserver = OSAllocatedUnfairLock<NSObjectProtocol?>(uncheckedState: nil)
    let root: URL
    var isRunning: Bool { !stopped && process.isRunning }

    init(executable: URL, arguments: [String] = [], root: URL) throws {
        self.root = root
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = root
        process.environment = AppEnvironment.toolEnvironment()
        process.standardInput = input
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            DispatchQueue.main.async { [weak self] in self?.receive(data) }
        }
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor [weak self] in self?.stop() }
        }
        do { try process.run() } catch { stop(); throw error }
        terminationObserver.withLock { token in
            token = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification, object: nil, queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.stop() } }
        }
    }

    deinit {
        output.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        let handle = input.fileHandleForWriting
        writes.async { try? handle.close() }
        if process.isRunning { process.terminate() }
        terminationObserver.withLock { if let observer = $0 { NotificationCenter.default.removeObserver(observer) } }
    }

    func request(_ method: String, parameters: [String: Any], timeout: TimeInterval = 60) async throws -> Data {
        guard isRunning else { throw LanguageServerError.stopped }
        nextID += 1
        let id = nextID
        let message: [String: Any] = ["jsonrpc": "2.0", "id": id, "method": method, "params": parameters]
        let data = try JSONSerialization.data(withJSONObject: message)
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let deadline = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .seconds(timeout)) } catch { return }
                    self?.finish(id, result: .failure(LanguageServerError.timeout))
                    self?.notify("$/cancelRequest", parameters: ["id": id])
                }
                pending[id] = Pending(continuation: continuation, deadline: deadline)
                write(data)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.finish(id, result: .failure(CancellationError()))
                self?.notify("$/cancelRequest", parameters: ["id": id])
            }
        }
    }

    func notify(_ method: String, parameters: [String: Any]) {
        guard isRunning, let data = try? JSONSerialization.data(
            withJSONObject: ["jsonrpc": "2.0", "method": method, "params": parameters]
        ) else { return }
        write(data)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        output.fileHandleForReading.readabilityHandler = nil
        process.terminationHandler = nil
        // 输入按序关闭：不能与后台 write 同时关闭文件描述符。
        let handle = input.fileHandleForWriting
        writes.async { try? handle.close() }
        if process.isRunning { process.terminate() }
        for id in Array(pending.keys) { finish(id, result: .failure(LanguageServerError.stopped)) }
    }

    private func write(_ data: Data) {
        let packet = LSPFramer.packet(data)
        let handle = input.fileHandleForWriting
        writes.async { [weak self] in
            do { try handle.write(contentsOf: packet) }
            catch { Task { @MainActor [weak self] in self?.stop() } }
        }
    }

    private func receive(_ data: Data) {
        guard !stopped else { return }
        guard !data.isEmpty else { stop(); return }
        do {
            for message in try framer.append(data) {
                guard let object = try JSONSerialization.jsonObject(with: message) as? [String: Any] else {
                    throw LanguageServerError.protocolError
                }
                if let method = object["method"] as? String {
                    if let id = object["id"] { answer(id: id, method: method, parameters: object["params"]) }
                } else if let id = object["id"] as? Int { finish(id, result: .success(message)) }
            }
        } catch { stop() }
    }

    private func finish(_ id: Int, result: Result<Data, Error>) {
        guard let request = pending.removeValue(forKey: id) else { return }
        request.deadline.cancel()
        request.continuation.resume(with: result)
    }

    private func answer(id: Any, method: String, parameters: Any?) {
        var result: Any = NSNull()
        switch method {
        case "workspace/configuration":
            let items = (parameters as? [String: Any])?["items"] as? [Any] ?? []
            result = items.map { _ in NSNull() }
        case "workspace/workspaceFolders":
            result = [["uri": root.absoluteString, "name": root.lastPathComponent]]
        case "client/registerCapability", "client/unregisterCapability", "window/workDoneProgress/create": break
        default:
            let error: [String: Any] = ["code": -32601, "message": "Method not supported: \(method)"]
            if let data = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "error": error]) { write(data) }
            return
        }
        if let data = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": result]) { write(data) }
    }
}
