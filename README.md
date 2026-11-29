# Writer

A minimal Mac app for developing blog posts and essays with Claude, on top of your Obsidian vault.
Obsidian stays the editor and sync layer; Writer reads the same files and adds structured AI review.

## Run

```sh
./scripts/bundle.sh && open build/Writer.app   # or: swift run
```

First launch asks for your vault and offers to turn on history (a local git repo in the vault).
Requires the `claude` CLI, logged in with your subscription (path configurable in Settings).

## Model

Each post is a folder in `<vault>/Writing/`:

```
2026-11-28-some-idea/
  post.md core.md outline.md title.md nostr.md   # artifacts: only your content
  notes.md                                       # optional raw notes, sent as context
  meta.json  items.json  threads/<id>.md         # Writer's metadata
```

Everything Claude produces is an **item**: feedback, an idea, or an edit. You can:

- **Accept** it. Feedback becomes a TODO. An idea for the title, core message, outline or Nostr announcement gets written into that file. An edit gets applied.
- **Reject** it, optionally with a reason. Claude sees rejections on later runs and won't repeat them.
- **Discuss** it in a thread. Options come back as ideas, and concrete changes come back as edit hunks. Applying a hunk also resolves the TODO it came from.

Edits made in Obsidian are picked up live. Pending AI edits whose text you've changed are marked stale and can be regenerated.

## Shortcuts

| | |
|---|---|
| ⌘1–⌘5 | Post / Core / Outline / Title / Nostr |
| ⇧⌘F, ⇧⌘I, ⇧⌘P | Feedback, Ideas/Suggest, Polish |
| ⌘I | Toggle items drawer |
| ⌘E | Edit current artifact in Obsidian |
| ⌘N / ⌘O | New / open post |

## Tests

```sh
swift test                                  # unit + document flow (fake claude)
WH_LIVE=1 swift test --filter LiveClaude    # real claude CLI smoke test
```
