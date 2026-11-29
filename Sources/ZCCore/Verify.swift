import Foundation

/// The verify page's server, as far as it can be written without a socket: what a request gets
/// as its answer, and what a posted result says. The macOS layer only moves bytes.
///
/// Rules (the same ones ci/beacon.py follows for the tests): loopback only; a random token in the
/// path; the Host header must name this server; a POST must come from the page's own origin; no
/// CORS headers; nothing is cacheable; one result per token, of at most 4 KB. The page is never
/// told the expected zone — it reports what it sees and the app does the comparing.
public struct VerifySite: Equatable, Sendable {
    public var token: String
    /// The token of the frame's port. The frame is fetched from the name "localhost", and a name
    /// need not end at this server (somebody else on the Mac can listen on the other loopback
    /// address of the same port), so what goes there is not the token that delivers the result.
    public var frameToken: String
    public var mainPort: Int
    /// A second port for the cross-origin frame, reached as "localhost" so that its origin differs.
    public var altPort: Int
    public var page: Data

    public init(token: String, frameToken: String, mainPort: Int, altPort: Int, page: Data) {
        self.token = token
        self.frameToken = frameToken
        self.mainPort = mainPort
        self.altPort = altPort
        self.page = page
    }

    /// 128 random bits, as hex.
    public static func makeToken() -> String {
        var generator = SystemRandomNumberGenerator()
        return (0..<16).map { _ in String(format: "%02x", UInt8.random(in: 0...255, using: &generator)) }.joined()
    }

    /// The address to open. `lastModified` is the instant the page's Last-Modified header will carry.
    public func pageURL(run: String, lastModified: Int) -> String {
        var components = URLComponents()
        components.scheme = "http"
        components.host = "127.0.0.1"
        components.port = mainPort
        components.path = "/\(token)/"
        components.queryItems = [URLQueryItem(name: "run", value: run), URLQueryItem(name: "alt", value: String(altPort)),
                                 URLQueryItem(name: "ft", value: frameToken),
                                 URLQueryItem(name: "lm", value: String(lastModified))]
        return components.string ?? ""
    }
}

public enum VerifyRole: Sendable {
    /// Serves the page, its scripts, and takes the result.
    case main
    /// Serves only the cross-origin frame.
    case alt
}

public struct VerifyReply: Equatable, Sendable {
    public var response: Data
    /// The posted result, when this request delivered one.
    public var result: Data?
    /// What happened, for the log. Never contains anything the request sent beyond its method.
    public var note: String
}

public enum VerifyHTTP {
    public static let maxRequestBytes = 16 * 1024
    public static let maxResultBytes = 4096

    // Fixed strings, byte for byte what ci/beacon.py serves.
    static let workerJS = "function z(){return{zone:Intl.DateTimeFormat().resolvedOptions().timeZone,"
        + "offsetMinutes:new Date().getTimezoneOffset()}}\n"
        + "if(typeof onconnect!=='undefined'&&typeof SharedWorkerGlobalScope!=='undefined'){"
        + "onconnect=function(e){e.ports[0].postMessage(z())}}else{postMessage(z())}\n"
    static let serviceWorkerJS = "self.addEventListener('install',function(e){self.skipWaiting()});\n"
        + "self.addEventListener('activate',function(e){e.waitUntil(self.clients.claim())});\n"
        + "self.addEventListener('message',function(e){if(e.ports&&e.ports[0]){e.ports[0].postMessage({"
        + "zone:Intl.DateTimeFormat().resolvedOptions().timeZone,offsetMinutes:new Date().getTimezoneOffset()})}});\n"
    static let frameHTML = "<!doctype html><meta charset=utf-8><script>"
        + "parent.postMessage({zcFrame:true,zone:Intl.DateTimeFormat().resolvedOptions().timeZone,"
        + "offsetMinutes:new Date().getTimezoneOffset()},'*');</script>"

