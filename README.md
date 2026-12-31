# Sticky Note

A small glass to-do note that floats above every window on your Mac. It has a focus timer inside, and a cat may live on top of it.

[Русская версия](README.ru.md)

<p align="center"><img src="docs/cat.en.webp" width="420" alt="A note with tasks and a focus timer; a Siamese cat walks along its top edge and jumps down when a task is done"></p>

## What it does

- **Always in sight.** The note stays on top of other windows. Press <kbd>⌃</kbd><kbd>⌥</kbd><kbd>N</kbd> to hide or show it.
- **Your tasks, your place.** Keep them in a plain `todo.md` file or connect a list from Apple Reminders.
- **Details.** Every task can hold notes with headings, checklists and links.
- **Focus timer.** Pomodoro, Flowtime (take a break when you like) or no timer at all.
- **A cat.** Seven coats. It sleeps, stretches, watches the pointer and jumps for joy when you finish a task. It is off until you pick one in the menu.
- **15 languages**, light and dark themes, clear and tinted glass.

<p align="center"><img src="docs/focus.en.webp" width="420" alt="Starting the focus timer, finishing a task, taking a break"></p>

<p align="center"><img src="docs/hover.en.webp" width="640" alt="The cat wakes up and follows the pointer"></p>

The app follows the language of your system.

## Install

You need a Mac with Apple silicon, macOS 26 and Apple's command line tools (`xcode-select --install`).

```sh
git clone https://github.com/Sprytin/sticky-note.git
cd sticky-note
./build.sh
cp -R "Sticky Note.app" /Applications/
open "/Applications/Sticky Note.app"
```

There is no Dock icon: look for the note on the screen and its icon in the menu bar. Everything else, the cat included, is in that menu.

## Where tasks are kept

By default in `~/work/todo.md`, as an ordinary Markdown checklist you can edit anywhere:

```markdown
- [ ] Prepare for the meeting
    Notes are indented by four spaces
- [x] Answer the letters
```

To use Reminders instead, choose **Connect Reminders…** in the menu. The app makes no network requests of its own.

## Code

Swift, AppKit, SwiftUI and Metal, with no dependencies and no Xcode project: `build.sh` compiles everything.

| File | What is inside |
| --- | --- |
| `main.swift` | tasks, the note, the window and the menu |
| `details.swift` | the notes of a task |
| `focus.swift` | the timer |
| `cat.swift`, `cat-moves.swift`, `cat-drawing.swift` | the cat: behaviour, movement, drawing |
| `Resources` | translations and menu icons |

To try it on another file: `STICKY_FILE=/tmp/todo.md "Sticky Note.app/Contents/MacOS/StickyNote"`.

## Contact

[sprytin4job@gmail.com](mailto:sprytin4job@gmail.com)

## License

[Apache 2.0](LICENSE)
