# Chisel

A minimal Mac app for developing blog posts and essays with Claude, on top of your Obsidian vault.
Write in Chisel or in Obsidian (same files, live reload); Chisel adds structured AI review.

⌘N (or the pencil at top left) opens a blank post ready for typing. Click the post title in the
toolbar to search and switch between all posts in the vault. Every tab is always editable: click and type. Claude's
feedback shows as dotted underlines and pending edits as soft red highlights (hover for the
suggestion); click one to see it in the side panel. Untouched new posts are discarded when you move on.

## Run

```sh
./scripts/bundle.sh && open build/Chisel.app   # or: swift run
```

First launch asks for your vault and offers to turn on history (a local git repo in the vault).
Requires the `claude` CLI, logged in with your subscription (path configurable in Settings).

## Context for Claude

Two vault-wide files, created on first launch and editable in Obsidian (or via the Post menu):

- `Writing/_context/voice.md`: who you are, your voice, values, do/don't rules
- `Writing/_context/audience.md`: who you write for

Both are sent with every request. Text in `<!-- comments -->` is ignored, and an unfilled template counts as empty.

## Model

Each post is a folder in `<vault>/Writing/`:

```
2026-11-28-some-idea/
  core.md outline.md post.md blurb.md   # your content; the title is post.md's first-line `# H1`
  notes.md                                       # optional raw notes, sent as context
  meta.json  items.json  threads/<id>.md         # Chisel's metadata
```

Everything Claude produces is an **item**: feedback, an idea, or an edit. You can:

- **Accept** it. Feedback becomes a TODO. A title becomes post.md's `# H1`. A core message, outline or blurb idea gets written into its file. An edit gets applied.
- **Reject** it, optionally with a reason. Claude sees rejections on later runs and won't repeat them.
- **Discuss** it in a thread. Options come back as ideas, and concrete changes come back as edit hunks. Applying a hunk also resolves the TODO it came from.

Older posts with `title.md`/`nostr.md` are migrated automatically when opened.

Edits made in Obsidian are picked up live. Pending AI edits whose text you've changed are marked stale and can be regenerated.

## Shortcuts

| | |
|---|---|
| ⌘1–⌘4 | Core / Outline / Post / Blurb |
| ⇧⌘F, ⇧⌘I, ⇧⌘T, ⇧⌘P | Feedback, Ideas/Suggest, Suggest titles, Polish |
| ⌘I | Toggle items drawer |
| ⇧⌘E | Open current tab in Obsidian |
| ⌘N / ⌘O | New / open post |

## Icon

`Resources/Chisel-final.png` is the 1024px master. `scripts/make-icon.sh` fits it to the macOS icon
grid and writes `Resources/AppIcon.icns`, which `bundle.sh` puts in the app.

## Tests

```sh
swift test                                  # unit + document flow (fake claude)
WH_LIVE=1 swift test --filter LiveClaude    # real claude CLI smoke test
```