    public enum Progress: Equatable {
        /// More bytes are needed.
        case incomplete
        case complete
        /// Too large or not HTTP: answer with an error and close.
        case invalid
    }

    /// Whether the bytes read so far are a whole request (headers, and the body its Content-Length announces).
    public static func progress(of bytes: Data) -> Progress {
        guard bytes.count <= maxRequestBytes else { return .invalid }
        guard let headerEnd = bytes.range(of: Data("\r\n\r\n".utf8)) else {
            return bytes.count == maxRequestBytes ? .invalid : .incomplete
        }
        guard let head = parseHead(bytes[bytes.startIndex..<headerEnd.lowerBound]) else { return .invalid }
        let bodyCount = bytes.distance(from: headerEnd.upperBound, to: bytes.endIndex)
        if head.method == "POST" {
            guard let length = head.headers["content-length"].flatMap({ Int($0) }), length >= 0, length <= maxResultBytes else { return .invalid }
            return bodyCount >= length ? .complete : .incomplete
        }
        return .complete
    }

    struct Head {
        var method: String
        var target: String
        var headers: [String: String]
    }

    static func parseHead(_ bytes: Data) -> Head? {
        guard let text = String(data: bytes, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return nil }
        let request = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
        guard request.count == 3, request[2].hasPrefix("HTTP/1.") else { return nil }
        var headers: [String: String] = [:]
        for line in lines where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { return nil }
            let name = line[..<colon].lowercased()
            // A header given twice is a request we do not try to interpret.
            guard headers[name] == nil else { return nil }
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        return Head(method: String(request[0]), target: String(request[1]), headers: headers)
    }

    static func response(_ status: Int, _ reason: String, type: String? = nil, body: Data = Data(), extra: [(String, String)] = []) -> Data {
        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        if let type = type { head += "Content-Type: \(type)\r\n" }
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Referrer-Policy: no-referrer\r\n"
        head += "X-Content-Type-Options: nosniff\r\n"
        for (name, value) in extra { head += "\(name): \(value)\r\n" }
        head += "Connection: close\r\n\r\n"
        var out = Data(head.utf8)
        out.append(body)
        return out
    }

    private static func refuse(_ status: Int, _ reason: String, _ note: String) -> VerifyReply {
        VerifyReply(response: response(status, reason), result: nil, note: note)
    }

