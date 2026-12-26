import Foundation
import Testing
@testable import SwiftSonic

struct RawLyricsTests {
    private func server(version: Int = 1) -> (SwiftSonicClient, MockHTTPTransport) {
        let mock = MockHTTPTransport()
        mock.enqueue(Data(#"{"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonic":true}}"#.utf8))
        mock.enqueue(Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","openSubsonicExtensions":[{"name":"rawLyrics","versions":[\(version)]}]}}
        """.utf8))
        mock.enqueue(Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","rawLyricsList":{"lyricsFiles":[
        {"lyricsId":"r+&;/1?歌%2B","format":"lrc","size":3,"hash":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]}}}
        """.utf8))
        return (SwiftSonicClient(configuration: .test, transport: mock), mock)
    }

    @Test func carriesCharsetWithoutInterpretingTheOriginalBytes() async throws {
        let (client, mock) = server()
        let initial = try await client.getRawLyricsList(id: "42")
        #expect(initial.first?.charset == nil)
        mock.enqueue(Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","rawLyricsList":{"lyricsFiles":[
        {"lyricsId":"legacy","format":"lrc","size":2,"charset":"gB18030"},
        {"lyricsId":"other","format":"lrc","size":2,"charset":"X-Unrecognized"}]}}}
        """.utf8))
        let listed = try await client.getRawLyricsList(id: "42")
        #expect(listed.map(\.charset) == ["gB18030", "X-Unrecognized"])
        let bytes = Data([0xc2, 0xa9])
        mock.enqueue(bytes, statusCode: 200, headers: ["Content-Type": "application/octet-stream"])
        let downloaded = try await client.getRawLyricsFile(id: "42", file: try #require(listed.first))
        #expect(downloaded == bytes)
    }

    @Test func wrongCharsetHintDoesNotInvalidateDownload() async throws {
        let (client, mock) = server()
        _ = try await client.getRawLyricsList(id: "42")
        mock.enqueue(Data("""
        {"subsonic-response":{"status":"ok","version":"1.16.1","rawLyricsList":{"lyricsFiles":[
        {"lyricsId":"wrong","format":"lrc","size":3,"charset":"UTF-16BE",
         "hash":"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"}]}}}
        """.utf8))
        let file = try #require(try await client.getRawLyricsList(id: "42").first)
        #expect(file.charset == "UTF-16BE")
        let bytes = Data("abc".utf8)
        mock.enqueue(bytes, statusCode: 200, headers: ["Content-Type": "application/octet-stream"])
        let raw = try await client.getRawLyricsFile(id: "42", file: file)
        #expect(raw == bytes)
    }

    @Test func requiresVersionOne() async throws {
        let (client, mock) = server(version: 2)
        await #expect(throws: RawLyricsError.unsupported) { try await client.getRawLyricsList(id: "42") }
        #expect(mock.capturedRequests.count == 2)
    }

    @Test func validatesFileAndPreservesOpaqueIDs() async throws {
        let (client, mock) = server()
        let song = "a+b? #"
        let file = try #require(try await client.getRawLyricsList(id: song).first)
        #expect(file.lyricsId == "r+&;/1?歌%2B")
        #expect(mock.lastRequest?.url?.query?.split(separator: "&").contains("id=a%2Bb%3F%20%23") == true)
        mock.enqueue(Data("abc".utf8), statusCode: 200, headers: ["Content-Type": "application/octet-stream"])
        let data = try await client.getRawLyricsFile(id: song, file: file)
        #expect(data == Data("abc".utf8))
        let fields = try #require(mock.lastRequest?.url?.query).split(separator: "&")
        #expect(fields.contains("id=a%2Bb%3F%20%23"))
        #expect(fields.contains("lyricsId=r%2B%26%3B%2F1%3F%E6%AD%8C%252B"))
        #expect(mock.queryItem(named: "id") == song)
        #expect(mock.queryItem(named: "lyricsId") == file.lyricsId)
        #expect(mock.capturedRequests.count == 4)
    }

    @Test func distinguishesCanonicalUnicodeVariantsAndRejectsRepeatedIDs() async throws {
        let (client, mock) = server()
        _ = try await client.getRawLyricsList(id: "42")
        func editions(_ second: String) -> Data {
            Data("""
            {"subsonic-response":{"status":"ok","version":"1.16.1","rawLyricsList":{"lyricsFiles":[
            {"lyricsId":"é","format":"lrc","size":0},{"lyricsId":"\(second)","format":"lrc","size":0}]}}}
            """.utf8)
        }
        mock.enqueue(editions("e\u{301}"))
        let files = try await client.getRawLyricsList(id: "42")
        try #require(files.count == 2)
        #expect(files[0] != files[1])
        mock.enqueue(editions("é"))
        await #expect(throws: RawLyricsError.invalidDescriptor) { try await client.getRawLyricsList(id: "42") }
    }

    @Test func readsNumericListFailureOnHTTPError() async throws {
        let (client, mock) = server()
        _ = try await client.getRawLyricsList(id: "42")
        mock.enqueue(Data(#"{"subsonic-response":{"status":"failed","version":"1.16.1","error":{"code":70}}}"#.utf8),
                     statusCode: 404)
        do {
            _ = try await client.getRawLyricsList(id: "42")
            Issue.record("Failure accepted as a list")
        } catch SwiftSonicError.api(let failure) {
            #expect(failure.code == .notFound)
        }
    }

    @Test func rejectsInvalidResponses() async throws {
        let (client, mock) = server()
        let file = try #require(try await client.getRawLyricsList(id: "42").first)
        for (status, type, value) in [(206,"application/octet-stream","abc"), (200,"text/plain","abc"),
                                      (200,"application/octet-stream","ab"), (200,"application/octet-stream","abd")] {
            mock.enqueue(Data(value.utf8), statusCode: status, headers: ["Content-Type": type])
            await #expect(throws: (any Error).self) { try await client.getRawLyricsFile(id: "42", file: file) }
        }
    }

    @Test func readsXMLFailure() async throws {
        let (client, mock) = server()
        let file = try #require(try await client.getRawLyricsList(id: "42").first)
        let xml = #"<subsonic-response status="failed"><error code="50"/></subsonic-response>"#
        mock.enqueue(Data(xml.utf8), statusCode: 200, headers: ["Content-Type":"text/xml; charset=utf-8"])
        do {
            _ = try await client.getRawLyricsFile(id: "42", file: file)
            Issue.record("XML accepted as lyrics")
        } catch SwiftSonicError.api(let failure) {
            #expect(failure.code == .unauthorized)
        }
    }
}
