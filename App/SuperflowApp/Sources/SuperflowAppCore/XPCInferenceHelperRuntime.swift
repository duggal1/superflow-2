import Foundation
import SuperflowInferenceHelperProtocol
import SuperflowKernel
import SuperflowLLMCore
import SuperflowPorts

/// Runs llama.cpp in the embedded helper process so inference failures do not
/// terminate the menu-bar app or its active recording session.
public actor XPCInferenceHelperRuntime: LlamaRuntime {
    private let serviceName: String
    private var connection: NSXPCConnection?
    private var modelURL: URL?
    /// Compute the model was last requested on, so a dropped connection
    /// reconnects with the same placement instead of reverting to the default.
    private var compute: ModelCompute = .gpu
    private var ready = false
    private var loading: (id: UUID, task: Task<Void, any Error>)?

    public init(serviceName: String = "com.superflow.app.InferenceHelper") {
        self.serviceName = serviceName
    }

    public func load(modelURL: URL, compute: ModelCompute) async throws {
        if let loading {
            try await loading.task.value
            if self.loading?.id == loading.id { self.loading = nil }
        }
        if self.modelURL == modelURL, self.compute == compute, ready { return }
        ready = false
        self.modelURL = modelURL
        self.compute = compute
        try await ensureLoaded()
    }

    public func countTokens(_ text: String) async -> Int? {
        do {
            try await ensureLoaded()
            let reply: Int = try await request { proxy, finish in
                proxy.countTokens(in: text) { count, error in
                    if let error {
                        finish(.failure(.helper(error)))
                    } else {
                        finish(.success(count))
                    }
                }
            }
            return reply
        } catch {
            return nil
        }
    }

    public func complete(prompt: String, maxTokens: Int) async throws -> String {
        try await completion(prompt: prompt, maxTokens: maxTokens, deadlineMs: 30_000).text
    }

    public func completion(prompt: String, maxTokens: Int, deadlineMs: Int) async throws -> LlamaCompletion {
        try await ensureLoaded()
        let interactive = CleanPriority.current == .interactive
        // One inference attempt per chunk. Reconnecting and replaying a failed
        // completion made the same dictation unpredictably slow. The caller
        // preserves raw ASR text if the helper fails instead of silently retrying.
        return try await request { proxy, finish in
            proxy.complete(prompt: prompt, maxTokens: maxTokens, deadlineMs: deadlineMs,
                           interactive: interactive) { text, generatedTokens, hitTokenCap, prefill, generation, error in
                if let error {
                    finish(.failure(.helper(error)))
                } else if let text {
                    finish(.success(LlamaCompletion(text: text,
                                                   generatedTokens: generatedTokens >= 0 ? generatedTokens : nil,
                                                   hitTokenCap: hitTokenCap,
                                                   prefillMs: prefill >= 0 ? prefill : nil,
                                                   generationMs: generation >= 0 ? generation : nil)))
                } else {
                    finish(.failure(.helper("The inference helper returned no text.")))
                }
            }
        }
    }

    private func ensureLoaded() async throws {
        if ready { return }
        if let loading { try await loading.task.value; return }
        guard let modelURL else { throw XPCInferenceError.helper("No S1 model configured.") }
        let id = UUID()
        let task = Task { try await connectAndLoad(modelURL) }
        loading = (id, task)
        defer { if loading?.id == id { loading = nil } }
        try await task.value
    }

    private func connectAndLoad(_ modelURL: URL) async throws {
        ready = false
        invalidateConnection()

        let version: String = try await request { proxy, finish in
            proxy.ping { finish(.success($0)) }
        }
        guard version == InferenceHelperProtocolVersion.current else {
            invalidateConnection()
            throw XPCInferenceError.incompatibleVersion(version)
        }

        let loaded: ModelLoadReply = try await request { proxy, finish in
            proxy.prepareModel(atPath: modelURL.path, gpu: compute == .gpu) { success, message in
                finish(.success(ModelLoadReply(success: success, message: message)))
            }
        }
        guard loaded.success else {
            invalidateConnection()
            throw XPCInferenceError.helper(loaded.message ?? "The inference helper could not load the model.")
        }
        ready = true
    }

    private func request<Value: Sendable>(
        _ operation: (InferenceHelperProtocol, @escaping (Result<Value, XPCInferenceError>) -> Void) -> Void
    ) async throws -> Value {
        let connection = getConnection()
        do {
            return try await withCheckedThrowingContinuation { continuation in
            let reply = XPCReply<Value>(continuation)
            let remote = connection.remoteObjectProxyWithErrorHandler { error in
                reply.fail(String(describing: error))
            }
            guard let proxy = remote as? InferenceHelperProtocol else {
                reply.fail("The inference helper does not implement its XPC protocol.")
                return
            }
            operation(proxy) { result in reply.resolve(result) }
            }
        } catch let error as XPCInferenceError {
            if case .connection = error, self.connection === connection { invalidateConnection() }
            throw error
        }
    }

    private func getConnection() -> NSXPCConnection {
        if let connection { return connection }
        let newConnection = NSXPCConnection(serviceName: serviceName)
        newConnection.remoteObjectInterface = NSXPCInterface(with: InferenceHelperProtocol.self)
        newConnection.resume()
        connection = newConnection
        return newConnection
    }

    private func invalidateConnection() {
        connection?.invalidate()
        connection = nil
        ready = false
    }
}

private struct ModelLoadReply: Sendable {
    let success: Bool
    let message: String?
}

private enum XPCInferenceError: Error, LocalizedError, Sendable {
    case connection(String)
    case helper(String)
    case incompatibleVersion(String)

    var errorDescription: String? {
        switch self {
        case .connection(let message): "Inference helper connection failed: \(message)"
        case .helper(let message): message
        case .incompatibleVersion(let version):
            "Inference helper protocol \(version) is incompatible; expected \(InferenceHelperProtocolVersion.current)."
        }
    }
}

private final class XPCReply<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Value, XPCInferenceError>?

    init(_ continuation: CheckedContinuation<Value, XPCInferenceError>) {
        self.continuation = continuation
    }

    func resolve(_ result: Result<Value, XPCInferenceError>) {
        lock.lock()
        let continuation = self.continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(with: result)
    }

    func fail(_ message: String) {
        resolve(.failure(.connection(message)))
    }
}
