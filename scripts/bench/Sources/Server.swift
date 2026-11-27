import Foundation
import Network

/// Something a page told the server: that it loaded, what it can see, or a benchmark score.
struct PageEvent {
    let run: String
    /// "load", "engine" and "state" from the test pages; "started" and "result" from Speedometer.
    let kind: String
    let page: String
    let fields: [String: String]
    /// The body of a report, as the JSON object it was sent as.
    let report: [String: Any]
    /// When the server heard it, on the clock `monotonicSeconds()` reads.
    let at: Double
}

/// Everything the pages have said so far. The server writes from its own threads; the benchmark reads.
final class Events {
    private let lock = NSLock()
    private var events: [PageEvent] = []

    func record(_ event: PageEvent) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func all(run: String, kind: String? = nil) -> [PageEvent] {
        lock.lock()
        defer { lock.unlock() }
        return events.filter { $0.run == run && (kind == nil || $0.kind == kind) }
    }

    /// Waits until `condition` holds for the events of `run`. False when the time ran out first.
    func wait(run: String, timeout: Double, until condition: ([PageEvent]) -> Bool) -> Bool {
        let deadline = monotonicSeconds() + timeout
        while true {
            if condition(all(run: run)) { return true }
            if monotonicSeconds() >= deadline { return false }
            Thread.sleep(forTimeInterval: 0.02)
        }
    }
}

struct HTTPRequest {
    let method: String
    let path: String
    let query: [String: String]
    let body: Data

    /// A whole request, or nil while part of it is still on its way.
    init?(parsing data: Data) {
        guard let headEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: data[..<headEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ")
        guard parts.count >= 2 else { return nil }
        var length = 0
        for line in lines.dropFirst() where line.lowercased().hasPrefix("content-length:") {
            length = Int(line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)) ?? 0
        }
        let bodyStart = headEnd.upperBound
        guard data.count - bodyStart >= length else { return nil }
        let components = URLComponents(string: String(parts[1]))
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        self.method = String(parts[0])
        self.path = components?.path ?? String(parts[1])
        self.query = query
        self.body = data.subdata(in: bodyStart..<(bodyStart + length))
    }
}

struct HTTPResponse {
    var status = 200
    var contentType = "text/plain; charset=utf-8"
    var body = Data()
    /// Speedometer's own files may be kept by the browser for the run; nothing else is.
    var cacheControl = "no-store"

    static let noContent = HTTPResponse(status: 204)
    static let notFound = HTTPResponse(status: 404, body: Data("Not found\n".utf8))