    static func httpDate(_ seconds: Int) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "GMT")
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        return formatter.string(from: Date(timeIntervalSince1970: TimeInterval(seconds)))
    }

    /// The answer to one whole request. `resultTaken` says that this token has already delivered its result.
    public static func reply(to request: Data, role: VerifyRole, site: VerifySite, resultTaken: Bool) -> VerifyReply {
        guard progress(of: request) == .complete, let headerEnd = request.range(of: Data("\r\n\r\n".utf8)),
              let head = parseHead(request[request.startIndex..<headerEnd.lowerBound]) else {
            return refuse(400, "Bad Request", "rejected: not a request")
        }
        let expectedHost = role == .main ? "127.0.0.1:\(site.mainPort)" : "localhost:\(site.altPort)"
        guard head.headers["host"] == expectedHost else { return refuse(403, "Forbidden", "rejected: host") }
        guard let components = URLComponents(string: "http://x" + head.target) else { return refuse(400, "Bad Request", "rejected: target") }
        let prefix = "/\(role == .main ? site.token : site.frameToken)/"
        // Compare the path as it was sent: an encoded slash must not get past the token.
        let rawPath = head.target.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard rawPath.hasPrefix(prefix) else { return refuse(404, "Not Found", "rejected: token") }
        let rest = String(rawPath.dropFirst(prefix.count))
        let query = Dictionary((components.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })

        switch (head.method, role) {
        case ("GET", .alt):
            guard rest == "frame.html" else { return refuse(404, "Not Found", "rejected: path") }
            return VerifyReply(response: response(200, "OK", type: "text/html; charset=utf-8", body: Data(frameHTML.utf8)), result: nil, note: "frame")

        case ("GET", .main):
            if rest.isEmpty {
                var extra = [("Content-Security-Policy",
                              "default-src 'self'; script-src 'self' 'unsafe-inline' blob:; worker-src 'self' blob:; "
                              + "style-src 'unsafe-inline'; frame-src http://localhost:\(site.altPort); connect-src 'self'")]
                if let instant = query["lm"].flatMap({ Int($0) }), instant > 0 { extra.append(("Last-Modified", httpDate(instant))) }
                return VerifyReply(response: response(200, "OK", type: "text/html; charset=utf-8", body: site.page, extra: extra),
                                   result: nil, note: "page")
            }
            if rest == "w.js" {
                return VerifyReply(response: response(200, "OK", type: "text/javascript; charset=utf-8", body: Data(workerJS.utf8)), result: nil, note: "worker")
            }
            if rest == "sw.js" {
                return VerifyReply(response: response(200, "OK", type: "text/javascript; charset=utf-8", body: Data(serviceWorkerJS.utf8)),
                                   result: nil, note: "service worker")
            }
            if rest.hasPrefix("t/") { return VerifyReply(response: response(204, "No Content"), result: nil, note: "beacon") }
            return refuse(404, "Not Found", "rejected: path")

        case ("POST", .main):
            guard rest == "result" else { return refuse(404, "Not Found", "rejected: path") }
            guard head.headers["origin"] == "http://127.0.0.1:\(site.mainPort)" else { return refuse(403, "Forbidden", "rejected: origin") }
            guard !resultTaken else { return refuse(409, "Conflict", "rejected: a result was already taken") }
            guard let length = head.headers["content-length"].flatMap({ Int($0) }), length > 0, length <= maxResultBytes else {
                return refuse(413, "Payload Too Large", "rejected: size")
            }
            let body = request[headerEnd.upperBound...].prefix(length)
            guard (try? JSONSerialization.jsonObject(with: Data(body))) is [String: Any] else {
                return refuse(400, "Bad Request", "rejected: not a JSON object")
            }
            return VerifyReply(response: response(204, "No Content", extra: [("Clear-Site-Data", "\"storage\"")]), result: Data(body), note: "result")

        default:
            return refuse(405, "Method Not Allowed", "rejected: method")
        }
    }
}

/// What the verify page posted. Every channel is optional: a browser may not support it, and a
/// page-level override may have got in the way.
public struct VerifyObservation: Equatable, Decodable, Sendable {
    public struct Channel: Equatable, Decodable, Sendable {
        public var zone: String?
        public var offsetMinutes: Int?
    }
    public struct Workers: Equatable, Decodable, Sendable {
        public var dedicated: Channel?
        public var blob: Channel?
        public var shared: Channel?
        public var service: Channel?
    }
    public struct Native: Equatable, Decodable, Sendable {
        /// The engine's own zone offset, derived from document.lastModified: no page-level override reaches it.
        public var lastModifiedOffsetMinutes: Int?
    }

    public var early: Channel?
    public var main: Channel?
    public var frame: Channel?
    public var workers: Workers?
    public var native: Native?

    public static func decode(_ data: Data) -> VerifyObservation? {
        try? JSONDecoder().decode(VerifyObservation.self, from: data)
    }

    /// The channels that reported a zone, by name.
    public var channels: [(name: String, channel: Channel)] {
        var out: [(String, Channel)] = []
        func add(_ name: String, _ channel: Channel?) {
            if let channel = channel, channel.zone != nil { out.append((name, channel)) }
        }
        add("first-script", early)
        add("main", main)
        add("worker", workers?.dedicated)
        add("blob-worker", workers?.blob)
        add("shared-worker", workers?.shared)
        add("service-worker", workers?.service)
        add("frame", frame)
        return out
    }
}

