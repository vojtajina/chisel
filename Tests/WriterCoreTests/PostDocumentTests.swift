import Foundation
import Testing
@testable import WriterCore

/// A fake `claude` executable: records its args and prints the next canned response.
struct FakeClaude {
    let dir: URL
    var path: String { dir.appendingPathComponent("claude").path }
    var argsLog: String { (try? String(contentsOf: dir.appendingPathComponent("args.log"), encoding: .utf8)) ?? "" }
    var lastPrompt: String { (try? String(contentsOf: dir.appendingPathComponent("stdin.txt"), encoding: .utf8)) ?? "" }

    init() {
        dir = tempDir()
        let script = """
        #!/bin/sh
        D="$(dirname "$0")"
        cat > "$D/stdin.txt"
        echo "$@" >> "$D/args.log"
        cat "$D/response.json"
        """
        try! script.write(toFile: path, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    }

    func respond(session: String = "sess-1", _ structured: String) {
        let json = #"{"type":"result","is_error":false,"session_id":"\#(session)","structured_output":\#(structured)}"#
        try! json.write(to: dir.appendingPathComponent("response.json"), atomically: true, encoding: .utf8)
    }
}

@MainActor
@Suite struct PostDocumentTests {
    let store: VaultStore
    let fake = FakeClaude()
    let git: GitHistory

    init() async throws {
        store = VaultStore(root: tempDir())
        git = GitHistory(root: store.root)
        try await git.initRepo()
    }

    func makeDoc(post: String) throws -> PostDocument {
        let paths = try store.createPost(name: "Test")
        try VaultStore.write(post, to: paths.url(.post))
        return PostDocument(paths: paths, store: store, git: git,
                            runner: ClaudeRunner(claudePath: fake.path, workDir: fake.dir))
    }

    @Test func feedbackRejectAcceptDiscussApply() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day because it clears my head.")