    var data: Data {
        let reason = [200: "OK", 204: "No Content", 404: "Not Found", 502: "Bad Gateway"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\nContent-Length: \(body.count)\r\nCache-Control: \(cacheControl)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// The type to serve a file as. An address without an extension is a page: a browser saves to the
/// Downloads folder anything it is sent that it can't show, and nothing here is meant to be saved.
func contentType(forPath path: String) -> String {
    let types = [
        "": "text/html; charset=utf-8", "html": "text/html; charset=utf-8", "js": "text/javascript; charset=utf-8",
        "mjs": "text/javascript; charset=utf-8", "css": "text/css; charset=utf-8", "json": "application/json", "map": "application/json",
        "txt": "text/plain; charset=utf-8", "xml": "application/xml", "jpg": "image/jpeg", "jpeg": "image/jpeg", "png": "image/png",
        "gif": "image/gif", "webp": "image/webp", "svg": "image/svg+xml", "ico": "image/x-icon", "woff": "font/woff", "woff2": "font/woff2",
        "ttf": "font/ttf", "wasm": "application/wasm",
    ]
    return types[(path as NSString).pathExtension.lowercased()] ?? "application/octet-stream"
}

/// The benchmark's web server: the test pages, the notes pages send back, and Speedometer's files.
/// It listens on 127.0.0.1 only, on a port macOS picks.
final class BenchServer {
    let events = Events()
    var speedometer: SpeedometerMirror?
    private(set) var port: UInt16 = 0
    private let pages: URL
    private let listener: NWListener
    private let queue = DispatchQueue(label: "bench.server", attributes: .concurrent)

    init(pages: URL) throws {
        self.pages = pages.standardizedFileURL
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
        parameters.acceptLocalOnly = true
        listener = try NWListener(using: parameters)
    }

    var address: String { "http://127.0.0.1:\(port)" }

    func start() throws {
        let ready = DispatchSemaphore(value: 0)
        var failure: NWError?
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: ready.signal()
            case .failed(let error):
                failure = error
                ready.signal()
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.receive(on: connection, buffer: Data())
        }
        listener.start(queue: queue)
        guard ready.wait(timeout: .now() + 10) == .success, failure == nil, let port = listener.port?.rawValue else {
            throw BenchError("Couldn't start the local web server\(failure.map { ": \($0)" } ?? ".")")
        }
        self.port = port
    }

    func stop() {
        listener.cancel()
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = HTTPRequest(parsing: buffer) {
                let response = self.respond(to: request)
                connection.send(content: response.data, completion: .contentProcessed { _ in connection.cancel() })
            } else if isComplete || error != nil || buffer.count > 4_000_000 {
                connection.cancel()
            } else {
                self.receive(on: connection, buffer: buffer)
            }
        }
    }

    private func respond(to request: HTTPRequest) -> HTTPResponse {
        let now = monotonicSeconds()
        switch request.path {
        case "/beacon":
            let query = request.query
            events.record(PageEvent(run: query["run"] ?? "", kind: query["kind"] ?? "", page: query["page"] ?? "", fields: query, report: [:], at: now))
            return .noContent
        case "/report":
            let report = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            let query = request.query
            events.record(PageEvent(run: query["run"] ?? "", kind: query["kind"] ?? "", page: "speedometer", fields: query, report: report, at: now))
            return .noContent
        case "/favicon.ico":
            return .noContent
        default:
            if request.path.hasPrefix("/pages/") { return page(String(request.path.dropFirst("/pages/".count))) }
            if request.path.hasPrefix("/speedometer/"), let speedometer {
                return speedometer.response(for: String(request.path.dropFirst("/speedometer/".count)))
            }
            return .notFound
        }
    }

    /// A file from the pages folder, and nothing outside it.
    private func page(_ name: String) -> HTTPResponse {
        let file = pages.appendingPathComponent(name).standardizedFileURL
        guard file.path.hasPrefix(pages.path + "/"), let body = try? Data(contentsOf: file) else { return .notFound }
        return HTTPResponse(contentType: contentType(forPath: file.path), body: body)
    }
}

/// Speedometer's files, fetched from browserbench.org the first time each is asked for and kept in
/// a folder, then served from this Mac. One short script is added to its first page, which sends the
/// score back when the run ends (a page on another site can't be read from outside, and Base has no
/// remote-control port to ask through). Nothing about the person or the browser being measured goes
/// to browserbench.org: the requests are plain downloads made by this tool.
final class SpeedometerMirror {
    /// The run the next page served belongs to; the added script sends it back with the score.
    var run = ""
    private let source: URL
    private let cache: URL
    private let lock = NSLock()
    private var failures: [String] = []
    /// No cookies and nothing kept between requests.
    private let session = URLSession(configuration: .ephemeral)

    init(source: URL, cache: URL) {
        self.source = source
        self.cache = cache.standardizedFileURL
    }

    /// Files that couldn't be fetched, for the report: a run with any of these isn't a clean one.
    var failedPaths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return failures
    }

    func response(for path: String) -> HTTPResponse {
        let isEntry = path.isEmpty || path == "index.html"
        // An address ending in a slash is a folder's own page.
        let name = isEntry ? "index.html" : path.hasSuffix("/") ? path + "index.html" : path
        guard var body = file(name) else {
            return HTTPResponse(status: 404, body: Data("\(path) isn't part of \(source.absoluteString), or couldn't be fetched\n".utf8))
        }
        if isEntry {
            let addition = "<script>window.benchRun = \"\(run)\";</script><script src=\"/pages/speedometer-reporter.js\"></script></head>"
            body = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: "</head>", with: addition).utf8)
        }
        return HTTPResponse(contentType: contentType(forPath: name), body: body, cacheControl: isEntry ? "no-store" : "max-age=3600")
    }

    /// The file from the folder, or from browserbench.org (and then kept) when it isn't there yet.
    private func file(_ path: String) -> Data? {
        let local = cache.appendingPathComponent(path).standardizedFileURL
        guard local.path.hasPrefix(cache.path + "/") else { return nil }
        if let kept = try? Data(contentsOf: local) { return kept }
        guard let remote = URL(string: path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path, relativeTo: source),
              let fetched = fetch(remote, path: path) else { return nil }
        try? FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fetched.write(to: local, options: .atomic)
        return fetched
    }

    /// Downloads one file. A file the site doesn't have is simply missing (nil); anything else that
    /// goes wrong, the network being down for one, is also noted in `failedPaths`.
    private func fetch(_ url: URL, path: String) -> Data? {
        var request = URLRequest(url: url, timeoutInterval: 30)
        // A name that says what this is, and a language, so nothing of the person's own is sent.
        request.setValue("local-mirror/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        let done = DispatchSemaphore(value: 0)
        var result: Data?
        var status = 0
        let task = session.dataTask(with: request) { data, response, _ in
            status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { result = data }
            done.signal()
        }
        task.resume()
        done.wait()
        if result == nil, status != 404 {
            lock.lock()
            failures.append(path)
            lock.unlock()
        }
        return result
    }
}
