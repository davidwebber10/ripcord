import Foundation

// One length-delimited HTTP/1 request per local connection. No proxying, upgrades or persistence.
public struct Request: Sendable {
    public static let maxHeader = 8192
    public static let maxBody = 64 * 1024
    public let method: String
    public let path: String
    public let key: String?
    public let body: Data

    public static func parse(_ buffer: Data) throws -> Request? {
        let bad = Failure(400, "bad_http", "Invalid HTTP request.")
        guard let separator = buffer.range(of: Data("\r\n\r\n".utf8)) else {
            if buffer.count > maxHeader { throw bad }
            return nil
        }
        guard separator.lowerBound <= maxHeader,
              let header = String(data: buffer[..<separator.lowerBound], encoding: .ascii) else { throw bad }
        let lines = header.components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ", omittingEmptySubsequences: false)
        guard start.count == 3, ["GET","POST"].contains(start[0]),
              ["HTTP/1.1","HTTP/1.0"].contains(start[2]), start[1].first == "/",
              !start[1].contains("//"), start[1].count <= 160,
              start[1].allSatisfy({ $0.isLetter || $0.isNumber || "/-_".contains($0) }) else { throw bad }
        var headers = [String: String]()
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[0].isEmpty,
                  parts[0].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
                  !parts[1].contains("\r"), !parts[1].contains("\n") else { throw bad }
            let name = parts[0].lowercased()
            guard headers[name] == nil else { throw bad }
            headers[name] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        guard headers["transfer-encoding"] == nil, headers["upgrade"] == nil,
              headers["expect"] == nil, headers["content-encoding"] == nil else { throw bad }
        guard headers["origin"] == nil, headers["sec-fetch-site"] == nil else {
            throw Failure(403, "local_clients_only", "Use the local socket from a trusted application.")
        }
        let length = headers["content-length"] ?? "0"
        guard length.allSatisfy(\.isNumber), let count = Int(length), count >= 0 else { throw bad }
        guard count <= maxBody else { throw Failure(413, "too_large", "Job requests must fit in 64 KB.") }
        if start[0] == "GET" && count != 0 { throw bad }
        if start[0] == "POST" && count > 0 {
            guard headers["content-type"]?.lowercased().split(separator: ";").first == "application/json" else {
                throw Failure(415, "json_required", "Send application/json.")
            }
        }
        if let key = headers["idempotency-key"] {
            guard (1...128).contains(key.count), key.allSatisfy({ $0.isLetter || $0.isNumber || "._-".contains($0) }) else {
                throw Failure(400, "bad_key", "Use 1–128 letters, digits, dots, underscores or hyphens.")
            }
        }
        let body = buffer[separator.upperBound...]
        if body.count < count { return nil }
        guard body.count == count else { throw bad }
        return Request(method: String(start[0]), path: String(start[1]), key: headers["idempotency-key"], body: Data(body))
    }
}

public struct Response: Sendable {
    public let status: Int
    public let type: String
    public let body: Data

    public static func json<T: Encodable>(_ value: T, status: Int = 200) -> Response {
        do {
            return Response(status: status, type: "application/json", body: try JSON.encode(value))
        } catch {
            return Response(status: 500, type: "application/json", body: Data("{}".utf8))
        }
    }

    public static func markdown(_ value: String) -> Response {
        Response(status: 200, type: "text/markdown", body: Data(value.utf8))
    }

    public static func error(_ error: any Error) -> Response {
        let issue = error as? Failure ?? Failure(500, "internal", "Ripcord could not finish the operation.")
        return json(issue, status: issue.status)
    }

    public var wire: Data {
        let reason = [200: "OK", 202: "Accepted", 400: "Bad Request", 403: "Forbidden",
                      404: "Not Found", 409: "Conflict", 413: "Content Too Large",
                      415: "Unsupported Media Type", 500: "Internal Server Error",
                      503: "Service Unavailable"][status] ?? "Status"
        var output = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type); charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n".utf8)
        output.append(body)
        return output
    }
}
