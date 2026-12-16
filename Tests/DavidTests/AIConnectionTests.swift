import Testing
import Foundation
@testable import David

struct AIConnectionTests {
    private let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
    private let png = Data([137, 80, 78, 71, 13, 10, 26, 10])

    @Test func imageRequestsUseProviderProtocols() throws {
        let frames = try AIFrame.validate([jpeg, png])
        let services: [(AIProvider, String, String, String, String)] = [
            (.chatGPT, "/responses", "Authorization", "Bearer sample", "input"),
            (.claude, "/messages", "x-api-key", "sample", "messages"),
            (.gemini, "/models/\(AIProvider.gemini.defaults.model):generateContent", "x-goog-api-key", "sample", "contents")
        ]
        for (provider, suffix, header, value, field) in services {
            var setting = provider.defaults
            setting.baseURL = "https://example.org/v1/"
            let request = try AIHTTPClient.makeRequest("滑行", frames: frames, provider: provider, config: setting, key: "sample")
            #expect(request.url?.absoluteString == "https://example.org/v1" + suffix)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: header) == value)
            let body = try #require(request.httpBody)
            let object = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let message = try #require((object[field] as? [[String: Any]])?.first)
            let parts = try #require(message[provider == .gemini ? "parts" : "content"] as? [[String: Any]])
            #expect(parts.count == 3)
            #expect(parts.compactMap { $0["text"] as? String } == ["滑行"])
            let components = try JSONSerialization.data(withJSONObject: parts, options: .withoutEscapingSlashes)
            let payload = String(decoding: components, as: UTF8.self)
            #expect(!payload.contains("sample"))
            #expect(payload.contains(jpeg.base64EncodedString()))
            #expect(payload.contains(png.base64EncodedString()))
            if provider == .chatGPT { #expect(object["store"] as? Bool == false) }
        }
    }

    @Test func providerRepliesSkipPrivateAndIncompleteText() throws {
        let replies: [(AIProvider, String)] = [
            (.chatGPT, #"{"output":[{"type":"reasoning"},{"type":"message","content":[{"type":"output_text","text":"滑行"}]}]}"#),
            (.claude, #"{"content":[{"type":"thinking","text":"omit"},{"type":"text","text":"滑行"}]}"#),
            (.gemini, #"{"candidates":[{"content":{"parts":[{"text":"omit","thought":true},{"text":"滑行"}]}}]}"#)
        ]
        for (provider, json) in replies {
            let result = try AIHTTPClient.parse(Data(json.utf8), provider: provider, status: 200)
            #expect(result == "滑行")
            #expect(throws: AIConnectionError.self) {
                try AIHTTPClient.parse(Data("{}".utf8), provider: provider, status: 200)
            }
        }
        let partial = #"{"content":[{"type":"text","text":"fragment"}],"stop_reason":"max_tokens"}"#
        #expect(throws: AIConnectionError.self) {
            try AIHTTPClient.parse(Data(partial.utf8), provider: .claude, status: 200)
        }
        do {
            _ = try AIHTTPClient.parse(Data("private detail".utf8), provider: .gemini, status: 403)
            Issue.record("Expected an authentication error")
        } catch {
            #expect(error.localizedDescription.contains("403"))
            #expect(!error.localizedDescription.contains("private detail"))
        }
    }

    @Test func invalidInputCannotSendData() throws {
        for invalid in ["http://example.org", "https://example.org?token=abc", "https://u:p@example.org", "https://"] {
            let config = AIConfiguration(model: "example", baseURL: invalid)
            #expect(throws: AIConnectionError.self) { try config.validated(for: .chatGPT) }
        }
        #expect(throws: AIConnectionError.self) { try AIFrame.validate([Data()]) }
        #expect(throws: AIConnectionError.self) { try AIFrame.validate([Data(repeating: 0, count: 4_000_001)]) }
        let large = jpeg + Data(repeating: 0, count: 3_000_000)
        #expect(throws: AIConnectionError.self) { try AIFrame.validate([large, large, large, large]) }
    }

    @Test func isolatedCLIInvocation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let tool = folder.appendingPathComponent("test codex")
        let script = #"""
        #!/bin/sh
        set -eu
        test "$1" = "--ask-for-approval" && test "$2" = "never" && test "$3" = "exec" || exit 2
        while test "$#" -gt 0; do
          case "$1" in
            --sandbox) test "$2" = "read-only"; safe=1 ;;
            --ephemeral) ephemeral=1 ;;
            --ignore-user-config) isolated=1 ;;
            --image) test -s "$2"; image=1 ;;
            --output-last-message) answer="$2" ;;
            *private*) exit 3 ;;
          esac
          shift
        done
        test "$safe$ephemeral$isolated$image" = "1111"
        grep -q private && printf 'OK' > "$answer"
        """#
        try script.write(to: tool, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
        let config = AIConfiguration(model: "local-test", baseURL: "", executablePath: tool.path)
        let result = try await CodexClient.analyze("private", frames: AIFrame.validate([jpeg]), config: config)
        #expect(result == "OK")
    }
}
