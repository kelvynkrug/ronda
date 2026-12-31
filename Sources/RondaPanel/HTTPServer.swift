import Foundation
import Network

struct Request: Sendable, Equatable {
    var method: String
    var path: String
    /// Nomes em minúsculas.
    var headers: [String: String]
    var body = Data()

    static let headLimit = 16 << 10, bodyLimit = 64 << 10

    enum Problem: Error { case malformed }

    /// Lê só o cabeçalho. Recusa o que dois servidores poderiam entender de jeitos diferentes.
    init(head: Data) throws {
        guard let text = String(data: head, encoding: .utf8) else { throw Problem.malformed }
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: false)
        guard first.count == 3, first[1].hasPrefix("/"), first[2] == "HTTP/1.1" else { throw Problem.malformed }
        method = String(first[0])
        path = String(first[1].prefix { $0 != "?" })
        headers = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { throw Problem.malformed }
            let name = line[..<colon]
            guard !name.isEmpty, name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { throw Problem.malformed }
            let key = name.lowercased(), value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.contains(where: { $0.isNewline || $0 == "\0" }) else { throw Problem.malformed }
            if let old = headers[key] {
                guard !Self.single.contains(key) else { throw Problem.malformed }
                headers[key] = old + ", " + value
            } else { headers[key] = value }
        }
        guard headers["transfer-encoding"] == nil else { throw Problem.malformed }
        _ = try bodyLength()
    }

    private static let single: Set<String> = ["host", "content-length", "authorization", "origin", "content-type", "tailscale-user-login"]

    func bodyLength() throws -> Int {
        guard let text = headers["content-length"] else { return 0 }
        guard !text.isEmpty, text.allSatisfy({ ("0"..."9").contains($0) }), let length = Int(text), length <= Self.bodyLimit else { throw Problem.malformed }
        return length
    }
}

struct Response: Sendable {
    enum Body: Sendable { case data(Data), stream(AsyncStream<Data>) }

    var status: Int
    var type = "application/json; charset=utf-8"
    var body = Body.data(Data())

    /// Vale para tudo: nada é guardado no caminho e a página só carrega o que é dela.
    private static let common = [
        "Cache-Control: no-store",
        "Connection: close",
        "Content-Security-Policy: default-src 'none'; script-src 'self'; style-src 'self'; img-src 'self'; connect-src 'self'; manifest-src 'self'; worker-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
        "Cross-Origin-Resource-Policy: same-origin",
        "Referrer-Policy: no-referrer",
        "X-Content-Type-Options: nosniff",
    ]

