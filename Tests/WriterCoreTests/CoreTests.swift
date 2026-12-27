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

@Suite struct TitleTests {
    @Test func extract() {
        #expect(PostTitle.extract("\n# Hello world\n\nBody") == "Hello world")
        #expect(PostTitle.extract("## Not h1\n") == nil)
        #expect(PostTitle.extract("Body first\n# Later") == nil)
        #expect(PostTitle.extract("") == nil)
    }

    @Test func setReplacesOrInserts() {
        #expect(PostTitle.set("New", in: "# Old\n\nBody\n") == "# New\n\nBody\n")
        #expect(PostTitle.set("New", in: "Body\n") == "# New\n\nBody\n")
        #expect(PostTitle.set("\"Quoted\"", in: "") == "# Quoted\n")
        #expect(PostTitle.set("# Hashed", in: "## Section\ntext") == "# Hashed\n\n## Section\ntext\n")
        #expect(PostTitle.remove(from: "# Old\n\nBody\n") == "Body\n")
        #expect(PostTitle.remove(from: "Body\n") == "Body\n")
    }

    @Test func legacyArtifactNamesDecode() throws {
        let json = #"["title","nostr","post","blurb","core"]"#
        let a = try JSONCoding.decoder.decode([Artifact].self, from: Data(json.utf8))
        #expect(a == [.title, .blurb, .post, .blurb, .core])
        #expect(Artifact.allCases == [.core, .outline, .post, .title, .blurb])
        #expect(Artifact.title.fileName == "post.md", "the title is post.md's H1")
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
}

@Suite struct VaultStoreTests {
    @Test func slugify() {
        #expect(VaultStore.slugify("Why I walk — every day!") == "why-i-walk-every-day")
        #expect(VaultStore.slugify("Čeština a kafe") == "cestina-a-kafe")
    }

    @Test func createPostLayout() throws {
        let store = VaultStore(root: tempDir())
        let date = ISO8601DateFormatter().date(from: "2026-11-28T12:00:00Z")!
        let p = try store.createPost(name: "Walking", date: date)
        #expect(p.name.hasSuffix("-walking"))
        #expect(FileManager.default.fileExists(atPath: p.url(.post).path))
        #expect(VaultStore.readJSON([Item].self, from: p.items) == [])
        #expect(VaultStore.readJSON(PostMeta.self, from: p.meta)?.stage == .idea)
        let p2 = try store.createPost(name: "Walking", date: date)
        #expect(p2.folder != p.folder)
        #expect(store.isPostFolder(p.folder))
        #expect(store.relativePath(p.url(.post)) == "Writing/\(p.name)/post.md")
    }

    @Test func listsPostsNewestFirst() throws {
        let store = VaultStore(root: tempDir())
        let old = try store.createPost(name: "Old")
        try VaultStore.write("# Old one\n\nText", to: old.url(.post))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: old.url(.post).path)
        let new = try store.createPost(name: "New")
        store.ensureContextFiles()  // creates _context, which must not be listed
        let posts = store.listPosts()
        #expect(posts.map(\.folder) == [new.folder, old.folder])
        #expect(posts.map(\.displayTitle) == ["New", "Old one"])
    }

    @Test func contextFilesSeededAndTemplateCountsAsEmpty() throws {
        let store = VaultStore(root: tempDir())
        store.ensureContextFiles()
        #expect(VaultStore.read(store.voiceURL).contains("## Voice & tone"))
        #expect(store.voiceText() == "", "an untouched template is sent as empty")
        #expect(store.audienceText().hasPrefix("# My audience\n\nCurious"))
        #expect(!store.audienceText().contains("<!--"))

        try VaultStore.write("# My voice\n<!-- hint -->\n## Tone\nDry, short sentences.\n", to: store.voiceURL)
        #expect(store.voiceText() == "# My voice\n\n## Tone\nDry, short sentences.")

        // Existing files are never overwritten.
        store.ensureContextFiles()
        #expect(store.voiceText().contains("Dry"))
    }

