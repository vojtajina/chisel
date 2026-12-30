# AGENTS.md

Notes for anyone (human or agent) working on Chisel's code. User-facing docs live in README.md.

## Product principles

- **A workflow, not an app.** Chisel guides a post from raw idea to shipped: keep the core message in
  view, turn editing into small decisions, make "done" visible. It must never get restrictive: the
  writer can always just type, skip steps or go back. Judge every feature by whether it makes that
  process less painful.
- **Simple, minimal, versatile.** What Sublime Text is for code and Linear for issues, Chisel is for
  writing: fast, quiet, keyboard-friendly, polished. The text stays at the centre. Power comes from a
  few primitives that combine, not from panels, settings or modes. Prefer removing or merging over
  adding. Apple-style UI.
- **The author decides.** The AI proposes; it never ranks items (only the user flags), never writes
  the core for you, and never changes text until the user applies something.
- **Model-agnostic.** User-facing text says "AI" or uses neutral wording, never a vendor or model name.
  Today the backend is the Claude Code CLI; keep vendor specifics inside the runner.

## Layout

Swift package, macOS 15, Swift 5 language mode.

- `Sources/WriterCore`: models, prompts, the AI runner, `PostDocument` (the `@Observable @MainActor`
  state of one open post), readiness, Markdown → HTML, logging. No UI.
- `Sources/WriterHarness`: the SwiftUI app (`AppModel`, `PostView`, `ItemsDrawer`, `WriterTextView`…).
- `Tests/WriterCoreTests`: swift-testing.
- `scripts/bundle.sh`: release build into `build/Chisel.app` (executable `Chisel`).
- `scripts/make-icon.sh`: fits `Resources/Chisel-final.png` (1024px master) to the macOS icon grid
  and writes `Resources/AppIcon.icns`, which `bundle.sh` copies into the app.

