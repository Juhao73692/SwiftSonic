import CryptoKit
import Foundation

/// An opaque original file. The caller decides which formats it can render.
public struct RawLyricsFile: Decodable, Sendable, Equatable, Identifiable {
    public struct Metadata: Decodable, Sendable, Equatable {
        public let key: String
        public let value: String
    }

    public let lyricsId: String
    public let format: String
    public let size: Int64
    public let hash: String?
    public let label: String?
    public let priority: Int?
    public let primaryLang: String?
    public let langs: [String]?
    public let mediaType: String?
    /// Advisory IANA charset label. The caller may ignore or override it, even when recognized.
    /// SwiftSonic preserves the supplied label and never uses it to validate or decode the bytes.
    public let charset: String?
    public let custom: [Metadata]?

    /// Swift String equality folds canonical Unicode variants, but lyricsId is opaque.
    public var id: Data { Data(lyricsId.utf8) }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id && lhs.format == rhs.format && lhs.size == rhs.size &&
        lhs.hash == rhs.hash && lhs.label == rhs.label && lhs.priority == rhs.priority &&
        lhs.primaryLang == rhs.primaryLang && lhs.langs == rhs.langs &&
        lhs.mediaType == rhs.mediaType && lhs.charset == rhs.charset && lhs.custom == rhs.custom
    }
}

private struct RawLyricsPayload: SubsonicPayload {
    static let payloadKey = "rawLyricsList"
    let lyricsFiles: [RawLyricsFile]
}

public enum RawLyricsError: Error, Sendable {
    case unsupported, invalidDescriptor, invalidResponse, contentChanged
}

extension SwiftSonicClient {
    /// Requires an exact rawLyrics v1 announcement, independently of songLyrics.
    public func getRawLyricsList(id: String) async throws -> [RawLyricsFile] {
        guard try await loadCapabilities().supports(.rawLyrics) else { throw RawLyricsError.unsupported }
        let endpoint = "getRawLyricsList"
        let envelope: SubsonicEnvelope<RawLyricsPayload> =
            try await performDecode(endpoint: endpoint, params: ["id": id])
        guard envelope.status == .ok else { throw RawLyricsError.invalidResponse }
        let files = try unwrapRequired(envelope.payload?.lyricsFiles, endpoint: endpoint)
        var seen = Set<Data>()
        for file in files {
            guard !file.lyricsId.isEmpty, !file.format.isEmpty, file.size >= 0,
                  seen.insert(file.id).inserted else { throw RawLyricsError.invalidDescriptor }
        }
        return files
    }

    /// Returns original bytes only after validating the binary response against the selected descriptor.
    public func getRawLyricsFile(id: String, file: RawLyricsFile) async throws -> Data {
        guard try await loadCapabilities().supports(.rawLyrics) else { throw RawLyricsError.unsupported }
        let endpoint = "getRawLyricsFile"
        var request = try requestBuilder.request(endpoint: endpoint, params: ["id": id, "lyricsId": file.lyricsId])
        request.timeoutInterval = configuration.requestTimeout
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await transport.data(for: request)
        } catch let error as URLError {
            throw SwiftSonicError.network(error)
        }
        if response.mimeType?.lowercased() == "text/xml" {
            let parser = XMLParser(data: data)
            let result = RawLyricsFailure()
            parser.delegate = result
            parser.shouldProcessNamespaces = true
            parser.shouldResolveExternalEntities = false
            if parser.parse(), result.failed, let code = result.code {
                throw SwiftSonicError.api(SubsonicAPIError(
                    code: SubsonicErrorCode(rawValue: code) ?? .unknown,
                    message: result.message, helpURL: nil, endpoint: endpoint, serverHost: configuration.serverURL.host
                ))
            }
        }
        guard response.statusCode == 200 else {
            throw SwiftSonicError.httpError(statusCode: response.statusCode, endpoint: endpoint,
                                           serverHost: configuration.serverURL.host)
        }
        guard response.mimeType?.lowercased() == "application/octet-stream" else {
            throw RawLyricsError.invalidResponse
        }
        guard data.count == file.size else { throw RawLyricsError.contentChanged }
        if let expected = file.hash {
            let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            guard actual == expected else { throw RawLyricsError.contentChanged }
        }
        return data
    }
}

// Binary endpoints return XML failures even for f=json and HTTP 200.
private final class RawLyricsFailure: NSObject, XMLParserDelegate {
    var failed = false
    var code: Int?
    var message = ""

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String]) {
        if elementName == "subsonic-response" {
            failed = attributeDict["status"] == "failed"
        } else if elementName == "error", failed {
            code = attributeDict["code"].flatMap(Int.init)
            message = attributeDict["message"] ?? ""
        }
    }
}