    @Test func legacyMetaWithPersonaDecodes() throws {
        let json = #"{"createdAt":"2026-11-28T12:00:00Z","persona":"general","stage":"drafting","updatedAt":"2026-11-28T12:00:00Z"}"#
        let meta = try JSONCoding.decoder.decode(PostMeta.self, from: Data(json.utf8))
        #expect(meta.stage == .drafting)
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

@Suite struct SchemaTests {
    @Test func schemasAreValidJSON() throws {
        for s in [Prompts.itemsSchema, Prompts.threadSchema, Prompts.nameSchema] {
            _ = try JSONSerialization.jsonObject(with: Data(s.utf8))
        }
    }
}

@Suite struct AudiencePromptTests {
    @Test func audienceFeedbackAppliesAndAsksForReaderPerception() {
        #expect(AIAction.audience.applies(to: .post) && AIAction.audience.applies(to: .title))
        #expect(!AIAction.audience.applies(to: .outline))
        let t = Prompts.task(.audience, .blurb)
        #expect(t.contains("audience") && t.contains("targeting \"blurb\""))
    }
}

@Suite struct SimplifyPromptTests {
    @Test func scopesToSelectionWhenGiven() {
        let whole = Prompts.task(.simplify, .post)
        #expect(whole.contains("Simplify the body"))
        #expect(!whole.contains("<passage>"))
        let part = Prompts.task(.simplify, .post, selection: "A rather convoluted sentence.")
        #expect(part.contains("<passage>\nA rather convoluted sentence.\n</passage>"))
    }
}

@Suite struct PersonaTests {
    @Test func migratesFlatLayoutIntoPersona() throws {
        let base = VaultStore(root: tempDir())
        let post = try base.createPost(name: "Old post")
        try VaultStore.write("Dry.", to: base.voiceURL)
        try VaultStore.write("unrelated", to: base.writingURL.appendingPathComponent("_other/keep.md"))

        let moved = try base.migrateToPersona(named: "Personal")
        #expect(moved.count == 4)
        #expect(try base.migrateToPersona(named: "Personal").isEmpty, "only once")
        let personal = base.with(persona: "Personal")
        #expect(personal.listPosts().map(\.folder.lastPathComponent) == [post.name])
        #expect(personal.voiceText() == "Dry.")
        #expect(FileManager.default.fileExists(atPath: base.writingURL.appendingPathComponent("_other/keep.md").path))
        #expect(base.listPersonas() == ["Personal"])
    }

    @Test func createAndSeparatePersonas() throws {
        let base = VaultStore(root: tempDir())
        #expect(base.listPersonas().isEmpty)
        let work = try base.createPersona("  Work / blog ")
        #expect(work == "Work   blog")
        #expect(throws: VaultStore.PersonaError.self) { try base.createPersona(work) }
        #expect(throws: VaultStore.PersonaError.self) { try base.createPersona(" ./ ") }
        _ = try base.createPersona("Personal")
        #expect(base.listPersonas() == ["Personal", "Work   blog"])

        let w = base.with(persona: work), p = base.with(persona: "Personal")
        #expect(FileManager.default.fileExists(atPath: w.voiceURL.path))
        #expect(FileManager.default.fileExists(atPath: w.audienceURL.path))
        _ = try w.createPost(name: "Work thing")
        #expect(w.listPosts().count == 1)
        #expect(p.listPosts().isEmpty, "posts belong to one persona")
        #expect(base.listPersonas().count == 2, "posts aren't personas")
    }
}

@Suite struct SyncGateTests {
    @Test func smallChangesDontCountBigOnesDo() {
        #expect(!Sync.isSignificant(.core, old: "Walking clears the mind.", new: "Walking clears the  mind!"))
        #expect(!Sync.isSignificant(.core, old: "Walking clears the mind.", new: "Walking clears the minds."))
        #expect(Sync.isSignificant(.core, old: "Walking clears the mind.", new: "Running sharpens the mind."))
        #expect(!Sync.isSignificant(.title, old: "Why I walk", new: "Why I Walk"))
        #expect(Sync.isSignificant(.title, old: "Why I walk", new: "Slow walks, fast ideas"))
        let body = String(repeating: "I walk every morning and think about things. ", count: 20)
        #expect(!Sync.isSignificant(.post, old: "# A\n\n" + body, new: "# Totally different title\n\n" + body),
                "the title is tracked separately")
        #expect(!Sync.isSignificant(.post, old: body, new: body + "Really."))
        #expect(Sync.isSignificant(.post, old: body, new: body + String(repeating: "Running is better than walking. ", count: 6)))
        #expect(Sync.isSignificant(.outline, old: "", new: "- one\n- two\n- three"))
    }
}

@Suite struct ReadinessTests {
    func input(core: String = "", post: String = "", meta: PostMeta = PostMeta(), items: [Item] = [],
               voice: Bool = true, length: LengthRange? = nil) -> ReadinessInput {
        ReadinessInput(texts: [.core: core, .post: post, .title: PostTitle.extract(post) ?? ""], meta: meta,
                       items: items, voiceDescribed: voice, length: length)
    }

    func state(_ results: [CheckResult], _ c: ReadinessCheck) -> CheckState? {
        results.first { $0.check == c }?.state
    }

