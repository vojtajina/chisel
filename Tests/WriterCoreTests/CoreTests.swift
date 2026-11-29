import Foundation
import Testing
@testable import WriterCore

func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("wh-tests-\(UUID().uuidString)", isDirectory: true)
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url.resolvingSymlinksInPath()
}

@Suite struct DiffEngineTests {
    @Test func appliesUniqueMatch() throws {
        let out = try DiffEngine.apply(before: "quick brown", after: "slow red", to: "The quick brown fox.")
        #expect(out == "The slow red fox.")
    }

    @Test func rejectsMissingAndAmbiguous() {
        #expect(throws: ApplyError.notFound) { try DiffEngine.apply(before: "cat", after: "dog", to: "a fox") }
        #expect(throws: ApplyError.ambiguous) { try DiffEngine.apply(before: "the", after: "a", to: "the fox and the dog") }
    }

    @Test func emptyBeforeOnlyForEmptyDocument() throws {
        #expect(try DiffEngine.apply(before: "", after: "Hello", to: "  \n") == "Hello")
        #expect(throws: ApplyError.notFound) { try DiffEngine.apply(before: "", after: "x", to: "text") }
    }

    @Test func wordDiffReconstructsBothSides() {
        let a = "I think that walking is, honestly, the best thing."
        let b = "Walking is, honestly, the best habit I have."
        let ops = DiffEngine.wordDiff(a, b)
        let left = ops.compactMap { if case .added = $0 { nil } else { $0.text } }.joined()
        let right = ops.compactMap { if case .removed = $0 { nil } else { $0.text } }.joined()
        #expect(left == a)
        #expect(right == b)
        #expect(ops.contains(.same("is, honestly, the best ")))
    }

    @Test func identicalTextIsOneSameOp() {
        #expect(DiffEngine.wordDiff("same text", "same text") == [.same("same text")])
    }

    @Test func lineDiff() {
        let ops = DiffEngine.lineDiff("a\nb\nc\n", "a\nB\nc\n")
        #expect(ops == [.same("a\n"), .removed("b\n"), .added("B\n"), .same("c\n")])
    }
}

@Suite struct ModelTests {
    @Test func itemRoundTrip() throws {
        let item = Item(artifact: .post, kind: .edit, text: "tighten", before: "very very", after: "very",
                        status: .rejected, rejectReason: "I like it", threadId: "s1", parentId: "p1",
                        createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let data = try JSONCoding.encoder.encode([item])
        let back = try JSONCoding.decoder.decode([Item].self, from: data)
        #expect(back == [item])
    }

    @Test func threadTranscriptRoundTrip() {
        let d = Date(timeIntervalSince1970: 1_700_000_000)
        let msgs = [ThreadMessage(role: .author, text: "Is the intro too long?\n\nBe honest.", date: d),
                    ThreadMessage(role: .claude, text: "### Not a header for us\nYes, a bit.", date: d)]
        let md = ThreadTranscript.render(topic: "Intro", messages: msgs)
        let parsed = ThreadTranscript.parse(md)
        #expect(parsed.map(\.text) == msgs.map(\.text))
        #expect(parsed.map(\.role) == [.author, .claude])
        #expect(parsed[0].date == d)
    }

    @Test func markdownBlocks() {
        let md = "# Title\n\nFirst para\nsame para.\n\n- a\n- b\n\n> quote\n\n```\ncode\n\nmore\n```\nLast"
        let blocks = MarkdownBlock.parse(md)
        #expect(blocks.map(\.kind) == [.heading(1), .paragraph, .list, .quote, .code, .paragraph])
        #expect(blocks[0].display == "Title")
        #expect(blocks[4].display == "code\n\nmore")
    }
}

@Suite struct VaultStoreTests {
    @Test func slugify() {
        #expect(VaultStore.slugify("Why I walk — every day!") == "why-i-walk-every-day")
        #expect(VaultStore.slugify("Čeština a kafe") == "cestina-a-kafe")
    }

    @Test func createPostLayout() throws {
        let store = VaultStore(root: tempDir())
        let date = ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!
        let p = try store.createPost(name: "Walking", persona: "general", date: date)
        #expect(p.name.hasSuffix("-walking"))
        #expect(FileManager.default.fileExists(atPath: p.url(.post).path))
        #expect(VaultStore.readJSON([Item].self, from: p.items) == [])
        #expect(VaultStore.readJSON(PostMeta.self, from: p.meta)?.persona == "general")
        let p2 = try store.createPost(name: "Walking", persona: "general", date: date)
        #expect(p2.folder != p.folder)
        #expect(store.isPostFolder(p.folder))
        #expect(store.relativePath(p.url(.post)) == "Writing/\(p.name)/post.md")
    }

    @Test func seedsDefaultPersona() {
        let store = VaultStore(root: tempDir())
        #expect(store.listPersonas() == ["general"])
        #expect(store.personaText("general").contains("General readers"))
    }

    @Test func atomicWriteRead() throws {
        let url = tempDir().appendingPathComponent("a/b/c.md")
        try VaultStore.write("héllo", to: url)
        #expect(VaultStore.read(url) == "héllo")
        #expect(VaultStore.read(url.appendingPathExtension("missing")) == "")
    }
}

@Suite struct GitHistoryTests {
    @Test func initCommitLogRestore() async throws {
        let root = tempDir()
        try VaultStore.write("v1", to: root.appendingPathComponent("Writing/p/post.md"))
        let git = GitHistory(root: root)
        #expect(!git.isRepo)
        try await git.initRepo()
        #expect(git.isRepo)
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent(".gitignore").path))

        #expect(try await git.commit(paths: nil, message: "noop") == false)

        try VaultStore.write("v2", to: root.appendingPathComponent("Writing/p/post.md"))
        try VaultStore.write("other", to: root.appendingPathComponent("Other.md"))
        #expect(try await git.commit(paths: ["Writing/p/post.md"], message: "post: v2"))

        let log = try await git.log(path: "Writing/p/post.md")
        #expect(log.map(\.message) == ["post: v2", "init: vault history"])
        #expect(try await git.content(at: log[1].hash, path: "Writing/p/post.md") == "v1")

        // Scoped commit left the unrelated external edit for the debounced commit.
        #expect(try await git.log(path: "Other.md").isEmpty)
        #expect(try await git.commit(paths: nil, message: "sync: external edits"))
        #expect(try await git.log(path: "Other.md").count == 1)
    }
}

@Suite struct ClaudeDecodeTests {
    @Test func structuredOutput() throws {
        let json = #"{"session_id":"abc","is_error":false,"structured_output":{"items":[{"kind":"idea","text":"T1"}]}}"#
        let (session, value) = try ClaudeRunner.decode(ItemsResponse.self, from: Data(json.utf8))
        #expect(session == "abc")
        #expect(value.items == [ProposedItem(kind: .idea, text: "T1")])
    }

    @Test func resultFallbackWithFences() throws {
        let json = #"{"session_id":"x","result":"```json\n{\"items\":[]}\n```"}"#
        #expect(try ClaudeRunner.decode(ItemsResponse.self, from: Data(json.utf8)).value.items.isEmpty)
    }

    @Test func errorIsThrown() {
        let json = #"{"session_id":"x","is_error":true,"result":"Not logged in"}"#
        #expect(throws: ClaudeError.self) { try ClaudeRunner.decode(ItemsResponse.self, from: Data(json.utf8)) }
    }
}