        fake.respond(#"{"items":[{"kind":"feedback","text":"Verdict: worth posting.","anchor":"Walking is good."},{"kind":"feedback","text":"Opening is flat.","anchor":"not in the text"}]}"#)
        await doc.run(.feedback, on: .post)
        #expect(doc.lastError == nil)
        #expect(doc.items.count == 2)
        #expect(doc.items[0].anchor == "Walking is good.")
        #expect(doc.items[1].anchor == nil, "anchors that don't match the text are dropped")
        #expect(fake.lastPrompt.contains("<post>\nWalking is good."))

        let verdict = doc.items[0].id, opening = doc.items[1].id
        doc.reject(verdict, reason: "  too generic ")
        #expect(doc.item(verdict)?.rejectReason == "too generic")
        doc.accept(opening)
        #expect(doc.item(opening)?.status == .todo)

        // Discuss the TODO; Claude proposes an edit.
        fake.respond(session: "thread-42", #"{"reply":"Try a concrete image.","items":[{"kind":"edit","text":"Concrete opening","before":"Walking is good.","after":"Every morning I walk to the river."}]}"#)
        await doc.send("How would you open it?", in: opening)
        #expect(doc.item(opening)?.threadId == "thread-42")
        #expect(doc.messages(for: opening).map(\.role) == [.author, .claude])
        let edit = try #require(doc.children(of: opening).first)
        #expect(edit.kind == .edit && edit.status == .open)

        // A follow-up resumes the same CLI session and re-sends the current text.
        fake.respond(session: "thread-42", #"{"reply":"Sure.","items":[]}"#)
        await doc.send("ok", in: opening)
        #expect(fake.argsLog.contains("--resume thread-42"))
        #expect(fake.lastPrompt.contains("<current_post>"))

        doc.accept(edit.id)
        #expect(doc.text(.post) == "Every morning I walk to the river. I walk every day because it clears my head.")
        #expect(doc.item(edit.id)?.status == .done)
        #expect(doc.item(opening)?.status == .done, "applying the change resolves the TODO")

        // Rejections are fed back to Claude on the next run.
        fake.respond(#"{"items":[]}"#)
        await doc.run(.feedback, on: .post)
        #expect(fake.lastPrompt.contains("Rejected by the author"))
        #expect(fake.lastPrompt.contains("author's reason: too generic"))

        // Everything was committed.
        try await Task.sleep(for: .milliseconds(300))
        let log = try await git.log(path: store.relativePath(doc.paths.url(.post)))
        #expect(log.first?.message.hasPrefix("post: apply edit") == true)
        #expect(FileManager.default.fileExists(atPath: doc.paths.thread(opening).path))
    }

    @Test func voiceAndAudienceReachClaude() async throws {
        store.ensureContextFiles()
        try VaultStore.write("## Tone\nDry humor. Never use the word \"journey\".", to: store.voiceURL)
        try VaultStore.write("Indie hackers on Nostr.", to: store.audienceURL)
        let doc = try makeDoc(post: "Hello.")
        fake.respond(#"{"items":[]}"#)
        await doc.run(.ideas, on: .blurb)
        let args = fake.argsLog
        #expect(args.contains("<author_voice>\n## Tone\nDry humor. Never use the word \"journey\"."))
        #expect(args.contains("<audience>\nIndie hackers on Nostr.\n</audience>"))
    }

    @Test func externalEditMakesEditStaleAndBack() async throws {
        let doc = try makeDoc(post: "Teh cat sat.")
        fake.respond(#"{"items":[{"kind":"edit","text":"typo","before":"Teh","after":"The"}]}"#)
        await doc.run(.polish, on: .post)
        let id = try #require(doc.items.first?.id)
        #expect(doc.item(id)?.status == .open)

        try VaultStore.write("A dog sat.", to: doc.paths.url(.post))  // the author edits in Obsidian
        doc.reload()
        #expect(doc.item(id)?.status == .stale)

        try VaultStore.write("Teh dog sat.", to: doc.paths.url(.post))
        doc.reload()
        #expect(doc.item(id)?.status == .open)
        doc.accept(id)
        #expect(doc.text(.post) == "The dog sat.")
    }

    @Test func acceptingTitleSetsPostHeading() async throws {
        let doc = try makeDoc(post: "Something about walking.")
        #expect(doc.displayTitle == doc.paths.name)
        fake.respond(##"{"items":[{"kind":"title","artifact":"post","text":"# The River Walk"},{"kind":"title","text":"\"Why I Walk\""}]}"##)
        await doc.run(.titles, on: .post)
        #expect(doc.topLevelItems(.post).map(\.text) == ["The River Walk", "Why I Walk"])
        #expect(fake.lastPrompt.contains("kind \"title\""))

        doc.accept(doc.items[1].id)
        #expect(doc.text(.post) == "# Why I Walk\n\nSomething about walking.\n")
        #expect(doc.displayTitle == "Why I Walk")

        doc.accept(doc.items[0].id)  // replaces, doesn't stack
        #expect(doc.text(.post) == "# The River Walk\n\nSomething about walking.\n")
    }

    @Test func blurbIdeaWritesBlurb() async throws {
        let doc = try makeDoc(post: "x")
        fake.respond(#"{"items":[{"kind":"idea","text":"New post on walking [link]"}]}"#)
        await doc.run(.ideas, on: .blurb)
        doc.accept(try #require(doc.items.first).id)
        #expect(doc.text(.blurb) == "New post on walking [link]\n")
        #expect(FileManager.default.fileExists(atPath: doc.paths.folder.appendingPathComponent("blurb.md").path))
    }

    @Test func migratesLegacyTitleAndNostr() async throws {
        let paths = try store.createPost(name: "Old")
        try VaultStore.write("Body text.", to: paths.url(.post))
        try VaultStore.write("Old Title\n", to: paths.folder.appendingPathComponent("title.md"))
        try VaultStore.write("Read it [link]", to: paths.folder.appendingPathComponent("nostr.md"))
        try VaultStore.write(#"[{"id":"x","artifact":"nostr","kind":"idea","text":"hi","status":"open","createdAt":"2026-01-01T00:00:00Z"},{"id":"y","artifact":"title","kind":"idea","text":"T","status":"rejected","createdAt":"2026-01-01T00:00:00Z"}]"#, to: paths.items)
        _ = try await git.commit(paths: nil, message: "legacy post")

        let doc = PostDocument(paths: paths, store: store, git: git,
                               runner: ClaudeRunner(claudePath: fake.path, workDir: fake.dir))
        #expect(doc.text(.post) == "# Old Title\n\nBody text.\n")
        #expect(doc.text(.blurb) == "Read it [link]")
        #expect(doc.items.map(\.artifact) == [.blurb, .post])
        let fm = FileManager.default
        #expect(!fm.fileExists(atPath: paths.folder.appendingPathComponent("title.md").path))
        #expect(!fm.fileExists(atPath: paths.folder.appendingPathComponent("nostr.md").path))
        let saved = VaultStore.read(paths.items)
        #expect(!saved.contains("nostr") && !saved.contains("\"title\""))

        try await Task.sleep(for: .milliseconds(300))
        #expect(try await git.log(path: store.relativePath(paths.url(.post))).first?.message.hasPrefix("migrate") == true)
    }

    @Test func untitledPostTypingAndPristine() async throws {
        let date = ISO8601DateFormatter().date(from: "2026-11-28T15:42:00Z")!
        let paths = try store.createPost(date: date)
        #expect(paths.name.range(of: #"^2026-11-28-\d{4}$"#, options: .regularExpression) != nil)
        let doc = PostDocument(paths: paths, store: store, git: git,
                               runner: ClaudeRunner(claudePath: fake.path, workDir: fake.dir))
        #expect(doc.isPristine)

        doc.setText("Core idea", for: .core)  // typing in a tab whose file doesn't exist yet
        #expect(VaultStore.read(paths.url(.core)) == "Core idea")
        #expect(!doc.isPristine)

        // Typing under a pending AI edit marks it stale.
        doc.setText("# Draft\n\nTeh start.", for: .post)
        #expect(doc.displayTitle == "Draft")
        fake.respond(#"{"items":[{"kind":"edit","text":"typo","before":"Teh","after":"The"}]}"#)
        await doc.run(.polish, on: .post)
        doc.setText("# Draft\n\nA start.", for: .post)
        #expect(doc.items.first?.status == .stale)
    }

    @Test func claudeErrorSurfaces() async throws {
        let doc = try makeDoc(post: "x")
        try #"{"is_error":true,"session_id":"","result":"Not logged in"}"#
            .write(to: fake.dir.appendingPathComponent("response.json"), atomically: true, encoding: .utf8)
        await doc.run(.feedback, on: .post)
        #expect(doc.lastError == "Not logged in")
        #expect(doc.items.isEmpty)
        #expect(!doc.isBusy(.post))
    }
}

/// Real call to the installed `claude` CLI. Run with: WH_LIVE=1 swift test --filter LiveClaude
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["WH_LIVE"] == "1"))
struct LiveClaudeTests {
    @Test func realFeedbackPolishAndThread() async throws {
        let store = VaultStore(root: tempDir())
        let paths = try store.createPost(name: "Live")
        try VaultStore.write("""
        Walking is good for you. I started walking every morning last year and its changed how I think. \
        Theres something about moving slowly that lets ideas come up on there own.

        Also I listen to podcasts sometimes but mostly not.
        """, to: paths.url(.post))
        let doc = PostDocument(paths: paths, store: store, git: nil,
                               runner: ClaudeRunner(claudePath: ClaudeRunner.locateClaude()))

        await doc.run(.feedback, on: .post)
        #expect(doc.lastError == nil)
        let feedback = doc.items.filter { $0.kind == .feedback }
        #expect(feedback.count >= 2)
        for f in feedback { print("FEEDBACK:", f.text, f.anchor.map { "[\($0)]" } ?? "") }

        await doc.run(.polish, on: .post)
        #expect(doc.lastError == nil)
        let edits = doc.items.filter { $0.kind == .edit }
        for e in edits { print("EDIT:", e.status, "|", e.before ?? "", "→", e.after ?? "") }
        #expect(!edits.isEmpty)
        #expect(edits.filter { $0.status == .open }.count >= edits.count / 2, "most edits should apply cleanly")

        let first = try #require(feedback.last)
        doc.accept(first.id)
        await doc.send("Give me two options for fixing this, as ideas.", in: first.id)
        #expect(doc.lastError == nil)
        print("REPLY:", doc.messages(for: first.id).last?.text ?? "")
        for c in doc.children(of: first.id) { print("CHILD:", c.kind, c.text) }
        #expect(doc.item(first.id)?.threadId != nil)

        await doc.run(.titles, on: .post)
        let titles = doc.items.filter { $0.kind == .title }
        for t in titles { print("TITLE:", t.text) }
        #expect(titles.count >= 4)
        doc.accept(try #require(titles.first).id)
        #expect(doc.text(.post).hasPrefix("# \(titles[0].text)\n\n"))

        await doc.run(.ideas, on: .blurb)
        for b in doc.topLevelItems(.blurb) { print("BLURB:", b.text) }
        #expect(!doc.topLevelItems(.blurb).isEmpty)
    }
}
