<p align="center">
  <img src="docs/images/icon.png" width="96" alt="Grammar icon">
</p>

<h1 align="center">Grammar</h1>

<p align="center">
  An English grammar checker for macOS that works in the apps you already write in.<br>
  Apple Intelligence checks on your Mac. DeepSeek adds a deeper review if you save your own API key.
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#usage">Usage</a> ·
  <a href="#build-from-source">Build from source</a> ·
  <a href="LICENSE">GPL-3.0</a>
</p>

![The Welcome window: a sample sentence with five mistakes, checked by Apple Intelligence](docs/images/screenshot.jpg)

> **Origin:** Grammar was originally cloned from [mebokihq/meboki](https://github.com/mebokihq/meboki) and has since been substantially modified.

## Features

**Checking**

- **Works across apps:** native text fields, Safari, Chrome and web editors such as Gmail, Notion, Slack, x.com and Obsidian. See [Known limits](#known-limits) for the exceptions.
- **Checks as you type** with wavy underlines colored by kind of mistake, or on demand with **⌃⌥G**.
- **More than 300 offline English rules and 1,100 common misspellings**, stored as [Skills](#skills) you can edit.
- **US and UK English**, a casual mode for chat apps, a personal dictionary and a setting for each app.
- **Three popup styles:** glass card, anchored bubble, or an island under the menu bar.

**Writing**

- **Paragraph actions (⌃⌥P):** Improve, Shorter, Formal, Casual or Academic rewrites, plus reader reactions and an AI rate.
- **Document panel (⌃⌥D):** writing reports, email coaching, tone, citations, similarity to academic literature, an estimated grade against your rubric, and rewrites.
- **My English level:** choose A2 to C2, and rewrites and wording suggestions aim for words and grammar you would use yourself. Corrections are never limited.
- **Academic word lookup:** an academic rewrite lists the words it added. Press one to see how many research papers use it.
- **Chinese to English:** with DeepSeek, Chinese passages in your text get an English translation as a suggestion.
- **Snippets (⌃⌥E):** expand your own abbreviations.

There is no Grammar account and no telemetry.

## Which model does what

Grammar needs at least one of the two. With neither, it checks nothing.

| | Apple Intelligence | DeepSeek (optional) |
|---|---|---|
| Runs | On your Mac | Online, with your own API key |
| Needs | macOS 26, a supported Mac and Apple Intelligence turned on | A DeepSeek API key with balance |
| Handles | Spelling, punctuation and basic grammar | Complex grammar, long sentences, clarity, academic style, translation, rewrites and the AI rate |

With both, they check the same text in parallel. Where Apple Intelligence is unavailable, DeepSeek also handles spelling and basic grammar.

With a key saved and **Use DeepSeek for checks** on (the default), the text being checked goes to DeepSeek, also while you type.

## Install

**Requirements:** macOS 14 or later, and one of the two models above.

- **Current version:** [build it from source](#build-from-source).
- **Published versions:** see [Releases](https://github.com/ArthurYinzp/Grammar/releases). They can be older than the source, so some features described here may be missing.

On first launch, the Welcome window helps you to:

1. set up Apple Intelligence, a DeepSeek key, or both;
2. turn on Grammar in **System Settings › Privacy & Security › Accessibility**, which it needs to read and correct text in other apps;
3. try it on a sample sentence.

To open it again, right-click the menu-bar icon and choose **Welcome guide…**.

## Usage

When the menu-bar popover says **Ready**, type in any text area. Grammar checks when you pause and underlines mistakes. Click an underline to open the fix.

| Shortcut | Action |
|---|---|
| ⌃⌥G | Check this field, or only the selection if there is one |
| ⌃⌥P | Paragraph actions for the paragraph with the caret |
| ⌃⌥D | Document panel |
| ⌃⌥E | Expand the snippet before the caret |

While a fix is open:

| Key | Action |
|---|---|
| Return | Apply all fixes (optional wording suggestions are left for you to decide) |
| Shift-Return | Apply this fix |
| Tab | Ignore |
| ← → | Previous / next fix |
| Esc | Close (Esc again hides the underlines) |

The ⌃⌥G shortcut and the popup keys can be changed in Settings › Shortcuts. ⌘Z in your app undoes a fix.

Search boxes and other single-line fields, terminals and code editors aren't checked automatically: press ⌃⌥G there. Password managers and remote desktops are off by default. Change any app in Settings › Apps.

### Skills

The offline rules are JSON files in `~/Library/Application Support/Grammar/Skills`. Edit them, or add your own `phrase`, `term`, `words`, `article` and `regex` rules, and the running app reloads them. Settings › Skills turns them on or off and restores the originals. The folder has its own README and a template.

### AI rate

The AI rate estimates how machine-written a text sounds. **It is not proof, and it can be wrong in both directions**, so don't use it to judge someone's work. Any English sentence gets a rate; under 150 words it is marked “Low confidence”, and under 50 words it says “strong” only when chat leftovers such as “As an AI language model” are in the text.

It is set to rather miss AI text than accuse a person. On public texts kept out of the fitting, the local model marked about 1% of human texts as “some”, and 4% of college application essays, the hardest kind; it noticed about one in eight AI texts. The longer the text, the better it works. AI text edited to sound human, and some of the newest models, mostly pass. Details: [eval/README.md](eval/README.md).

## Settings

Click the menu-bar icon, then the gear (or press ⌘,).

| Pane | What you set |
|---|---|
| General | Popup style, launch at login, menu-bar icon, underlines as you type, paragraph bar, logs (off by default, kept for 7 days) |
| Appearance | Popup opacity, underline wave, color tone |
| Writing | English variant, what to check, My English level, style options, reports, dictionary, snippets, muted rules |
| Skills | Offline rules: turn on or off, edit, add, restore |
| Models | Apple Intelligence status; DeepSeek key, model, connection test and balance |
| Apps | On / Casual / Manual / Off for each app |
| Shortcuts | Check shortcut and popup keys |
| About | Version, changelog, welcome guide, licences |

## Known limits

- **English only.** Other languages are skipped, apart from the Chinese translation above.
- **The app must expose its text through Accessibility.** Canvas-only editors that don't are not supported.
- **Google Docs** needs **Tools › Accessibility › Turn on screen reader support** and **Turn on braille support**.
- **No underlines in some web and Electron fields,** because they don't report word positions. The card opens below the field instead.
- **Some apps ignore Accessibility writes.** Grammar then selects and pastes the fix, and restores your clipboard.
- **Password fields and Secure Input are never read,** so nothing is checked there.
- **Code in a text field** is recognised by its shape and left alone, but short or unusual snippets, YAML and logs can still be read as prose. A selection is always checked as it is.
- **Grammarly Desktop can capture Return.** Click **Apply all**, or pause Grammarly.

## Build from source

You need Xcode 26 (selected with `xcode-select`) and a code-signing identity. A free self-signed certificate is enough: [create one first](docs/self-signed-certificate.md). Keep using the same one, or macOS asks for the Accessibility permission again.

```sh
git clone https://github.com/ArthurYinzp/Grammar.git
cd Grammar
Scripts/make-app.sh --install    # build, sign, copy to ~/Applications, open
```

Builds you make yourself have no auto-updater: pull and build again to update. For signed releases, see [docs/releasing.md](docs/releasing.md).

## Development

```sh
swift build                                  # app and packages
swift test                                   # all unit tests
.build/debug/Grammar --gallery               # design components, light and dark
.build/debug/Grammar --demo-popups --all     # popups with sample content
Scripts/make-app.sh --debug --install        # app with debug menus
```

| Path | What it holds |
|---|---|
| `Packages/Core` | `GrammarCore`: prompts, model clients, filters, check pipeline and diff. No AppKit. |
| `Packages/Checks` | `GrammarChecks`: offline rules, Skills, paragraph actions and DeepSeek checks. No AppKit. |
| `Packages/Services` | `GrammarServices`: Crossref and OpenAlex searches. No AppKit. |
| `App/Sources/Grammar` | The menu-bar app: reading and writing fields, underlines, popups, panels and settings. |
| `eval/` | Benchmarks for rules, prompts and models. See [eval/README.md](eval/README.md). |

[CLAUDE.md](CLAUDE.md) describes the architecture and its rules in detail.

## Contributing

[Issues](https://github.com/ArthurYinzp/Grammar/issues) and pull requests are welcome.

- Run `swift test` before opening a pull request.
- Changes to rules, prompts or filters need an `eval/` run; include the numbers in the pull request.
- Report security problems privately, as described in [SECURITY.md](SECURITY.md).

## Licence

[GPL-3.0](LICENSE). Contributions are accepted under the same licence.

Grammar is a rebranded and modified version of [Meboki](https://github.com/mebokihq/meboki). The original project's copyright and GPL-3.0 notices remain in effect.

The word lists behind My English level and the academic word lookup keep their own licences: the CEFR-J Wordlist 1.5 (Yukio Tono, Tokyo University of Foreign Studies), the Octanove Vocabulary Profile C1/C2 (CC BY-SA 4.0) and the New Academic Word List 1.2 (CC BY-SA 4.0). See [their sources and changes](Packages/Checks/Sources/GrammarChecks/Resources/WordLists/README.md). In the app, Settings › About › **Licence texts…** opens the full texts, including the one of the Sparkle update framework.
