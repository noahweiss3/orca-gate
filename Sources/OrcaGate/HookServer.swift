import Foundation
import GateCore
import Network

/// One held HTTP connection from a Claude/Codex permission hook.
@MainActor
final class HookConnection {
    let id = UUID()
    private let connection: NWConnection
    private var parser = HTTPRequestParser()
    private var sentContinue = false
    private(set) var responded = false
    private(set) var closed = false
    private var onRequest: ((HookConnection, HTTPRequest) -> Void)?
    /// Called once if the client goes away before we responded.
    var onDisconnect: ((HookConnection) -> Void)?

    /// The client's TCP port, used to find the process that sent the hook.
    var clientPort: UInt16? {
        if case let .hostPort(_, port) = connection.endpoint { return port.rawValue }
        return nil
    }

    init(connection: NWConnection, onRequest: @escaping (HookConnection, HTTPRequest) -> Void) {
        self.connection = connection
        self.onRequest = onRequest
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor in self?.handle(state) }
        }
        connection.start(queue: .main)
        receive()
    }

    func respond(status: Int, body: Data) {
        guard !responded, !closed else { return }
        responded = true
        let response = HTTPResponse.make(status: status, body: body)
        connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
            Task { @MainActor in self?.close() }
        })
    }

    func close() {
        guard !closed else { return }
        closed = true
        connection.cancel()
    }

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .failed, .cancelled:
            clientGone()
        default:
            break
        }
    }

    private func clientGone() {
        let wasOpen = !closed
        closed = true
        if wasOpen { connection.cancel() }
        if !responded, onRequest == nil {
            // The request was delivered and is being held: the client left first.
            responded = true
            onDisconnect?(self)
        }
        onDisconnect = nil
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { [weak self] data, _, isComplete, error in
            Task { @MainActor in
                self?.received(data: data, isComplete: isComplete, error: error)
            }
        }
    }

    private func received(data: Data?, isComplete: Bool, error: NWError?) {
        guard !closed else { return }
        if let data, !data.isEmpty {
            if let onRequest {
                switch parser.append(data) {
                case .incomplete:
                    if parser.expectsContinue, !sentContinue {
                        sentContinue = true
                        connection.send(content: HTTPResponse.continueLine, completion: .idempotent)
                    }
                case let .complete(request):
                    self.onRequest = nil
                    onRequest(self, request)
                case let .invalid(reason):
                    self.onRequest = nil
                    Log.error("hook server: bad request: \(reason)")
                    respond(status: 400, body: HTTPResponse.emptyJSON)
                    return
                }
            }
            // Bytes after a complete request are ignored; we keep reading only to notice a hang-up.
        }
        if error != nil || isComplete {
            clientGone()
            return
        }
        receive()
    }
}

/// HTTP server on 127.0.0.1 for permission hooks.
@MainActor
final class HookServer {
    struct Callbacks {
        /// A valid, authorized permission request. The connection is held until
        /// the controller responds or the client disconnects.
        var permission: (PermissionRequest, HookConnection) -> Void
    }

    private(set) var port: UInt16
    private let token: String
    private let callbacks: Callbacks
    private var listener: NWListener?
    private var connections: [UUID: HookConnection] = [:]

    init(port: UInt16, token: String, callbacks: Callbacks) {
        self.port = port
        self.token = token
        self.callbacks = callbacks
    }

    /// Starts listening on the preferred port, or the next free one. Returns the bound port.
    func start() throws -> UInt16 {
        var candidate = port
        for _ in 0..<50 {
            if Self.isPortFree(candidate) {
                try listen(on: candidate)
                port = candidate
                Log.info("hook server listening on 127.0.0.1:\(candidate)")
                return candidate
            }
            Log.info("hook server: port \(candidate) busy, trying next")
            candidate = candidate == UInt16.max ? 1024 : candidate + 1
        }
        throw NSError(domain: "OrcaGate", code: 1, userInfo: [NSLocalizedDescriptionKey: "no free port near \(port)"])
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func listen(on port: UInt16) throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.acceptLocalOnly = true
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw NSError(domain: "OrcaGate", code: 2, userInfo: [NSLocalizedDescriptionKey: "bad port \(port)"])
        }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { state in
            Task { @MainActor in
                switch state {
                case let .failed(error):
                    Log.error("hook server failed: \(error)")
                case let .waiting(error):
                    Log.error("hook server waiting: \(error)")
                default:
                    break
                }
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            Task { @MainActor in self?.accept(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        // Only loopback peers; requiredLocalEndpoint already binds to 127.0.0.1.
        if case let .hostPort(host, _) = connection.endpoint {
            switch host {
            case .ipv4(let address) where address == .loopback: break
            case .ipv6(let address) where address == .loopback: break
            case .name("localhost", _), .name("127.0.0.1", _): break
            default:
                Log.error("hook server: rejected non-loopback peer \(connection.endpoint)")
                connection.cancel()
                return
            }
        }
        let hook = HookConnection(connection: connection) { [weak self] hook, request in
            self?.handle(request, on: hook)
        }
        connections[hook.id] = hook
        hook.start()
        pruneClosed()
    }

    private func pruneClosed() {
        connections = connections.filter { !$0.value.closed }
    }

    private func handle(_ request: HTTPRequest, on hook: HookConnection) {
        let result = route(
            method: request.method, path: request.path, headers: request.headers,
            body: request.body, token: token
        )
        switch result {
        case .unauthorized:
            Log.info("hook server: 401 for \(request.method) \(request.path)")
            hook.respond(status: 401, body: HTTPResponse.emptyJSON)
        case .notFound:
            hook.respond(status: 404, body: HTTPResponse.emptyJSON)
        case .ignored:
            hook.respond(status: 200, body: HTTPResponse.emptyJSON)
        case .permission:
            let parsed = request.path == "/codex/permission"
                ? HookPayload.parseCodex(request.body)
                : HookPayload.parseClaude(request.body)
            guard let permission = parsed else {
                hook.respond(status: 200, body: HTTPResponse.emptyJSON)
                return
            }
            callbacks.permission(permission, hook)
        }
    }

    /// Synchronous bind probe on 127.0.0.1 so we can fall back to the next port.
    static func isPortFree(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}