Swift gotchas: write regex literals as `#/…/#` (bare `/…/` doesn't compile in this mode). A static
constant on a `@MainActor` type that nonisolated code (e.g. `Prompts`) reads needs `nonisolated`.

## Build, run, test

```sh
pkill -x Chisel; ./scripts/bundle.sh && open build/Chisel.app   # rebuild and restart
swift run                                                       # debug build
swift test                                                      # unit + document flow, fake AI
WH_LIVE=1 swift test --filter Live                              # real CLI, slow, costs tokens
```

Unit tests use a fake CLI script that records its arguments (`args.log`) and stdin and returns
canned JSON (`fake.respond(json)`). Live tests are skipped without `WH_LIVE=1`.

The release app uses the `local.chisel` defaults domain and the debug build uses `WriterHarness`. To
check UI without touching a running Chisel, point the debug build at a test vault
(`defaults write WriterHarness vaultPath …`), run it, then `defaults delete WriterHarness`.

## Data model

Each post is a folder `yyyy-MM-dd-<name>` in `<vault>/Writing/<Persona>/`:

```
core.md outline.md post.md blurb.md   # content; post.md's first-line `# H1` is the Title tab
notes.md                              # optional raw notes, sent as context
meta.json items.json threads/<id>.md  # Chisel's metadata
```

- Persona context: `Writing/<Persona>/_context/voice.md` and `audience.md`, sent with every request.
  `<!-- comments -->` are stripped; an unfilled template counts as empty. `Length: 800–1500 words`
  enables the length check.
- Naming: a new post gets a working name from its title, or from the AI once there's enough text.
  When auto-naming is on, a title change renames the post and folder 2 s after typing stops.
- Untouched new posts are discarded when the user moves on.
- Obsidian edits are picked up live. Pending edits whose anchor text changed become `stale` and can be
  regenerated.
- History is an optional git repo in the vault.
- Thread files use `### Claude · <date>` headings for AI messages (`ThreadMessage.Role` raw value).
  That's the on-disk format; the UI shows "AI". Changing it needs a migration.

### Items

Everything in the side panel is an `Item` (`Models.swift`).

| Kind | What it is | Accepting it |
|---|---|---|
| feedback | A point to consider, often anchored to a passage | Moves to to-do; accept again when addressed |
| edit | `before` → `after` | Applies it |
| idea | A full option: core, outline, blurb, or an angle for the body | Writes it into its file (an angle becomes a to-do) |
| title | A title candidate with a short take | Sets the `# H1` |
| discussion | A thread the user started from the chat box | Closes it |

- Statuses: open, todo, rejected, done, stale. Resolved items stay in `items.json` so the AI sees past
  rejections; the panel shows only open/todo.
- Tags on feedback: `scope` (out of scope → "Extract into new post"), `voice` (judged against
  voice.md), `claim` (wrong, disputed or unverifiable fact; carries `sources`).
- `source` (`ItemSource`) records which action produced the item. The sidebar tooltip shows
  `typeLabel`.
- Selection: with text selected, every action except Titles (and Ideas on Core, Outline or Blurb,
  which replace the whole part) is limited to that passage (`AIAction.usesSelection(on:)`); the
  prompt adds the passage and asks for items anchored inside it.
- Polish and Simplify may only return edits (`AIAction.allows`). Check Claims and Find Sources may only
  return edits that add `](http` links, or claim feedback.
- Suggest fixes (wand): exactly `PostDocument.fixCount` (3) alternative edits as children of a
  feedback item. Applying one rejects its siblings and resolves the parent.
- Discussions: anything acceptable the AI offers in a thread comes back as child items. Applying the
  last open one resolves the parent.

### Sync and readiness

- Core, Outline, Body and Title are compared against a snapshot from the last time they agreed. A
  significant change (not typos) triggers a sync check that proposes edits (`source == .sync`). Body
  drift offers both directions. Checks run on tab switch, after applying a change, and after 10 s idle.
- Readiness (`Readiness.swift`): core pinned (a significant edit unpins it), core worth sharing (AI
  verdict on pin; asks 1–3 sharpening questions, never writes the core; the user can overrule), body
  and title exist, delivers the core (no open sync proposals plus the AI verdict), nothing flagged,
  sounds like you (off until voice.md is filled in), length. AI verdicts go stale when the judged
  text changes significantly. Results are cached on a hash of the inputs.
- "Is it ready?" re-checks delivery and voice and returns at most three blocking items as feedback.

## AI backend

`ClaudeRunner` shells out to the CLI: `-p --output-format json --json-schema … --system-prompt …
--tools <tools> --strict-mcp-config`, decoding `structured_output`.

- No tools by default (`--tools ""`), so the AI sees only the post and context. Only Check Claims and
  Find Sources (`AIAction.usesWeb`) enable `WebSearch,WebFetch`.
- Narrow, mechanical calls (sync, Polish, Simplify, fixes, worth-sharing, seam fix, regenerate) pass
  `--effort low`: noticeably faster, same quality in side-by-side runs. Calls that need judgment use
  the default.
- `--bare` can't be used: it skips the keychain, so the CLI reports "Not logged in".
- CLI startup costs about 1 s per call. Keep prompts compact (`Prompts.history` clips long text).
- Settings expose the CLI path and an optional model.

## Publishing

`MarkdownHTML.forSubstack` drops the H1, strips `%%comments%%`, HTML comments and `![[embeds]]`, turns
`[[a|b]]` into `b`, and renders every line as its own `<p>`, because Substack treats a pasted newline
as a new paragraph. Supports headings, lists, quotes, code, links, images and emphasis. Tables are
flagged (`hasTable`) and the UI warns. Substack has no publishing API, so the clipboard is the route.

## Debug log

`~/Library/Logs/Chisel/chisel.log` (Help › Show Debug Log; rolls to `chisel.1.log` at 5 MB). It logs
tabs, opened posts, item actions, AI calls with prompt size and duration, subprocesses, file changes
and errors. It never logs the user's text, only short item summaries. A watchdog pings the main thread
every 0.5 s and logs `HANG`. After 3 s it saves all stacks to `hang-<time>.txt` next to the log.
**When the user reports a freeze or bug, read the log first.**

## Working conventions

- Don't commit or push unless asked; the maintainer commits.
- Keep README.md short and for users. Put implementation detail here.
- No backwards-compatibility shims unless asked. Remove code rather than add it when possible.
- Run `swift test` after core changes. After UI changes, check the result visually.