    private static let reasons = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 421: "Misdirected Request"]

    var head: Data {
        var lines = ["HTTP/1.1 \(status) \(Self.reasons[status] ?? "Error")", "Content-Type: \(type)"] + Self.common
        if case .data(let data) = body { lines.append("Content-Length: \(data.count)") }
        return Data((lines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
    }
}

/// HTTP mínimo, um pedido por conexão, só para o próprio Mac. Quem chega de fora passa pelo Tailscale.
final class HTTPServer: @unchecked Sendable {
    typealias Handler = @Sendable (Request) async -> Response

    private static let connectionLimit = 16
    private let handler: Handler
    private let requestTimeout: Double, streamTimeout: Double
    /// Chamado se a escuta cair depois de pronta.
    private let died: @Sendable () -> Void
    private let queue = DispatchQueue(label: "ronda.painel")
    /// Tudo abaixo só é tocado na fila.
    private var listener: NWListener?
    private var open: [ObjectIdentifier: NWConnection] = [:]

    init(requestTimeout: Double = 10, streamTimeout: Double = 75, died: @escaping @Sendable () -> Void = {}, handler: @escaping Handler) {
        self.requestTimeout = requestTimeout
        self.streamTimeout = streamTimeout
        self.died = died
        self.handler = handler
    }

    /// Devolve a porta em uso. Com `port` 0 o sistema escolhe.
    func start(port: UInt16) async throws -> UInt16 {
        let parameters = NWParameters.tcp
        // Sem o endereço fixo ele escutaria em todas as redes do Mac.
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port) ?? .any)
        parameters.allowLocalEndpointReuse = true
        let listener = try NWListener(using: parameters)
        listener.newConnectionHandler = { [weak self] in self?.accept($0) }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                // Só a fila mexe nela.
                nonisolated(unsafe) var answer: CheckedContinuation<UInt16, any Error>? = continuation
                self.listener?.cancel()
                self.listener = listener
                listener.stateUpdateHandler = { state in
                    switch state {
                    case .ready: answer?.resume(returning: listener.port?.rawValue ?? port); answer = nil
                    case .failed(let error), .waiting(let error):
                        if answer == nil { self.died() }
                        answer?.resume(throwing: error)
                        answer = nil
                        listener.cancel()
                    case .cancelled: answer?.resume(throwing: CancellationError()); answer = nil; listener.stateUpdateHandler = nil
                    default: break
                    }
                }
                listener.start(queue: self.queue)
            }
        }
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
        }
        closeAll()
    }

    /// Derruba na hora quem está conectado, inclusive o fluxo aberto.
    func closeAll() { queue.async { self.open.values.forEach { $0.cancel() } } }

    private func accept(_ connection: NWConnection) {
        guard open.count < Self.connectionLimit else { return connection.cancel() }
        let id = ObjectIdentifier(connection)
        open[id] = connection
        connection.start(queue: queue)
        Task {
            await serve(connection)
            connection.cancel()
            queue.async { self.open[id] = nil }
        }
    }

    private func serve(_ connection: NWConnection) async {
        func cut(after seconds: Double) -> Task<Void, any Error> {
            Task {
                try await Task.sleep(for: .seconds(seconds))
                connection.cancel()
            }
        }
        var limit = cut(after: requestTimeout)
        defer { limit.cancel() }
        let request: Request?
        do { request = try await read(connection) } catch is Request.Problem {
            return await send(Response(status: 400), on: connection)
        } catch { return }
        guard let request else { return }
        let response = await handler(request)
        if case .stream = response.body {
            limit.cancel()
            // Se o outro lado parar de ler, a escrita só se solta com a conexão cortada.
            limit = cut(after: streamTimeout)
        }
        await send(response, on: connection)
    }

    private func read(_ connection: NWConnection) async throws -> Request? {
        var data = Data()
        let end = Data("\r\n\r\n".utf8)
        while true {
            if let found = data.range(of: end) {
                guard found.lowerBound <= Request.headLimit else { throw Request.Problem.malformed }
                var request = try Request(head: data[..<found.lowerBound])
                let length = try request.bodyLength()
                var body = Data(data[found.upperBound...])
                while body.count < length {
                    guard let more = try await connection.chunk() else { return nil }
                    body += more
                }
                // Sobra de bytes seria um segundo pedido na mesma conexão.
                guard body.count == length else { throw Request.Problem.malformed }
                request.body = body
                return request
            }
            guard data.count <= Request.headLimit else { throw Request.Problem.malformed }
            guard let more = try await connection.chunk() else { return nil }
            data += more
        }
    }

    private func send(_ response: Response, on connection: NWConnection) async {
        switch response.body {
        case .data(let data): try? await connection.write(response.head + data, isLast: true)
        case .stream(let stream):
            let writer = Task {
                try await connection.write(response.head)
                for await chunk in stream { try await connection.write(chunk) }
            }
            // Quem fecha do outro lado só aparece na leitura.
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, _, _ in
                writer.cancel()
                connection.cancel()
            }
            _ = await writer.result
        }
    }
}

private extension NWConnection {
    /// `nil` quando o outro lado terminou.
    func chunk() async throws -> Data? {
        try await withCheckedThrowingContinuation { continuation in
            receive(minimumIncompleteLength: 1, maximumLength: 16 << 10) { data, _, _, error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data.flatMap { $0.isEmpty ? nil : $0 }) }
            }
        }
    }

    func write(_ data: Data, isLast: Bool = false) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            send(content: data, contentContext: isLast ? .finalMessage : .defaultMessage, isComplete: isLast, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }
}
