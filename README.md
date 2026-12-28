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

### Feel

Chisel should be a simple, minimal tool that does one thing, creative writing, and is versatile
within it. What Sublime Text is for code and Linear is for issue tracking, Chisel should be for
writing: fast, quiet, keyboard-friendly, and polished in the details. The text stays at the centre,
the interface stays out of the way, and power comes from a few well-made primitives you can combine
rather than from more panels, settings or modes. When adding something, prefer removing or merging
over piling on.

⌘N (File › New Post) opens a blank post ready for typing. Click the post title in the toolbar to
search and switch between all posts in the vault. Tabs: Core, Outline, Body, Title, Blurb. Next to
the tabs: Open in Obsidian and Copy for Substack.

The side panel has two views, switched by the two buttons at the top right (click the one showing to
hide the panel; ⌘I too). **Review** starts with a row of **actions**, one icon per thing Claude can do
with the current tab (hover for its name), then lists what's waiting on you. **History** lists the
tab's saved versions: pick one to see what changed since, and restore it.

The Title tab edits the body's first-line `# H1`, so post.md stays a complete post. Every tab is always editable: click and type. Claude's
feedback shows as dotted underlines and pending edits as soft red highlights (hover for the
suggestion); click one to see it in the side panel. Untouched new posts are discarded when you move on.

## Run

```sh
./scripts/bundle.sh && open build/Chisel.app   # or: swift run
```

First launch asks for your vault and offers to turn on history (a local git repo in the vault).
Requires the `claude` CLI, logged in with your subscription (path configurable in Settings).
Narrow, mechanical calls (the sync check, Polish, Simplify, Suggest fixes, worth-sharing, the seam
fix, regenerating an outdated edit) run at low effort, which makes them noticeably faster with the same
results. Calls that need judgment (feedback, ideas, titles, Is it ready?, discussions) use your default.

## Personas

A persona is one blog or writing identity, with its own voice, audience and posts. Each one is a
folder: `<vault>/Writing/<Persona>/`. Switch personas or create a new one under **Chisel › Persona**;
switching changes which posts you see. New personas get default voice and audience files to fill in.

## Context for Claude

Two files per persona, editable in Obsidian (or via **Chisel › Persona**):

- `Writing/<Persona>/_context/voice.md`: who you are, your voice, values, do/don't rules
- `Writing/<Persona>/_context/audience.md`: who you write for

Both are sent with every request. Text in `<!-- comments -->` is ignored, and an unfilled template counts as empty.
A line like `Length: 800–1500 words` in either file turns on the length check (see below).

## Model

Each post is a folder in its persona's folder, `<vault>/Writing/<Persona>/`:

```
2026-11-28-some-idea/
  core.md outline.md post.md blurb.md   # your content; post.md is the Body, its first-line `# H1` the Title
  notes.md                                       # optional raw notes, sent as context
  meta.json  items.json  threads/<id>.md         # Chisel's metadata
```

A new post gets a working name (from its title, or from Claude once there's enough text), and its
folder is named `yyyy-MM-dd-<name>`. When you change the title, the name and folder follow it a
couple of seconds after you stop typing. You can still rename the post from the toolbar.

### Items

Everything in the side panel is an **item**. There are five kinds:

| Kind | What it is | Accepting it |
|---|---|---|
| **Feedback** | A point to consider, often anchored to a passage | You'll work on it; ✓ again when it's addressed |
| **Edit** | A concrete change, `before` → `after` | Applies it |
| **Idea** | A complete option: a core message, outline or blurb, or an angle for the body | Writes it into its file (an angle becomes a to-do) |
| **Title** | A title candidate with a quick take (works, risky, how it reads) | Sets post.md's `# H1` |
| **Discussion** | A conversation you started from the chat box | Closes it |

Feedback can carry a tag: **Out of scope** (a detour that could be its own post, see below),
**Voice** (doesn't sound like you, judged against voice.md) or **Claim** (a fact that's wrong,
disputed or unverifiable, with the sources Claude found).

Each item also records where it came from: an action (Feedback, Audience feedback, Ideas, Suggest
titles, Polish, Simplify, Check claims, Find sources), **Is it ready?**, the sync check, the seam fix after an extract, a
discussion, or **Suggest fixes**. Hover an item to see its kind and source. Polish and Simplify only
ever produce edits.

**Suggest fixes** (the wand icon on feedback) asks Claude for three alternative edits that each resolve the
feedback on their own. They appear under it; hover one to preview it, apply it, and the other two are
dismissed and the feedback is done. Click the wand again for three different ones.

### Checking facts

Claude normally works offline: it sees only your post and context. Two actions on the Body search
the web, and are slower for it (around half a minute, sometimes more):

- **Check Claims** (actions, ⇧⌘K; the whole body, or the selection) checks numbers, dates, quotes and
  named facts, never your opinions or experience. A claim that's wrong, disputed or unverifiable
  becomes **Claim** feedback with its sources; one that's right but unlinked gets an edit that adds
  an inline link, `[phrase](url)`, without changing your words. Everything fine: nothing to review.
- **Find Sources for Selection** proposes up to three links for the selected passage, or Claim
  feedback if the sources disagree with it.

On any item you can:

