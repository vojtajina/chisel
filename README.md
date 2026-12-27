# Chisel

A minimal Mac app for developing blog posts and essays with Claude, on top of your Obsidian vault.
Write in Chisel or in Obsidian (same files, live reload); Chisel adds structured AI review.

## Why

Chisel is for people who have ideas but find writing them up painful, especially the editing it
takes to make an idea crisp. Editing is hundreds of small decisions, and it's easy to lose the core
message along the way. It's also hard to tell when a piece is ready to ship.

So Chisel should be a **workflow more than an app**. It guides you from a raw idea to a finished
post: it keeps the core message in view, turns editing into small decisions you can make one at a
time, and helps you see when the piece is done. It should never get restrictive: you can always just
write, skip steps, or go back. Every feature should be judged by whether it makes that process less
painful.

⌘N (or the pencil at top left) opens a blank post ready for typing. Click the post title in the
toolbar to search and switch between all posts in the vault. Tabs: Core, Outline, Body, Title, Blurb.
The Title tab edits the body's first-line `# H1`, so post.md stays a complete post. Every tab is always editable: click and type. Claude's
feedback shows as dotted underlines and pending edits as soft red highlights (hover for the
suggestion); click one to see it in the side panel. Untouched new posts are discarded when you move on.

## Run

```sh
./scripts/bundle.sh && open build/Chisel.app   # or: swift run
```

First launch asks for your vault and offers to turn on history (a local git repo in the vault).
Requires the `claude` CLI, logged in with your subscription (path configurable in Settings).

## Personas

A persona is one blog or writing identity, with its own voice, audience and posts. Each one is a
folder: `<vault>/Writing/<Persona>/`. Switch personas or create a new one under **Chisel › Persona**;
switching changes which posts you see. New personas get default voice and audience files to fill in.
Posts that sat directly in `Writing/` (the layout before personas) are moved once into `Writing/Personal/`.

## Context for Claude

Two files per persona, editable in Obsidian (or via **Chisel › Persona**):

- `Writing/<Persona>/_context/voice.md`: who you are, your voice, values, do/don't rules
- `Writing/<Persona>/_context/audience.md`: who you write for

Both are sent with every request. Text in `<!-- comments -->` is ignored, and an unfilled template counts as empty.

## Model

Each post is a folder in its persona's folder, `<vault>/Writing/<Persona>/`:

```
2026-11-28-some-idea/
  core.md outline.md post.md blurb.md   # your content; post.md is the Body, its first-line `# H1` the Title
  notes.md                                       # optional raw notes, sent as context
  meta.json  items.json  threads/<id>.md         # Chisel's metadata
```

Everything Claude produces is an **item**: feedback, an idea, or an edit. You can:

- **Accept** it. A title becomes post.md's `# H1`. A core message, outline or blurb idea gets written into its file. An edit gets applied. Feedback is marked **Done** once you've addressed it.
- **Reject** it (✕), optionally with a reason. Claude sees rejections on later runs and won't repeat them.
- **Discuss** it in a thread. Anything Claude offers there that you could accept (options, rewrites, titles) comes back as a diff; **Apply** writes it into the text. Alternatives for the same passage are separate diffs, and applying one dismisses the rest. Applying the last open diff resolves the feedback it came from.

The side panel lists only what's still waiting on you. Resolved items leave it (history keeps them).
**Clear All** removes every unresolved item on the current tab.
The chat box at the bottom of the panel starts your own discussion about the current tab, or about
the text selected in the editor. Claude can answer with options and edits there too; **Close** ends it.

### Keeping the parts in sync

Core, Outline, Body and Title should agree. Chisel compares each with its text from the last time they
agreed. When one has changed enough to matter (not typo fixes), Claude checks whether the others still
fit and proposes edits for what doesn't (⟳ in the side panel). If the body has drifted from the core
message, it offers both directions: update the core, or bring the body back. Nothing changes until you
apply a proposal; ⌘Z or History reverts one you applied.

Checks run when you switch tabs, after you apply a change, and after 10 seconds without typing.
Tabs with proposed changes waiting show a small blue count.

Older posts with `title.md`/`nostr.md` are migrated automatically when opened.

Edits made in Obsidian are picked up live. Pending AI edits whose text you've changed are marked stale and can be regenerated.

## Shortcuts

| | |
|---|---|
| ⌘1–⌘5 | Core / Outline / Body / Title / Blurb |
| ⇧⌘F, ⇧⌘A, ⇧⌘I, ⇧⌘T, ⇧⌘P | Feedback, Audience feedback, Ideas/Suggest, Suggest titles, Polish |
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
