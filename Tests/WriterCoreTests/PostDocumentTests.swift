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

    @Test func nameFollowsTitleChangesAfterAPause() async throws {
        let doc = try makeDoc(post: "# Old title\n\nBody.")
        doc.autoNames = true
        doc.titleRenameDelay = .milliseconds(50)
        doc.rename(to: "My own name")
        // Opening or renaming doesn't touch the name; changing the title does, once typing pauses.
        doc.setText("New", for: .title)
        doc.setText("New title", for: .title)
        try await Task.sleep(for: .milliseconds(300))
        #expect(doc.meta.name == "New title")
        #expect(doc.paths.name.hasSuffix("-new-title"))
        #expect(FileManager.default.fileExists(atPath: doc.paths.url(.post).path))
        // An H1 edited in the body counts too.
        doc.setText("# Walking at night\n\nBody.", for: .post)
        try await Task.sleep(for: .milliseconds(300))
        #expect(doc.meta.name == "Walking at night")
    }

    @Test func renameMovesFolderAndKeepsHistory() async throws {
        let paths = try store.createPost(date: ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!)
        let doc = PostDocument(paths: paths, store: store, git: git,
                               runner: ClaudeRunner(claudePath: fake.path, workDir: fake.dir))
        #expect(doc.isUntitled)
        #expect(doc.displayTitle == PostName.dateLabel(doc.meta.createdAt))
        doc.setText("Some words.", for: .post)
        try await git.commit(paths: nil, message: "edits")

        doc.rename(to: "  Why I walk!  ")
        #expect(doc.displayTitle == "Why I walk!")
        #expect(doc.paths.name == "\(PostName.datePrefix(paths.name)!)-why-i-walk")
        #expect(!FileManager.default.fileExists(atPath: paths.folder.path))
        #expect(VaultStore.read(doc.paths.url(.post)) == "Some words.")
        #expect(VaultStore.readJSON(PostMeta.self, from: doc.paths.meta)?.name == "Why I walk!")

        // Editor saves after the rename land in the new folder.
        doc.setText("More words.", for: .post)
        #expect(VaultStore.read(doc.paths.url(.post)) == "More words.")
        #expect(!FileManager.default.fileExists(atPath: paths.folder.path))

        try await Task.sleep(for: .milliseconds(300))
        let log = try await git.log(path: store.relativePath(doc.paths.meta))
        #expect(log.first?.message == "rename: \"Why I walk!\"")
        #expect(try await git.log(path: store.relativePath(paths.url(.post))).count >= 2, "old path's deletion committed")
        #expect(store.listPosts().first?.displayTitle == "Why I walk!")
    }

    @Test func autoNameAsksClaudeOnceThereIsEnough() async throws {
        let paths = try store.createPost()
        let doc = PostDocument(paths: paths, store: store, git: git,
                               runner: ClaudeRunner(claudePath: fake.path, workDir: fake.dir))
        doc.autoNames = true
        fake.respond(#"{"name":"Walking as thinking"}"#)
        doc.setText("Walking clears my head.", for: .post)
        #expect(!doc.isBusy(key: "name"), "not enough content yet")

        doc.setText(String(repeating: "I walk every morning and think. ", count: 8), for: .outline)
        #expect(doc.isBusy(key: "name"))
        for _ in 0..<200 where doc.isBusy(key: "name") { try await Task.sleep(for: .milliseconds(50)) }
        #expect(doc.displayTitle == "Walking as thinking")
        #expect(doc.paths.name.hasSuffix("-walking-as-thinking"))
        #expect(fake.argsLog.contains("--model haiku"))
        #expect(fake.lastPrompt.contains("working name"))
    }

    @Test func folderNames() {
        #expect(PostName.fromFolder("2026-11-28-walking-daily") == "Walking daily")
        #expect(PostName.fromFolder("2026-11-28-1432") == nil)
        #expect(PostName.fromFolder("2026-11-28-1432-2") == nil)
        #expect(PostName.fromFolder("my-notes") == "my-notes")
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

    @Test func clearItemsRemovesOnlyUnresolvedOnThatArtifact() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day.")
        fake.respond(#"{"items":[{"kind":"feedback","text":"A"},{"kind":"feedback","text":"B"},{"kind":"feedback","text":"C"}]}"#)
        await doc.run(.feedback, on: .post)
        let (a, b, c) = (doc.items[0].id, doc.items[1].id, doc.items[2].id)
        doc.reject(a, reason: "no")
        fake.respond(session: "t1", #"{"reply":"ok","items":[{"kind":"idea","text":"opt"}]}"#)
        await doc.send("options?", in: b)
        #expect(doc.children(of: b).count == 1)
        #expect(FileManager.default.fileExists(atPath: doc.paths.thread(b).path))
        fake.respond(#"{"items":[{"kind":"feedback","text":"blurb note"}]}"#)
        await doc.run(.feedback, on: .blurb)

        doc.clearItems(.post)
        #expect(doc.item(a)?.status == .rejected, "resolved items stay so Claude remembers them")
        #expect(doc.item(b) == nil && doc.item(c) == nil)
        #expect(doc.children(of: b).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: doc.paths.thread(b).path))
        #expect(doc.topLevelItems(.blurb).count == 1, "other artifacts are untouched")
    }

    @Test func discussionAboutSelectedPassage() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day.")
        #expect(doc.startDiscussion("   ", on: .post, about: nil) == nil)
        let id = try #require(doc.startDiscussion("Is this too plain?", on: .post, about: "Walking is good."))
        #expect(doc.item(id)?.kind == .discussion && doc.item(id)?.anchor == "Walking is good.")

        fake.respond(session: "d1", #"{"reply":"A bit.","items":[{"kind":"edit","text":"x","before":"Walking is good.","after":"I walk to think."}]}"#)
        await doc.send("Is this too plain?", in: id)
        #expect(fake.lastPrompt.contains("specifically this passage:\n\"Walking is good.\""))
        #expect(doc.messages(for: id).map(\.role) == [.author, .claude])

        let edit = try #require(doc.children(of: id).first?.id)
        doc.accept(edit)
        #expect(doc.item(id)?.status == .open, "a discussion stays open until the author closes it")
        doc.accept(id)
        #expect(doc.item(id)?.status == .done)

        // A selection that isn't in the text isn't kept as an anchor.
        let other = try #require(doc.startDiscussion("Thoughts?", on: .post, about: "not there"))
        #expect(doc.item(other)?.anchor == nil)
        #expect(!Prompts.context(doc.context()).contains("Thoughts?"), "discussions aren't listed as suggestions")
    }

    @Test func threadOptionsAreDiffsAndAlternativesDismissEachOther() async throws {
        let doc = try makeDoc(post: "# Old\n\nWalking is good.\n")
        let id = try #require(doc.startDiscussion("Options?", on: .post, about: nil))
        fake.respond(session: "d1", #"{"reply":"Some:","items":[{"kind":"title","text":"New title"},{"kind":"idea","artifact":"blurb","text":"Read it [link]"},{"kind":"edit","text":"a","before":"Walking is good.","after":"Walking helps."},{"kind":"edit","text":"b","before":"Walking is good.","after":"I walk to think."}]}"#)
        await doc.send("Options?", in: id)
        #expect(fake.lastPrompt.contains("Never use idea or title items here"))
        let kids = doc.children(of: id)
        #expect(kids.allSatisfy { $0.kind == .edit })
        let title = try #require(kids.first { $0.artifact == .title })
        #expect(title.before == "Old" && title.after == "New title")
        let blurb = try #require(kids.first { $0.artifact == .blurb })
        #expect(blurb.before == "" && blurb.after == "Read it [link]\n")

        doc.accept(title.id)
        #expect(doc.text(.post) == "# New title\n\nWalking is good.\n")
        doc.accept(blurb.id)
        #expect(doc.text(.blurb) == "Read it [link]\n")

        let alts = kids.filter { $0.artifact == .post }
        doc.accept(alts[1].id)
        #expect(doc.text(.post) == "# New title\n\nI walk to think.\n")
        #expect(doc.item(alts[0].id)?.status == .rejected, "the other option for that passage is dismissed, not stale")
    }

    @Test func significantChangeProposesEditsElsewhere() async throws {
        let doc = try makeDoc(post: "# Why I walk\n\nWalking clears my head. I walk every morning.\n")
        doc.setText("Walking clears my head.", for: .core)
        doc.setText("- mornings\n- clear head", for: .outline)
        doc.autoSync = true
        doc.syncIdleDelay = .seconds(60)
        // Filling core and outline is a change; the body and title are checked against them.
        fake.respond(#"{"items":[]}"#)
        await doc.checkSync()
        #expect(fake.lastPrompt.contains("find what in \"post\", \"title\" no longer fits"))
        #expect(doc.items.isEmpty && doc.lastError == nil)
        // From here on everything is in sync.
        #expect(doc.unsyncedArtifacts().isEmpty)

        doc.setText("Walking clears my head!", for: .core)  // tiny
        #expect(doc.unsyncedArtifacts().isEmpty)

        fake.respond(#"{"items":[{"kind":"edit","artifact":"outline","text":"Core is now about running","before":"- clear head","after":"- running sharpens focus"},{"kind":"edit","artifact":"core","text":"x","before":"Running","after":"Jogging"},{"kind":"edit","artifact":"title","text":"Title still says walk","before":"Why I walk","after":"Why I run"},{"kind":"feedback","artifact":"post","text":"Body still argues for walking","anchor":"Walking clears my head."}]}"#)
        doc.setText("Running sharpens my focus.", for: .core)
        #expect(doc.unsyncedArtifacts() == [.core])
        await doc.checkSync()
        #expect(fake.lastPrompt.contains("<changes_since_last_in_sync>\n<core>\n<before>\nWalking clears my head.\n</before>"))
        #expect(doc.items.count == 3, "no edits to the part that changed")
        #expect(doc.items.allSatisfy { $0.source == .sync })
        #expect(doc.proposalCount(.outline) == 1 && doc.proposalCount(.title) == 1)
        #expect(doc.unsyncedArtifacts().isEmpty, "the change is handled")

        // Taking a proposal doesn't start another round.
        let outlineEdit = try #require(doc.items.first { $0.artifact == .outline })
        fake.respond(#"{"items":[{"kind":"feedback","artifact":"core","text":"should not appear"}]}"#)
        doc.accept(outlineEdit.id)
        try await Task.sleep(for: .milliseconds(300))
        #expect(doc.text(.outline) == "- mornings\n- running sharpens focus")
        #expect(doc.unsyncedArtifacts().isEmpty)
        #expect(!doc.items.contains { $0.text == "should not appear" })

        doc.clearItems(.title)
        #expect(doc.proposalCount(.title) == 0)
        #expect(doc.items.contains { $0.artifact == .post && $0.isActive }, "clearing is per tab")
    }

    @Test func idleTypingTriggersCheck() async throws {
        let doc = try makeDoc(post: "# Why I walk\n\nWalking clears my head.\n")
        doc.autoSync = true
        doc.syncIdleDelay = .milliseconds(100)
        fake.respond(#"{"items":[{"kind":"edit","artifact":"title","text":"t","before":"Why I walk","after":"Why I run"}]}"#)
        doc.setText("# Why I walk\n\nRunning, not walking, is what clears my head. I switched last spring and never looked back.\n", for: .post)
        doc.setText("# Why I walk\n\nRunning, not walking, is what clears my head. I switched last spring and never looked back at all.\n", for: .post)
        for _ in 0..<100 where doc.proposalCount(.title) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(doc.proposalCount(.title) == 1)
        #expect(fake.argsLog.components(separatedBy: "--output-format").count - 1 == 1, "debounced into one check")
    }

    @Test func pinningCoreChecksWorthAndAuthorCanOverride() async throws {
        let doc = try makeDoc(post: "# Walk\n\nWalking is good.\n")
        doc.setText("Walking is good for you.", for: .core)
        fake.respond(#"{"pass":false,"reason":"A truism for this audience.","questions":["What did you find that others miss?"]}"#)
        doc.pinCore()
        for _ in 0..<100 where doc.meta.verdicts?["worthSharing"] == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(fake.lastPrompt.contains("<core_message>\nWalking is good for you.\n</core_message>"))
        let worth = try #require(doc.readiness.first { $0.check == .worthSharing })
        #expect(worth.state == .fail && worth.questions == ["What did you find that others miss?"])
        doc.override(.worthSharing)
        #expect(doc.readiness.first { $0.check == .worthSharing }?.state == .pass)
        // A significant edit unpins.
        doc.setText("Ideas come from reading after the walk, not from the walk.", for: .core)
        #expect(!doc.isCorePinned)
    }

    @Test func readyCheckStoresVerdictsAndOnlyAddsFeedback() async throws {
        try VaultStore.write("# My voice\n\nPlain and dry. No hype.\n", to: store.voiceURL)
        let doc = try makeDoc(post: "# Read after you walk\n\nWalking gives me nothing. Reading afterwards does. Leverage synergies.\n")
        #expect(doc.voiceDescribed)
        doc.setText("Ideas come from reading after the walk.", for: .core)
        fake.respond(#"{"verdict":"not yet","summary":"Close. One phrase isn't you.","delivers":{"pass":true,"reason":"It does."},"voice":{"pass":false,"reason":"One corporate phrase."},"items":[{"kind":"feedback","tag":"voice","text":"Corporate","anchor":"Leverage synergies."},{"kind":"edit","text":"no","before":"nothing","after":"little"}]}"#)
        await doc.checkReadiness()
        #expect(fake.lastPrompt.contains("does the body sound like the author"))
        #expect(doc.items.count == 1 && doc.items[0].tag == .voice && doc.items[0].anchor == "Leverage synergies.")
        #expect(doc.editorVerdict?.pass == false)
        var r = doc.readiness
        #expect(r.first { $0.check == .delivers }?.state == .pass)
        #expect(r.first { $0.check == .voice }?.state == .fail)
        // The author decides: dismissing the passage settles the voice check.
        doc.reject(doc.items[0].id, reason: "that's irony")
        r = doc.readiness
        #expect(r.first { $0.check == .voice }?.state == .pass)
    }

    @Test func polishIsOnlyDirectEdits() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk evry day.")
        fake.respond(#"{"items":[{"kind":"feedback","text":"Consider more detail"},{"kind":"edit","text":"Typo","before":"evry","after":"every"}]}"#)
        await doc.run(.polish, on: .post)
        #expect(doc.items.count == 1 && doc.items[0].kind == .edit)
        #expect(doc.items[0].typeLabel == "Edit · Polish")
        #expect(fake.argsLog.contains("--effort low"), "routine work runs at low effort")
        fake.respond(#"{"items":[]}"#)
        await doc.run(.feedback, on: .post)
        #expect(fake.argsLog.split(separator: "\n").last?.contains("--effort") == false, "judgment keeps the default")
    }

    @Test func checkClaimsSearchesTheWebAndKeepsOnlyLinksAndClaims() async throws {
        let doc = try makeDoc(post: "Walking 10,000 steps halves mortality. The Eiffel Tower opened in 1889.")
        fake.respond(#"{"items":[{"kind":"feedback","tag":"claim","text":"Studies show about 40%, not half.","anchor":"10,000 steps halves mortality","sources":[{"title":"JAMA 2020","url":"https://jamanetwork.com/x"},{"url":"not a url"}]},{"kind":"edit","text":"Official site","before":"opened in 1889","after":"[opened in 1889](https://toureiffel.paris/en)"},{"kind":"edit","text":"Reworded","before":"Walking","after":"Strolling"},{"kind":"feedback","text":"Nice post"}]}"#)
        await doc.run(.claims, on: .post)
        #expect(fake.argsLog.contains("--tools WebSearch,WebFetch --strict-mcp-config --allowedTools WebSearch,WebFetch"))
        #expect(fake.lastPrompt.contains("Fact-check the body."))
        #expect(doc.items.count == 2, "no rewording, no general feedback")
        let claim = try #require(doc.items.first { $0.tag == .claim })
        #expect(claim.sources == [Source(title: "JAMA 2020", url: "https://jamanetwork.com/x")])
        #expect(claim.typeLabel == "Claim feedback · Check claims")
        let link = try #require(doc.items.first { $0.kind == .edit })
        doc.accept(link.id)
        #expect(doc.text(.post).contains("[opened in 1889](https://toureiffel.paris/en)"))

        // Other actions stay offline.
        fake.respond(#"{"items":[]}"#)
        await doc.run(.feedback, on: .post)
        #expect(fake.argsLog.split(separator: "\n").last?.contains("--tools  --strict-mcp-config") == true)
    }

    @Test func findSourcesIsAboutTheSelection() async throws {
        let doc = try makeDoc(post: "The Eiffel Tower opened in 1889. I love it.")
        fake.respond(#"{"items":[{"kind":"edit","text":"Britannica","before":"opened in 1889","after":"[opened in 1889](https://britannica.com/e)"}]}"#)
        await doc.run(.sources, on: .post, selection: "The Eiffel Tower opened in 1889.")
        #expect(fake.lastPrompt.contains("Find sources for this passage") && fake.lastPrompt.contains("<passage>\nThe Eiffel Tower opened in 1889.\n</passage>"))
        #expect(doc.items.count == 1 && doc.items[0].source == .sources)
    }

    @Test func actionsFocusOnTheSelection() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day.")
        for action in [AIAction.feedback, .audience, .polish, .ideas] {
            fake.respond(#"{"items":[]}"#)
            await doc.run(action, on: .post, selection: "I walk every day.")
            #expect(fake.lastPrompt.contains("Limit this to this passage") &&
                    fake.lastPrompt.contains("<passage>\nI walk every day.\n</passage>"), "\(action)")
        }
        await doc.run(.feedback, on: .post)
        #expect(!fake.lastPrompt.contains("Limit this to this passage") && fake.lastPrompt.contains("overall verdict"))
        // Titles and whole-part ideas always look at everything.
        #expect(!AIAction.titles.usesSelection(on: .post) && !AIAction.ideas.usesSelection(on: .core))
        #expect(AIAction.ideas.usesSelection(on: .post) && AIAction.polish.selectionLabel(for: .core) == "Polish Selection")
    }

    @Test func fixesAreAlternativesForFeedback() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day. Mostly at night.")
        fake.respond(#"{"items":[{"kind":"feedback","tag":"voice","text":"Too vague","anchor":"Walking is good."}]}"#)
        await doc.run(.audience, on: .post)
        let feedback = doc.items[0]
        #expect(feedback.typeLabel == "Voice feedback · Audience feedback" && feedback.canSuggestFixes)

        fake.respond(#"{"items":[{"kind":"edit","text":"Be specific","before":"Walking is good.","after":"Walking clears my head."},{"kind":"edit","text":"Cut it","before":"Walking is good. ","after":""},{"kind":"edit","text":"Missing","before":"not there","after":"x"},{"kind":"feedback","text":"no"}]}"#)
        await doc.suggestFixes(feedback.id)
        #expect(fake.lastPrompt.contains("Too vague") && fake.lastPrompt.contains("alternative fixes"))
        var fixes = doc.children(of: feedback.id).filter(\.isActive)
        #expect(fixes.count == 2 && fixes.allSatisfy { $0.source == .fix && $0.kind == .edit }, "only edits that apply")

        // Asking again replaces the open ones; Claude sees them as rejected.
        fake.respond(#"{"items":[{"kind":"edit","text":"Night","before":"Walking is good.","after":"I walk at night."},{"kind":"edit","text":"Drop","before":" Mostly at night.","after":""}]}"#)
        await doc.suggestFixes(feedback.id)
        #expect(fake.lastPrompt.contains("Be specific"))
        fixes = doc.children(of: feedback.id).filter(\.isActive)
        #expect(fixes.map(\.text) == ["Night", "Drop"])

        // Applying one dismisses the rest and resolves the feedback.
        doc.accept(fixes[0].id)
        #expect(doc.text(.post).hasPrefix("I walk at night."))
        #expect(doc.item(fixes[1].id)?.status == .rejected)
        #expect(doc.item(feedback.id)?.status == .done)
    }

    @Test func flagsAreTheAuthorsAndClearCanKeepThem() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day.")
        fake.respond(#"{"items":[{"kind":"feedback","text":"A"},{"kind":"feedback","text":"B"}]}"#)
        await doc.run(.feedback, on: .post)
        #expect(doc.items.allSatisfy { !$0.isFlagged }, "Claude never ranks")
        doc.toggleFlag(doc.items[0].id)
        #expect(doc.flaggedCount(.post) == 1)
        #expect(doc.readiness.first { $0.check == .flagged }?.state == .fail)
        doc.clearItems(.post, keepFlagged: true)
        #expect(doc.items.count == 1 && doc.items[0].text == "A")
        doc.markDone(doc.items[0].id)
        #expect(doc.readiness.first { $0.check == .flagged }?.state == .pass)
    }

    @Test func extractMovesPassageIntoNewPost() async throws {
        let body = "# Walk\n\nWalking clears my head.\n\nAlso, note-taking apps are all broken, and here's why.\n\nSo I walk daily.\n"
        let doc = try makeDoc(post: body)
        fake.respond(#"{"items":[{"kind":"feedback","tag":"scope","text":"Interesting, but a second topic.","passage":"Also, note-taking apps are all broken, and here's why."},{"kind":"feedback","tag":"scope","text":"Bad passage","passage":"not in the text"}]}"#)
        await doc.run(.feedback, on: .post)
        #expect(fake.lastPrompt.contains("tagged \"scope\""))
        let scope = try #require(doc.items.first { $0.passage != nil })
        #expect(scope.anchor == scope.passage, "highlighted in the editor")
        #expect(doc.items.first { $0.text == "Bad passage" }?.passage == nil, "can't be cut, so no extract")

        fake.respond(#"{"items":[{"kind":"edit","artifact":"post","text":"Smooth","before":"So I walk daily.","after":"That's why I walk daily."}]}"#)
        let created = try #require(doc.extract(scope.id))
        #expect(doc.text(.post) == "# Walk\n\nWalking clears my head.\n\nSo I walk daily.\n")
        #expect(VaultStore.read(created.url(.post)) == "Also, note-taking apps are all broken, and here's why.\n")
        #expect(VaultStore.read(created.notes).contains("|Walk]]"))
        #expect(VaultStore.readJSON(PostMeta.self, from: created.meta)?.extractedFrom == doc.paths.name)
        #expect(doc.item(scope.id)?.status == .done)
        for _ in 0..<100 where doc.proposalCount(.post) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(doc.proposalCount(.post) == 1, "seam fix is only proposed")
        #expect(doc.text(.post).contains("So I walk daily."))
    }

    @Test func applyingOneOfSeveralThreadEditsKeepsTheRest() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day.")
        fake.respond(#"{"items":[{"kind":"feedback","text":"Tighten"}]}"#)
        await doc.run(.feedback, on: .post)
        let fb = doc.items[0].id
        fake.respond(session: "t1", #"{"reply":"Two fixes:","items":[{"kind":"edit","text":"a","before":"Walking is good.","after":"Walking helps."},{"kind":"edit","text":"b","before":"every day","after":"daily"}]}"#)
        await doc.send("How?", in: fb)
        let edits = doc.children(of: fb).map(\.id)
        #expect(edits.count == 2)

        doc.accept(edits[0])
        #expect(doc.item(fb)?.status == .open, "another option is still waiting")
        #expect(doc.item(edits[1])?.status == .open)
        #expect(doc.decorations(.post).map(\.id) == [edits[1]])

        doc.accept(edits[1])
        #expect(doc.item(fb)?.status == .done, "the last applied option resolves the feedback")
        #expect(doc.text(.post) == "Walking helps. I walk daily.")
    }

    @Test func editsLeftInResolvedThreadAreNotHighlightedAndGetCleared() async throws {
        let doc = try makeDoc(post: "Walking is good. I walk every day.")
        fake.respond(#"{"items":[{"kind":"feedback","text":"Flat opening"}]}"#)
        await doc.run(.feedback, on: .post)
        let fb = doc.items[0].id
        fake.respond(session: "t1", #"{"reply":"Try:","items":[{"kind":"edit","text":"x","before":"Walking is good.","after":"I walk."}]}"#)
        await doc.send("How?", in: fb)
        let edit = try #require(doc.children(of: fb).first?.id)
        #expect(doc.decorations(.post).map(\.id) == [edit])

        doc.markDone(fb)
        #expect(doc.decorations(.post).isEmpty, "the parent is resolved, so its leftover edit isn't highlighted")
        doc.clearItems(.post)
        #expect(doc.item(edit) == nil)
        #expect(doc.item(fb)?.status == .done)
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
        #expect(doc.displayTitle == "Test", "falls back to the folder name")
        fake.respond(##"{"items":[{"kind":"title","artifact":"post","text":"# The River Walk"},{"kind":"title","text":"\"Why I Walk\"","note":{"good":"Personal","bad":"Vague","perceived":"A diary entry"}}]}"##)
        await doc.run(.titles, on: .title)
        #expect(doc.items[0].titleNote == nil)
        #expect(doc.items[1].titleNote == TitleNote(good: "Personal", bad: "Vague", perceived: "A diary entry"))
        #expect(doc.topLevelItems(.title).map(\.text) == ["The River Walk", "Why I Walk"])
        #expect(fake.lastPrompt.contains("kind \"title\""))
        #expect(fake.lastPrompt.contains("core message"))
        #expect(doc.text(.title) == "")

        doc.accept(doc.items[1].id)
        #expect(doc.text(.post) == "# Why I Walk\n\nSomething about walking.\n")
        #expect(doc.displayTitle == "Why I Walk")

        #expect(doc.text(.title) == "Why I Walk")

        doc.accept(doc.items[0].id)  // replaces, doesn't stack
        #expect(doc.text(.post) == "# The River Walk\n\nSomething about walking.\n")
    }

    @Test func titleTabEditsPostHeading() async throws {
        let doc = try makeDoc(post: "Body.\n")
        doc.setText("My walk ", for: .title)
        #expect(doc.text(.post) == "# My walk\n\nBody.\n")
        #expect(doc.text(.title) == "My walk ", "what's typed is kept (trailing space) while editing")
        doc.reload()
        #expect(doc.text(.title) == "My walk ")

        try VaultStore.write("# Renamed in Obsidian\n\nBody.\n", to: doc.paths.url(.post))
        doc.reload()
        #expect(doc.text(.title) == "Renamed in Obsidian")

        doc.setText("", for: .title)
        #expect(doc.text(.post) == "Body.\n")
        #expect(doc.isEmpty(.title))
    }

    @Test func blurbIdeaWritesBlurb() async throws {
        let doc = try makeDoc(post: "x")
        fake.respond(#"{"items":[{"kind":"idea","text":"New post on walking [link]"}]}"#)
        await doc.run(.ideas, on: .blurb)
        doc.accept(try #require(doc.items.first).id)
        #expect(doc.text(.blurb) == "New post on walking [link]\n")
        #expect(FileManager.default.fileExists(atPath: doc.paths.folder.appendingPathComponent("blurb.md").path))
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

        // Consistency: the core changes direction; the title and body should get proposals.
        doc.autoSync = true
        doc.setText("Walking is good for you.", for: .core)
        doc.setText("# Morning walks\n\n" + doc.text(.post), for: .post)
        await doc.checkSync()  // establishes the core
        doc.setText("Podcasts on walks are fine; ideas come from reading afterwards, not from the walk.", for: .core)
        await doc.checkSync()
        #expect(doc.lastError == nil)
        for i in doc.items where i.source == .sync {
            print("SYNC:", i.artifact, i.kind, "|", i.text, "|", i.before ?? i.anchor ?? "", "→", i.after ?? "")
        }
        doc.clearItems(.core); doc.clearItems(.post); doc.clearItems(.title)
        doc.autoSync = false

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
        await doc.send("Give me two options for fixing this.", in: first.id)
        #expect(doc.lastError == nil)
        print("REPLY:", doc.messages(for: first.id).last?.text ?? "")
        for c in doc.children(of: first.id) { print("CHILD:", c.kind, c.status, "|", c.before ?? "", "→", c.after ?? "") }
        #expect(doc.item(first.id)?.threadId != nil)

        await doc.run(.titles, on: .title)
        let titles = doc.items.filter { $0.kind == .title }
        for t in titles { print("TITLE:", t.text, "|", t.titleNote.map { "\($0.good ?? "") / \($0.bad ?? "") / \($0.perceived ?? "")" } ?? "no note") }
        #expect(titles.allSatisfy { $0.titleNote != nil })
        #expect(titles.count >= 4)
        doc.accept(try #require(titles.first).id)
        #expect(doc.text(.post).hasPrefix("# \(titles[0].text)\n\n"))

        await doc.run(.ideas, on: .blurb)
        for b in doc.topLevelItems(.blurb) { print("BLURB:", b.text) }
        #expect(!doc.topLevelItems(.blurb).isEmpty)
    }

    @Test func realReadinessScopeAndExtract() async throws {
        let store = VaultStore(root: tempDir())
        try VaultStore.write("# My voice\n\nPlain, direct, a bit dry. Short sentences, first person. No hype, no corporate jargon.\n", to: store.voiceURL)
        let paths = try store.createPost(name: "Live ready")
        try VaultStore.write("""
        # Read after you walk

        For years I thought my morning walk was where ideas came from. It isn't. I tracked it for a month: \
        almost nothing I noted on a walk survived the day. What did survive came from the twenty minutes \
        of reading I do right after I get home. The walk empties my head; the reading fills it.

        Speaking of tracking, most habit-tracking apps are badly designed. They reward streaks instead of \
        outcomes, they nag, and their charts are useless. I've tried eleven of them and I could write a \
        whole essay on what's wrong with each one.

        In today's fast-paced world, it's crucial to leverage every opportunity to unlock your potential.

        So keep walking. But put a book by the door.
        """, to: paths.url(.post))
        let doc = PostDocument(paths: paths, store: store, git: nil,
                               runner: ClaudeRunner(claudePath: ClaudeRunner.locateClaude()))
        doc.setText("Walks don't give me ideas; the reading I do right after does.", for: .core)

        doc.pinCore()
        for _ in 0..<600 where doc.meta.verdicts?["worthSharing"] == nil { try await Task.sleep(for: .milliseconds(100)) }
        let worth = try #require(doc.meta.verdicts?["worthSharing"])
        print("WORTH:", worth.pass, "|", worth.reason, "|", worth.questions ?? [])

        await doc.checkReadiness()
        #expect(doc.lastError == nil)
        print("EDITOR:", doc.editorVerdict?.pass ?? false, "|", doc.editorVerdict?.reason ?? "")
        for r in doc.readiness { print("CHECK:", r.check.rawValue, r.state, "|", r.detail) }
        for i in doc.items { print("READY ITEM:", i.tag?.rawValue ?? "-", "|", i.text, "|", i.passage ?? i.anchor ?? "") }
        #expect(doc.items.contains { $0.tag == .voice }, "the corporate sentence should be flagged")
        #expect(doc.items.filter { $0.tag == nil }.count <= 3)

        // Scope: the habit-app paragraph is a detour.
        var scope = doc.items.first { $0.tag == .scope && $0.passage != nil }
        if scope == nil {
            await doc.run(.feedback, on: .post)
            for i in doc.items where i.tag == .scope { print("SCOPE:", i.text, "|", i.passage ?? "(no passage)") }
            scope = doc.items.first { $0.tag == .scope && $0.passage != nil }
        }
        let s = try #require(scope)
        let created = try #require(doc.extract(s.id))
        print("NEW POST:", VaultStore.read(created.url(.post)))
        print("BODY NOW:", doc.text(.post))
        #expect(!doc.text(.post).contains(s.passage!))
        try await Task.sleep(for: .milliseconds(300))
        for _ in 0..<600 where doc.isBusy(key: "seam") { try await Task.sleep(for: .milliseconds(100)) }
        for e in doc.items where e.kind == .edit { print("SEAM:", e.text, "|", e.before ?? "", "→", e.after ?? "") }
    }

    @Test func realFixes() async throws {
        let store = VaultStore(root: tempDir())
        let paths = try store.createPost(name: "Live fixes")
        try VaultStore.write("""
        # Read after you walk

        Walking is good for many reasons and lots of people do it. For years I thought my morning walk was \
        where ideas came from. It isn't. Almost nothing I noted on a walk survived the day. What did survive \
        came from the reading I do right after I get home.

        So keep walking. But put a book by the door.
        """, to: paths.url(.post))
        let doc = PostDocument(paths: paths, store: store, git: nil,
                               runner: ClaudeRunner(claudePath: ClaudeRunner.locateClaude()))
        await doc.run(.feedback, on: .post)
        let feedback = try #require(doc.items.first { $0.canSuggestFixes && $0.anchor != nil } ?? doc.items.first { $0.canSuggestFixes })
        print("FEEDBACK:", feedback.typeLabel, "|", feedback.text, "|", feedback.anchor ?? "")
        await doc.suggestFixes(feedback.id)
        #expect(doc.lastError == nil)
        let fixes = doc.children(of: feedback.id).filter(\.isActive)
        for f in fixes { print("FIX:", f.text, "|", f.before ?? "", "→", f.after ?? "") }
        #expect(fixes.count >= 2 && fixes.allSatisfy { $0.status == .open })
    }

    @Test func realClaimsCheck() async throws {
        let store = VaultStore(root: tempDir())
        let paths = try store.createPost(name: "Live claims")
        try VaultStore.write("""
        # Why I walk

        The Eiffel Tower was finished in 1925, the year my grandfather was born. Every morning I walk \
        past a copy of it. The Great Wall of China is visible from space with the naked eye, my teacher \
        told me, and I believed it for years. Walking clears my head more than coffee does.
        """, to: paths.url(.post))
        let doc = PostDocument(paths: paths, store: store, git: nil,
                               runner: ClaudeRunner(claudePath: ClaudeRunner.locateClaude()))
        let start = Date()
        await doc.run(.claims, on: .post)
        print("CLAIMS took", Int(Date().timeIntervalSince(start)), "s; error:", doc.lastError ?? "-")
        for i in doc.items {
            print("ITEM:", i.typeLabel, "|", i.text, "|", i.anchor ?? "", "|", i.before ?? "", "→", i.after ?? "")
            for s in i.sources ?? [] { print("   SRC:", s.title ?? "", s.url) }
        }
        #expect(doc.items.contains { $0.tag == .claim && ($0.anchor ?? "").contains("1925") })
    }
}
