import Foundation
import Testing
@testable import SwiftSonic

extension RequestBuilderTests {
    @Test func escapesOnlyOutsideTheASCIIUnreservedSet() throws {
        let builder = RequestBuilder(configuration: .test)
        let safe = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
        let reserved = ":/?#[]@!$&'()*+,;=% "
        let request = try builder.request(endpoint: "search3", params: [safe: safe, "q?&=": reserved])
        let fields = try #require(request.url?.query).split(separator: "&")
        #expect(fields.contains("\(safe)=\(safe)"))
        #expect(fields.contains("q%3F%26%3D=%3A%2F%3F%23%5B%5D%40%21%24%26%27%28%29%2A%2B%2C%3B%3D%25%20"))
    }

    @Test func keepsRepeatedAndEmptyValuesSeparate() throws {
        let config = ServerConfiguration(serverURL: ServerConfiguration.test.serverURL, auth: .apiKey("k+/="), clientName: "A?B")
        let builder = RequestBuilder(configuration: config)
        let request = try builder.request(endpoint: "updatePlaylist",
                                          multiParams: ["a+b": ["", "歌", "%2B", "+", " ", "e\u{301}"]])
        let fields = try #require(request.url?.query).split(separator: "&")
        #expect(fields.contains("apiKey=k%2B%2F%3D"))
        #expect(fields.contains("c=A%3FB"))
        #expect(fields.filter { $0.hasPrefix("a%2Bb=") } == [
            "a%2Bb=", "a%2Bb=%E6%AD%8C", "a%2Bb=%252B", "a%2Bb=%2B", "a%2Bb=%20", "a%2Bb=e%CC%81"
        ])
    }

    @Test func mediaURLsShareEncodingAndKeepTheBasePath() throws {
        let base = try #require(URL(string: "https://example.test/music/sub"))
        let config = ServerConfiguration(serverURL: base, username: "a+b@example.test", password: "test")
        let url = try #require(RequestBuilder(configuration: config).mediaURL(endpoint: "stream", params: ["id": "a/b?c"]))
        #expect(url.path == "/music/sub/rest/stream.view")
        let fields = try #require(url.query).split(separator: "&")
        #expect(fields.contains("u=a%2Bb%40example.test"))
        #expect(fields.contains("id=a%2Fb%3Fc"))
    }
}