public enum VerifyEvaluator {
    /// Judges one browser: the engine's own channel must show the target zone, and no channel may
    /// show the real one. A channel that shows some third zone is a page-level override by an
    /// extension; that is reported, not counted against the tool.
    public static func browserCheck(name: String, result: Data?, target: ZoneID, targetOffsetSeconds: Int, real: ZoneID) -> DoctorCheck {
        guard let data = result, let seen = VerifyObservation.decode(data) else {
            return DoctorCheck(.browser, .inconclusive, facts: ["page=no-result"], subject: name)
        }
        let wantMinutes = -targetOffsetSeconds / 60
        var facts: [String] = []
        var leak = false
        var override = false
        for (channelName, channel) in seen.channels {
            let label = DoctorEvaluator.label(channel.zone, target: target, real: real)
            let offsetOK = channel.offsetMinutes == wantMinutes
            switch label {
            case "target" where offsetOK: break
            case "real": leak = true
            default: override = true
            }
            facts.append("\(channelName)=\(label == "target" && !offsetOK ? "target-name-wrong-offset" : label)")
        }
        let native = seen.native?.lastModifiedOffsetMinutes
        facts.append("native=" + (native == nil ? "none" : native == wantMinutes ? "target" : "not-target"))
        if override && !leak { facts.append("page-level-override-present") }
        guard let nativeOffset = native else {
            return DoctorCheck(.browser, leak ? .fail : .inconclusive, facts: facts, subject: name)
        }
        return DoctorCheck(.browser, nativeOffset == wantMinutes && !leak ? .pass : .fail, facts: facts, subject: name)
    }
}

/// A browser the self-check knows how to start for a look at the verify page.
public struct VerifyBrowser: Equatable, Sendable {
    public enum Kind: Sendable {
        case chromium
        case firefox
        case safari
    }

    public var name: String
    public var bundleID: BundleID
    public var kind: Kind

    public init(name: String, bundleID: BundleID, kind: Kind) {
        self.name = name
        self.bundleID = bundleID
        self.kind = kind
    }

    /// The ones continuous integration has measured (experiment S2).
    public static let all: [VerifyBrowser] = [
        VerifyBrowser(name: "Chrome", bundleID: "com.google.Chrome", kind: .chromium),
        VerifyBrowser(name: "Edge", bundleID: "com.microsoft.edgemac", kind: .chromium),
        VerifyBrowser(name: "Firefox", bundleID: "org.mozilla.firefox", kind: .firefox),
        VerifyBrowser(name: "Safari", bundleID: "com.apple.Safari", kind: .safari),
    ]

    /// Whether the check's instance gets a profile directory of its own, and so can run next to
    /// the browser the user has open. Safari has no such thing: it is only checked while it is not running.
    public var hasOwnProfile: Bool { kind != .safari }

    /// Launch arguments that point the instance at `profile` and keep first-run pages and
    /// questions out of the way. The same ones the experiments used.
    public func arguments(profile: String) -> [String] {
        switch kind {
        case .chromium:
            return ["--user-data-dir=\(profile)", "--no-first-run", "--no-default-browser-check", "--use-mock-keychain",
                    "--disable-search-engine-choice-screen"]
        case .firefox:
            return ["-profile", profile, "-no-remote"]
        case .safari:
            return []
        }
    }

    /// Files to put into the profile directory before the start, by name.
    public var profileFiles: [String: String] {
        guard kind == .firefox else { return [:] }
        let preferences: [(String, String)] = [
            ("browser.aboutwelcome.enabled", "false"),
            ("browser.shell.checkDefaultBrowser", "false"),
            ("browser.startup.homepage_override.mstone", "\"ignore\""),
            ("startup.homepage_welcome_url", "\"\""),
            ("startup.homepage_welcome_url.additional", "\"\""),
            ("datareporting.policy.dataSubmissionPolicyBypassNotification", "true"),
            ("browser.tabs.warnOnClose", "false"),
            ("browser.warnOnQuit", "false"),
        ]
        return ["user.js": preferences.map { "user_pref(\"\($0.0)\", \($0.1));\n" }.joined()]
    }
}