    @Test func lengthRangeParsing() {
        #expect(LengthRange.parse("# Audience\n\nLength: 800–1,500 words\n") == LengthRange(min: 800, max: 1500))
        #expect(LengthRange.parse("- **Target length:** 600 to 900 words") == LengthRange(min: 600, max: 900))
        #expect(LengthRange.parse("I like length in posts") == nil)
        #expect(LengthRange.parse("Length: 900-600 words") == nil)
    }

    @Test func emptyPostHasNothingPassingButFlagsAndOffChecks() {
        let r = Readiness.evaluate(input(voice: false))
        #expect(state(r, .corePinned) == .fail)
        #expect(state(r, .worthSharing) == .pending)
        #expect(state(r, .written) == .fail)
        #expect(state(r, .flagged) == .pass)
        #expect(state(r, .voice) == .off && state(r, .length) == .off)
        #expect(!Readiness.isReady(r))
    }

    @Test func pinSurvivesSmallEditsNotBigOnes() {
        var meta = PostMeta()
        meta.pinnedCore = Sync.comparable(.core, "Ideas come from reading after the walk.")
        #expect(Readiness.isCorePinned(meta, core: "Ideas come from reading after a walk."))
        #expect(!Readiness.isCorePinned(meta, core: "Walking itself is where the ideas show up for me."))
        #expect(!Readiness.isCorePinned(PostMeta(), core: "Anything"))
    }

    @Test func everythingPassingIsReadyAndVerdictsGoStale() {
        let core = "Ideas come from reading after the walk."
        let post = "# Read after you walk\n\nI used to think walking gave me ideas. It doesn't; reading afterwards does.\n"
        var meta = PostMeta()
        meta.pinnedCore = Sync.comparable(.core, core)
        let texts: [Artifact: String] = [.core: core, .post: post]
        meta.verdicts = [
            "worthSharing": Verdict(pass: true, reason: "Specific.", basis: Readiness.basis([.core], texts)),
            "delivers": Verdict(pass: true, reason: "Yes.", basis: Readiness.basis([.core, .post], texts)),
            "voice": Verdict(pass: true, reason: "Sounds right.", basis: Readiness.basis([.post], texts)),
        ]
        let r = Readiness.evaluate(input(core: core, post: post, meta: meta, length: LengthRange(min: 5, max: 100)))
        #expect(Readiness.isReady(r), "\(r.filter { $0.state != .pass })")

        // A flagged item blocks; a voice item blocks until dealt with.
        let flagged = { var i = Item(artifact: .post, kind: .feedback, text: "x"); i.flagged = true; return i }()
        #expect(state(Readiness.evaluate(input(core: core, post: post, meta: meta, items: [flagged])), .flagged) == .fail)
        let voiceItem = { var i = Item(artifact: .post, kind: .feedback, text: "generic"); i.tag = .voice; return i }()
        #expect(state(Readiness.evaluate(input(core: core, post: post, meta: meta, items: [voiceItem])), .voice) == .fail)

        // Rewriting the body outdates delivers and voice.
        let rewritten = "# Read after you walk\n\nThis is a completely different body now about cooking pasta at home with friends, sauces, timing and the joy of feeding people.\n"
        let r2 = Readiness.evaluate(input(core: core, post: rewritten, meta: meta))
        #expect(state(r2, .delivers) == .pending && state(r2, .voice) == .pending)
        #expect(state(r2, .worthSharing) == .pass)
    }

    @Test func failingVerdictCanBeOverridden() {
        let core = "Walking is good for you."
        var meta = PostMeta()
        meta.pinnedCore = Sync.comparable(.core, core)
        var v = Verdict(pass: false, reason: "A truism.", questions: ["What did you find?"],
                        basis: Readiness.basis([.core], [.core: core]))
        meta.verdicts = ["worthSharing": v]
        let failing = Readiness.evaluate(input(core: core, meta: meta)).first { $0.check == .worthSharing }!
        #expect(failing.state == .fail && failing.canOverride && failing.questions == ["What did you find?"])
        v.overridden = true
        meta.verdicts = ["worthSharing": v]
        #expect(state(Readiness.evaluate(input(core: core, meta: meta)), .worthSharing) == .pass)
    }

    @Test func cuttingTidiesWhitespace() {
        #expect(PostDocument.cut("Second para.", from: "First para.\n\nSecond para.\n\nThird para.\n") == "First para.\n\nThird para.\n")
        #expect(PostDocument.cut("Detour here.", from: "One. Detour here. Two.") == "One. Two.")
        #expect(PostDocument.cut("End.", from: "Start.\n\nEnd.\n") == "Start.\n")
        #expect(PostDocument.cut("Start.", from: "Start.\n\nEnd.\n") == "End.\n")
    }
}