- **Accept** it (✓), as in the table above.
- **Reject** it (✕), optionally with a reason. Claude sees rejections on later runs and won't repeat them.
- **Discuss** it in a thread. Anything Claude offers there that you could accept (options, rewrites, titles) comes back as a diff; **Apply** writes it into the text. Alternatives for the same passage are separate diffs, and applying one dismisses the rest. Applying the last open diff resolves the feedback it came from.

Hover a proposed edit in the side panel to preview it in the editor: removed words in red, added in
green. Click ✓ to apply it; move away and the text is untouched.

The side panel lists only what's still waiting on you. Resolved items leave it (history keeps them).
**Flag** (⚑, ⇧⌘M) marks an item as must-fix before the post is done. Only you rank items; Claude never
does. Flagged items sit at the top and get a solid red underline in the editor. **Clear All** removes
every unresolved item on the current tab; **Clear Unflagged** keeps your flags.
The chat box at the bottom of the panel starts your own discussion about the current tab, or about
the text selected in the editor. Claude can answer with options and edits there too; **Close** ends it.

### Keeping the parts in sync

Core, Outline, Body and Title should agree. Chisel compares each with its text from the last time they
agreed. When one has changed enough to matter (not typo fixes), Claude checks whether the others still
fit and proposes edits for what doesn't (⟳ in the side panel). If the body has drifted from the core
message, it offers both directions: update the core, or bring the body back. Nothing changes until you
apply a proposal; ⌘Z or History reverts one you applied.

Checks run when you switch tabs, after you apply a change, and after 10 seconds without typing.
Tabs with anything waiting for you show a small blue dot.

### Getting to done

The hard part of writing is finishing, and it's hard to tell when a post is good enough. The status
bar shows a row of segments, one per check, and says **Ready to ship** when they all pass. Click it
for the list:

| Check | Decided by |
|---|---|
| Core message is yours | You **pin** the core (pin button on the Core tab). A significant edit unpins it. |
| Core is worth sharing | Claude, when you pin: non-obvious, specific, earned, valuable to your audience. If not, it asks 1–3 sharpening questions; it never writes a core for you. You can overrule it. |
| Body and title | Both exist |
| Body delivers the core | No open ⟳ proposals, and Claude agrees (from “Is it ready?”) |
| Nothing you flagged | No open flagged items |
| Sounds like you | Claude compares the body with voice.md and raises passages that don't sound like you. Once you've dealt with them, it passes. Off until voice.md is filled in. |
| Length | Within the persona's range, if one is set |

Claude's judgments go out of date when the text they judged changes significantly. **Is it ready?**
(actions, ⇧⌘R) asks Claude, as your editor, for a verdict: it re-checks delivery and voice and names at
most three things in the way, as ordinary feedback you can flag or dismiss. When the post is ready, it
says so.

Feedback also points out **out-of-scope** passages: good material that takes the post beyond its
core message. **Extract into new post** moves the passage word for word into a new draft of the same
persona (its notes link back) and cuts it from this one; if the cut leaves a rough seam, Claude
proposes a small edit for you to apply.

Edits made in Obsidian are picked up live. Pending AI edits whose text you've changed are marked stale and can be regenerated.

## Publishing

**Copy for Substack** (clipboard button next to the tabs, ⇧⌘C) copies the body as formatted
text, without the `# H1`: paste it into Substack's editor. On the Title tab it copies just the title, for Substack's title
field. Every line becomes its own paragraph, as if you'd pressed Return in Substack.
Headings, bold, italic, links, lists, quotes, code and images come through. Obsidian links become
plain text, and comments and embeds are dropped. Substack has no tables, so a table pastes as plain
text (you'll get a warning). Substack has no publishing API; this is the reliable route.

## Shortcuts

| | |
|---|---|
| ⌘1–⌘5 | Core / Outline / Body / Title / Blurb |
| ⇧⌘F, ⇧⌘A, ⇧⌘I, ⇧⌘T, ⇧⌘P | Feedback, Audience feedback, Ideas/Suggest, Suggest titles, Polish |
| ⇧⌘R | Is it ready? |
| ⇧⌘K | Check claims |
| ⇧⌘M | Flag / unflag the selected item |
| ⌘I | Hide / show the side panel |
| ⇧⌘E | Open current tab in Obsidian |
| ⇧⌘C | Copy for Substack |
| ⌘N / ⌘O | New / open post |

## Debug log

Chisel keeps a plain-text log at `~/Library/Logs/Chisel/chisel.log` (Help › Show Debug Log). It
records what happened, with times: tabs, opened posts, item actions, Claude calls with how long they
took, git and other subprocesses, files changed on disk, errors shown. Your text isn't logged, only
short item summaries. When the main thread stops responding, a watchdog logs `HANG`, and after 3
seconds it saves every thread's stack to `hang-<time>.txt` next to the log. The log rolls over at 5 MB
and keeps one previous file.

## Icon

`Resources/Chisel-final.png` is the 1024px master. `scripts/make-icon.sh` fits it to the macOS icon
grid and writes `Resources/AppIcon.icns`, which `bundle.sh` puts in the app.

## Tests

```sh
swift test                                  # unit + document flow (fake claude)
WH_LIVE=1 swift test --filter LiveClaude    # real claude CLI smoke test
```
