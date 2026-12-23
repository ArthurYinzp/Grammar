<p align="center">
  <img src="docs/images/icon.png" width="96" alt="Grammar icon">
</p>

<h1 align="center">Grammar</h1>

<p align="center">
  A private grammar checker for macOS.<br>
  Apple Intelligence checks your English on your Mac, and DeepSeek adds a second review with your own API key.
</p>

<p align="center">
  <a href="#build-from-source">Build from source</a> ·
  <a href="LICENSE">GPL-3.0</a>
</p>

![Grammar checks a sample note and shows suggested fixes](docs/images/screenshot.jpg)

> **Origin:** Grammar was originally cloned from [mebokihq/meboki](https://github.com/mebokihq/meboki) and has since been substantially modified.

## Features

- **Works in any app:** native text fields, Safari, Chrome and web editors such as Gmail, Notion, Slack, x.com and Obsidian.
- **Apple Intelligence, no download:** on macOS 26 with Apple Intelligence on, Apple's on-device model checks spelling, punctuation and basic local grammar first, directly on your Mac.
- **DeepSeek (BYOK):** Apple Intelligence handles local spelling, punctuation and basic grammar; DeepSeek (with your own API key) reviews the same text for complex sentence-level grammar, long or run-on sentences, clarity, academic style, translation and the AI rate.
- **Checks as you type,** or on demand with **⌃⌥G**.
- **Wavy underlines** by kind of mistake. Return applies every fix, Shift-Return applies one, and ⌘Z in your app undoes it.
- **Three popup styles:** glass card, anchored bubble, island under the menu bar.
- **Email coaching:** a local Email tab checks subject length, greeting and sign-off, clarity, requests, deadlines, length and confrontational wording when the text looks like an email.
- **Writing reports:** sentence variety, sticky sentences, overused words, repeated phrases, clichés, long paragraphs and local AI-style signals, all computed on this Mac.
- **Editable Skills:** more than 500 bundled English rules live as JSON in `~/Library/Application Support/Grammar/Skills`; edit or add `phrase`, `term` and `regex` rules, context guards and alternatives, and the running app reloads them without rebuilding.
- **My English level:** choose A2 to C2 in Settings › Writing, and rewrites and wording suggestions stay within words and grammar you would use yourself. Corrections are never limited.
- **Academic word lookup:** an academic rewrite lists the words it added. Press one to see how many research papers use it (OpenAlex, or Crossref); only that word is sent.
- **US and UK English,** casual mode for chat apps, per-app On / Casual / Off.
- **Your text stays local until you add a DeepSeek key.** DeepSeek keys are stored in your login Keychain.
- **No account, no telemetry.**

## Install

**Requirements:** Mac with macOS 14 or later. Apple Intelligence requires macOS 26 and Apple Intelligence turned on. DeepSeek is optional and uses your own API key.

1. Build and install Grammar locally with `Scripts/make-app.sh --install`, or drag a DMG built from this repository into Applications.
2. Open it. The Welcome window walks you through setup:
   - turn on Apple Intelligence where available, and optionally save a DeepSeek API key for the second review;
   - turn on Grammar in **System Settings › Privacy & Security › Accessibility** (needed to go on);
   - try it on a sample sentence.

Reopen the guide any time: right-click the menu-bar icon › Welcome Guide.

## Usage

When the menu-bar popover says **Ready**, type in any text field. Grammar checks when you pause and underlines mistakes. In fields it doesn't check automatically (search boxes, terminals, code editors), press **⌃⌥G**. With a selection, ⌃⌥G checks only the selection.

Click an underline to open the fix:

| Key | Action |
|---|---|
| Return | Apply all fixes |
| Shift-Return | Apply this fix |
| Tab | Ignore |
| ← → | Previous / next fix |
| Esc | Close (Esc again hides the underlines) |

Keep typing and the underlines follow the text; the sentence you edit is checked again when you pause.

## Settings

Click the menu-bar icon, then the gear (or press ⌘,).

| Pane | What you set |
|---|---|
| General | Popup style, apply keys, launch at login, menu-bar icon, check as you type, paragraph bar, updates |
| Appearance | Popup opacity, underline wave, color tone of underlines and popups |
| Writing | US or UK English, My English level, what to check (Spelling, Grammar, Full), Wording suggestions, Email report, Writing reports, readability, citations, style guide, deep checks, casual mode, protection, explanations, personal dictionary, snippets, muted rules |
| Skills | Enable, edit, add and restore JSON detection rules; bundled README and template live beside the files |
| Models | Apple Intelligence status; DeepSeek API key, model, connection test, balance and top-up link |
| Apps | On / Casual / Manual / Off per app |
| Shortcuts | Global check shortcut, reference list of panel/paragraph/snippet shortcuts, and every popup key |
| Privacy | What leaves this Mac and where it goes (DeepSeek; Crossref and OpenAlex for citation, similarity and word searches), DeepSeek retention notice, the daily update check in builds that have an updater, logs on/off (default off), short text snippets in logs (default off) |
| About | App version, changelog, welcome guide, issue tracker, GPL-3.0 licence notice, and the licence texts of everything in the app |

### DeepSeek with your own key

Settings › **Models**: save a DeepSeek API key (stored in your login Keychain), pick a DeepSeek model and press **Test**. When Apple Intelligence is available, it checks spelling, punctuation and basic local grammar on your Mac while DeepSeek reviews complex grammar, long sentences and higher-level writing in parallel. Where Apple Intelligence is unavailable, DeepSeek also handles the base pass. DeepSeek may retain what you send, so only save a key if you are comfortable with that.

The document panel (⌃⌥D) and the paragraph actions (⌃⌥P) send text only when you press a button. **Find a source** and **Check similarity** also send search words to Crossref and OpenAlex, the free indexes of scholarly works.

## Known limits

- Works where the app exposes its text through Accessibility. In Google Docs, enable **Tools › Accessibility › Turn on screen reader support** and **Turn on braille support**; other canvas-only editors without Accessibility text are not supported.
- Password fields and Secure Input are never read.
- If an app ignores Accessibility writes, Apply falls back to select and paste, then restores the clipboard.
- Some web and Electron fields don't report word positions: there's no underline, and the card opens below the field instead.
- Code pasted into a text field without a fence is found by line shape (comments, braces, declarations, imports, shell prompts, stack frames, JSON): runs of two or more such lines are left alone and the prose around them is checked. Short or unusual snippets (three lines with one clear code line, YAML, logs) can still be read as text. With "Protect names, code and links" off, nothing is left alone, and a field that is all code gets no automatic check. A selection is always checked as it is.
- Grammarly Desktop can capture Return. Click **Apply all** or pause Grammarly.

## Build from source

Needs Xcode 26 (selected with `xcode-select`) and a code-signing identity. Create a free self-signed one first: see [docs/self-signed-certificate.md](docs/self-signed-certificate.md).

```sh
Scripts/make-app.sh --install           # build, sign, copy to ~/Applications, open
Scripts/make-app.sh --debug --install   # DEBUG build with debug menus
```

Builds you make yourself have no auto-updater. Updates and releases: [docs/releasing.md](docs/releasing.md).

## Development

```sh
swift build                                       # app + core
swift test                                        # core unit tests (prompt, post-filters, diff)
.build/debug/Grammar --gallery                     # design component gallery, light + dark
.build/debug/Grammar --demo-popups --all           # card, toast, bubble and island with sample content
```

| Path | What it holds |
|---|---|
| `Packages/Core` | `GrammarCore`: prompt, Apple Intelligence and DeepSeek clients, post-filters, conflict arbiter, edit guard, word diff. No AppKit. |
| `Packages/Checks` | `GrammarChecks`: unified check kernel, offline rules, bundled/user JSON Skills, paragraph actions, and LLM span/document checks. No AppKit. |
| `Packages/Services` | `GrammarServices`: on-demand scholarly citation search, literature similarity and word lookup (Crossref, OpenAlex). No AppKit. |
| `App/Sources/Grammar` | The menu-bar app: Accessibility read and write, hotkey, underlines, popups, document panel, paragraph bar and settings. |
| `App/Sources/Grammar/Design` | Design tokens, Liquid Glass / blur surfaces, and shared UI components. |
| `eval/` | Model and prompt benchmark. See [eval/README.md](eval/README.md). |

Logs: `~/Library/Logs/Grammar/`.

## Contributing

Issues and pull requests are welcome.

- Run `swift test` before opening a pull request.
- Changes to the prompt, post-filters or model files need an `eval/` run; include the numbers in the pull request.
- Report security issues privately through this repository's vulnerability reporting.

## Licence

[GPL-3.0](LICENSE). Contributions are accepted under the same licence.

The word lists behind My English level and the academic word lookup keep their own licences: the CEFR-J Wordlist 1.5 (Yukio Tono,
Tokyo University of Foreign Studies), the Octanove Vocabulary Profile C1/C2 (CC BY-SA 4.0) and the New Academic Word List 1.2
(CC BY-SA 4.0). See [their sources and changes](Packages/Checks/Sources/GrammarChecks/Resources/WordLists/README.md). In the app,
Settings › About › **Licence texts…** opens the full texts, with the one of the Sparkle update framework.

Grammar is a rebranded and modified version of [Meboki](https://github.com/mebokihq/meboki). The original
project's copyright and GPL-3.0 notices remain in effect.
