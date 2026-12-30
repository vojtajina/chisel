# Chisel

A quiet Mac app for turning ideas into finished blog posts, with an AI editor at your side.
It works on top of your Obsidian vault: same files, live reload, write in either.

## Why

Having ideas is easy. Writing them up is the painful part: hundreds of small editing decisions, a
core message that keeps slipping away, and no clear sign of when the piece is ready to ship.

Chisel helps you get from a raw idea to a finished post you're proud to ship.

## Principles

- **A workflow, not an app.** Keep the core message in view, turn editing into small decisions, and
  make "done" visible. Never get in the way: you can always just write, skip steps or go back.
- **Simple and quiet.** Chisel is to writing what Sublime Text is to code: fast, keyboard-friendly,
  polished. The text stays at the centre. A few building blocks that combine beat more panels,
  settings and modes.
- **You decide.** The AI suggests, and never changes your text until you say so.

## Features

- **Parts.** A post is a core message, an outline, a body, a title and a blurb. Work on any of them.
  When one changes, Chisel checks that the others still fit and proposes edits where they don't.
- **Diffs.** Every change the AI proposes is a diff: preview it in place, apply it with one click,
  undo it with ⌘Z. A note of feedback becomes three alternative diffs with one click.
- **Anchors.** Every suggestion is pinned to the passage it's about: underlined in the editor, one
  click from the list to the text and back.
- **Selection.** Select a passage and the chat and actions work on just that, using the rest as
  context.
- **Conversations.** Discuss any suggestion, or start your own chat. Whatever the AI offers comes back
  as diffs.
- **Your call.** Accept, reject (say why and the AI remembers), or flag what you must fix. The AI
  never ranks your work and never changes text on its own.
- **Done.** A short checklist in the status bar tells you when the post is ready to ship: the core is
  yours and worth sharing, the body delivers it, it sounds like you, nothing flagged is left.
- **Plain files.** Posts are Markdown in your Obsidian vault, with every version kept in a local git
  history you can browse and restore.


## Getting started

```sh
./scripts/bundle.sh && open build/Chisel.app
```

You need macOS 15 or later and an agent CLI, logged in (currently Claude Code; set its path in
Settings). On first launch, Chisel asks for your vault and offers to turn on history.

Each persona (one blog or writing identity) lives in `<vault>/Writing/<Persona>/`. Describe your voice
and audience in its `_context/voice.md` and `_context/audience.md`; the AI reads both on every
request. Switch or create personas under **Chisel › Persona**.

## Shortcuts

| | |
|---|---|
| ⌘1–⌘5 | Core, Outline, Body, Title, Blurb |
| ⇧⌘F ⇧⌘A ⇧⌘I ⇧⌘T ⇧⌘P | Feedback, Audience feedback, Ideas, Titles, Polish |
| ⇧⌘K | Check claims |
| ⇧⌘R | Is it ready? |
| ⇧⌘M | Flag or unflag the selected item |
| ⌘I | Show or hide the side panel |
| ⇧⌘E | Open in Obsidian |
| ⇧⌘C | Copy for Substack |
| ⌘N, ⌘O | New post, open post |

## Contributing

See [AGENTS.md](AGENTS.md) for how the app is built, tested and debugged.

## License

[MIT](LICENSE)
