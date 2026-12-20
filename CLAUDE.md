# CLAUDE.md

Guidance for Claude Code when working in this repository.

## What this is

**Grammar** is an open-source (GPL-3.0), Grammarly-like grammar checker for macOS. It checks English text in any app's text field with Apple's built-in on-device model (macOS 26+), and with DeepSeek when the user saves an API key; with neither, nothing is checked. Text leaves the Mac only with a saved key. A menu-bar app for Apple Silicon, macOS 14+.

Quick start: `swift build && swift test`, then `Scripts/make-app.sh --install` to try the real app. The rules that matter most: all ranges are UTF-16, never write text you haven't verified, never read secure fields (see [Rules and invariants](#rules-and-invariants)).

### Check flow

- **Hotkey:** **⌃⌥G** checks the focused field, or the selection if there is one.
- **One-shot manual review:** a hotkey check waits for the base pipeline, enabled writing/span checks and the remote reviewer, merges them, and consolidates non-overlapping pending fixes within each sentence into one edit before opening the review. Applying Grammar's own fixes does not immediately re-check the corrected sentence; a live re-check runs only after the user types again.
- **Automatic check** (`ActiveSurfaceHub` / `FocusTracker`, needs a usable model and "Underline mistakes as I type"): one shared AX observer captures an immutable text/selection snapshot per focus or edit event; caret-only moves reuse the text and refresh only the selection. The focused editable text area is checked after a typing pause or on focus. Underlines only; Esc mutes the field until focus moves; ignored fixes stay ignored (`IgnoredFixes`).
- **Live review:** after a whole-field check, typing keeps the review: fixes follow the text and edited sentences are checked again after a pause (`CheckScheduler`). With a selection, typing ends the review.
- **Fix keys** (defaults; every one can be changed in Settings › Shortcuts, `PopupKeyMap` in Core): ⏎ applies all, ⇧⏎ this one, ⇥ ignores, ← → move, Esc closes. Esc with no popup, or leaving the field, clears the underlines.
- **Skipped automatically:** single-line fields (except prose fields that only report as single-line: the Messages composer, Reminders titles and notes; `AX.isProseTextField`), apps set to Manual or Off (`AppRules`: terminals and code editors Manual, password managers and remote desktops Off), fields that hold nothing but code (`CodeDetector`; a field with prose and code is checked, its code blocks protected), and text that isn't English (`CheckOptions.skips`, from `LanguageDetector`'s sentence labels): Grammar checks English only.

### Reading and writing fields

- **The check flow reads and writes through a `TextSurface`** (`TextSurface.swift`), never a raw element: one field (`SingleFieldSurface`, the `AX` helpers below on one element) or a document made of several fields (`CompositeSurface`). `SurfaceResolver` picks the surface with strategies that recognise the Accessibility tree's shape, never an app name, and falls back to the single field, so apps without a strategy keep the plain path. LibreOffice Writer gives one `AXTextArea` per paragraph on screen: `SiblingParagraphsStrategy` joins them (`SegmentMap` in Core), a write goes to one paragraph, and only while the document still holds exactly the text the fix positions refer to (`replace(expected:)`). Notion gives one editable text area per block, nested in wrappers inside a page-wide editing root: `NestedBlocksStrategy` joins the blocks near the screen (`BlockListShape` in Core; code blocks and the page title are left out), with `CompositeSurface.Traits` for what differs (clip to the root, blocks with no frame height get no underline, late positions, one editing host for the paste focus check). Google Docs (canvas) shares its text only with Tools › Accessibility › braille support on, as a hidden copy of the text around the caret: `MirrorStrategy` takes it, `MirrorSurface` maps the copy's positions onto the page (`MirrorGeometry`) and follows the copy when Docs moves its window (`TextWindow`); with braille support off, ⌃⌥G says how to turn it on (`AXError2.brailleSupportOff`).
- **Behaviour that differs between field kinds is a surface trait**, asked by the flow: `textFollowsScroll` (the text changes on scroll: follow it before measuring and between Apply all writes; a single field learns it at run time when its text changes right after a scroll with no key pressed, `ScrollChangeDetector`, as Obsidian's CodeMirror does, and such a change is re-checked at once from the sentence cache), `carry` (move fixes by paragraph identity, `FixList.followParagraphs`, instead of a whole-text diff), `settlesLate` (positions lag after a scroll: show underlines once two measurements agree), `placesCaretAfterReview`, `popupGlidesAfterApply` (after Apply the card glides to the next fix; off for Google Docs, where it hides for the paste write and pops in on the next fix once underlined). Add a strategy or a trait for a new app; don't add bundle-ID checks to the check flow (`Flow/`, `Review/`).
- Inside a surface, read text, selection and bounds only through `AX.text` / `AX.selection` / `AX.select` / `AX.bounds(el, range, text:)`, never `kAXValueAttribute` directly.
- Chromium `contenteditable` (x.com, Gmail, Notion, Slack, Obsidian) is measured through its static-text leaves (`TextLeafMap`). Mail compose (WebKit `AXWebArea`) uses text markers and is written by select + paste.
- Apps that give no text bounds get the card below the field instead of underlines.

### UI

- **Popups** (Settings › General): glass card, anchored bubble, or island (a dark capsule under the menu bar that takes ⏎ ⇧⏎ ⇥ ← → Esc and passes other keys on). Card and bubble show messages and the done line as glass toasts.
- **Menu bar:** left-click opens the popover (status, Check focused field, Underline as I type, Pause in {App}, Improve, model row, and Ollama monitor when Ollama is enabled); right-click opens the context menu.
- **Settings** (⌘,): General, Appearance (`ColorTone`, `DS.tone`; popup opacity `DS.popupOpacity`, underline wave `DS.underlineCurve`), Writing, Skills, Models (Apple Intelligence; Ollama; DeepSeek key, model, balance), Apps (On / Casual / Manual / Off), Shortcuts, Privacy, About.
- **Skills** (Settings › Skills): editable `*.skill.json` files in `~/Library/Application Support/Grammar/Skills`, shipped from `GrammarChecks/Resources/Skills`. Schema v1 has `phrase`, `term` and ICU `regex` classes, optional `before`/`after` context regexes and alternative replacements. More than 350 bundled English rules cover spelling, grammar, punctuation, email clarity/tone, conciseness, business and academic wording, inclusive language, plain language and repetition. `SkillCatalog` validates and precompiles rules; `SkillCheck: ParagraphCheck` runs them through the same registry, protected-token filters and cache as built-in checks. `SkillsStore` seeds bundled files, keeps unmodified built-ins updated, preserves user edits, watches the folder and is the single activation point. Algorithmic checks (email structure, writing reports, readability metrics, citations, AI-style signals, cloud prompts) stay in the app engine.
- **English only:** the interface and the checks are English. `LanguageDetector` is only a generic boundary check: English enters the check, clearly non-English text is skipped (`TextLanguage`: english, other, unsure), and ambiguous/short text stays on the English path. There are no per-language thresholds or language-specific post-filters.
- **Writing settings:** the English variant (US/UK) picks the prompt once per session. Check for, Casual mode and Protect names/code/links are post-filters on the reply (`EditFilter`), never prompt text. Oxford comma (default off) is one too: off drops fixes that add a serial comma, on keeps them and drops removals (`SerialComma`).
- **Onboarding:** first launch opens the Welcome window (Apple Intelligence / DeepSeek setup, Accessibility with a live-detected grant, sample check, popup style). Reopen from the right-click menu or Settings › About.
- Windows the app opens on its own (notices, updates) never activate it, so the keyboard stays in the app being typed in.

### Models and cloud

- **Apple Intelligence (macOS 26+):** `AppleModelClient` (`FoundationModels`): a fresh `LanguageModelSession` per chunk, the same prompt as instructions, greedy, permissive-transformation guardrails; refusals and per-text limits leave the sentence unchanged, a lost model stops the check. Which backend a check uses is `ModelBackend.choose` (Core: Apple's model, else DeepSeek with a key, else none); `ModelController.backend()` is the one factory. The framework is weak-linked: everything behind `#if canImport(FoundationModels)` and `#available(macOS 26, *)`. DEBUG: `--apple-model <state>` or `GRAMMAR_APPLE_MODEL=<state>` forces the availability (available, notEnabled, modelNotReady, deviceNotEligible, osTooOld).
- **DeepSeek (BYOK, opt-in):** Chat Completions (`ChatCompletionsClient`, made by `CloudClient.make`). Saving a key enables it; Settings › Models also has `onlineChecksEnabled` (default on for existing behavior), and turning it off keeps automatic/hotkey checks on this Mac. `ModelController` reads the key from the Keychain once, off the main thread (the Keychain may ask the user first), and nothing else reads it. 408/429/5xx, transient URL failures and blank JSON get exponential-backoff retries; auth/billing/model errors remain fatal.
- **Dual mode:** Apple's model fixes spelling, capitalization, punctuation and basic local grammar; DeepSeek reviews the same paragraph in parallel for complex sentence-level grammar, long/run-on sentences, clarity, academic style, translation and the AI rate (`AdvancedChecker`). The prompt is assembled from only the enabled advanced kinds; the fixed system prompt keeps the provider prefix cache warm, while `<writing_context>` in the user message carries variant/audience/tone/style rules/personal dictionary and is part of the cache key. Review fixes are verified unique quotes, carry `FixSource.advanced` and a stable rule id, and never replace an overlapping pending Apple/basic fix; a later local pass may promote a basic fix over an overlapping pending review fix. Runs on ⌃⌥G, automatic and live passes; paragraphs are cached. With no online checks, Apple stays local; explicit document/paragraph DeepSeek buttons are still user-initiated. The AI rate shows in the card footer.
- Long fields: benchmark page `docs/bench/long-field-300-fixes.html` (first check ~4 s, Apply all ~28 s). Apply all writes one group per paragraph run; `KeyGuard` holds keys while fixes are written.

### Writing checks (GrammarChecks, GrammarServices)

- **Kernel** (`Packages/Checks/Sources/GrammarChecks/Kernel`): a `Check` returns `Finding`s (verified UTF-16 edits, merged into the review with `FixList.mergeReview`, source `.checks`) and/or `Insight`s (scores, labels, highlights: the document panel). `Finding`, `ReviewFix` and `Fix` carry `ruleID`, `checkID`, `severity`, conservative `confidence`, `alternatives` and `canAutoApply` through the whole review. `CheckDescriptor` says scope, trigger (`asYouType` / `onDemand`), engine and privacy; `CheckRegistry.allows` is the one rule for what runs. `CheckRunner` runs checks together, caches paragraph checks per paragraph and merges conflicts by explicit priority, then severity/confidence; losing replacements for the same span become alternatives. The pipeline is wrapped as `ProofreadCheck`; dual mode stays `AdvancedChecker`. While typing, checks run with `CheckInput.insights` off.
- **Rules** (offline): `ReadabilityCheck` (Flesch, long sentences, passive voice, repeated words; insight only), `CitationStyleCheck` (APA, MLA, Chicago, Harvard, Cardiff Harvard; in-text vs reference list), `StyleGuideCheck`, and bundled/user `SkillCheck`s. Inclusive language (44 rules) and plain-language wording (17 rules) are Skills, not Swift arrays. `PersonalDictionary` filters every edit (`ChecksController.userFilter`).
- **LLM** (DeepSeek, BYOK): span checks (`ToneSpan`, `FluencySpan`, `HumanizeSpan`, …) composed into one request per paragraph by `ReviewComposer` (prompt fixed per composition, so byte-identical in a session); only fluency, tone and AI-style wording (off by default) go through it while typing, since `AdvancedCheck` already covers clarity, academic, translation, complex grammar and long sentences (their prompt sections are frozen by `AdvancedPromptFrozenTests`). Document checks (`ToneDetectCheck`, `ReaderReactionsCheck`, `RubricGraderCheck`, `ParaphraseCheck`, `AIJudgeCheck`) are on demand only. Every LLM edit is checked by `SuggestionValidator` (exact range, length, protected tokens, Chinese/translation shape, numbers, citations, proper names, personal dictionary and spelling-variant restoration); `ParagraphVersions` applies the same fact guards to whole-paragraph rewrites. Malformed/blank JSON gets one retry.
- **AI rate** (all through DeepSeek, no detection service): `AIStyleSignals` (local, deterministic: AI vocabulary, stock transitions, "not just X but Y", -ing tails, inflated significance, chat residue …, weighted by kind, several kinds needed; simple or non-native English is never a signal alone) + `AIJudgeCheck` (DeepSeek, JSON, per-sentence pattern ids and a rewrite as `aiStyle` findings), blended; shown as an estimate, not proof. DeepSeek returns log probabilities only for its own tokens, so perplexity-style scoring of the user's text isn't possible.
- **Services** (`Packages/Services`): `CitationFinder` (DeepSeek turns a claim or title into up to three search queries; Crossref and OpenAlex return the publication records), `LiteratureSimilarityCheck` (DeepSeek picks distinctive sentences and queries, the indexes return abstracts, word 4-gram containment `Shingles` decides; academic literature only, not the web). Never while typing; the document panel's local preview never falls back to DeepSeek.
- **App**: `Flow/ChecksController.swift` (registry, runner, merge), `Flow/SnippetExpander.swift` (⌃⌥E), `Insights/` (document panel ⌃⌥D, `InsightsController`). Settings › Writing › Checks; Settings › Models. Eval: `python3 eval/checks_report.py` (rules need no model; reports precision/recall/F0.5; `--live` with `GRAMMAR_DEEPSEEK_KEY` records span and `advanced` replies; `ai_rate`: AUROC and false positives at 50, human texts include non-native student writing).

### Paragraph actions (`Paragraph/`)

- A thin bar on the left of the paragraph with the caret (`ParagraphGutterController`, subscribed to the shared `ActiveSurfaceHub` snapshots; Settings › General, default on; On and Casual apps) or ⌃⌥P opens a streamlined list (`ParagraphActionsController`, `ParagraphActionMenu`): 2 checks (AI rate and humanize, Reader reactions) and 5 rewrites (Improve, Shorter, Formal, Casual, Academic). No text bounds: no bar, ⌃⌥P only. The paragraph goes to the selected remote model (Ollama or DeepSeek) only when an action is chosen; without one the list is off.
- Each action is a `ParagraphAction` (`Packages/Checks/Sources/GrammarChecks/Paragraph`, one file per kind, listed in `ParagraphActionRegistry`). `ParagraphVersions.usable` drops versions that lose a link, code or mention. Replace writes through `TextSurface.replace`, only while the field still holds exactly the text the list was opened on.

### Updates

- Sparkle 2, wrapped by `UpdateController`. Only a build whose Info.plist has `SUFeedURL` and `SUPublicEDKey` has an updater (`make-app.sh` adds them from `GRAMMAR_FEED_URL` / `GRAMMAR_UPDATE_KEY`); a plain build never starts Sparkle.
- One check a day, automatic install off by default. A found version shows as a dot on the menu-bar icon and a popover row, never as a window. Automatic install waits for a quiet moment (`UpdateTiming`).
- The correction popups carry a green update badge while a newer version waits (`UpdateNudge`): a pill from the day it's found, plus a banner with Install… from day 7. The found day is kept in defaults, so the badge survives relaunches and "Later"; it clears when a check finds the feed offers nothing newer. A click ends the review and opens Sparkle's window. No key reaches it.
- After an update the What's new window opens once (without activating), listing every version since the one this Mac ran before (`WhatsNew.decide`, key `whatsNewLastVersion`). Every release needs an entry at the top of `App/WhatsNew/whatsnew.json`: its text, or `"hidden": true` for no window. `release.sh` refuses a missing or unchanged entry. See [Workflow](#workflow).
- Releases are Developer ID builds, notarized and stapled, in a signed DMG with an appcast, made by `Scripts/release.sh` and published as GitHub releases. See [docs/releasing.md](docs/releasing.md).

## Documents

| File | What it holds |
|---|---|
| [README.md](README.md) | What Grammar is, install, usage, build from source, known limits. |
| [docs/self-signed-certificate.md](docs/self-signed-certificate.md) | The `Local Code Signing` certificate for local builds. |
| [docs/releasing.md](docs/releasing.md) | Sparkle updates, `test-update.sh`, `release.sh`. |
| [eval/README.md](eval/README.md) | Model and prompt benchmark: dataset, runners, reports. |
| `docs/bench/long-field-300-fixes.html` | Benchmark page for long fields (Chrome `contenteditable`, 12 009 characters, 300 fixes). Also read by `eval/export_cases.py`, `eval/language_report.py` and `eval/code_report.py`. |

Code comments cite design and plan sections (`PLAN.md §…`, `design_code.md §…`). Those documents are not in this repository.

## Architecture

Dependencies go one way, through `init`: `AppDelegate` → `CheckCoordinator`, `AutomaticCheck` → `ReviewPresenting` (the review's narrow protocol) and `ChecksController` → `ModelController`, `MessagePresenter` → `AppSettings`. Events go back through `on…` closures that only `AppDelegate` connects. No controller refers to `AppDelegate` or to another controller's state. New behaviour goes into the controller that owns the state it needs; if none does, it gets its own.

```
App/Sources/Grammar/             menu-bar app (AppKit + SwiftUI), target "Grammar"
  AppDelegate.swift       composition root: makes every controller, connects their closures, lifecycle events. No feature logic
  Flow/                   checking
    CheckCoordinator      the hotkey check (⌃⌥G): gates → snapshot → pipeline, checks, review → opens a review or says why not
    ActiveSurfaceHub      one shared FocusTracker; caches and broadcasts immutable text/selection snapshots with a generation
    AutomaticCheck        checking while typing: consumes shared snapshots, CheckScheduler, mute, learned Manual
    ChecksController      what a check is made of (pipeline, AdvancedChecker, span checks), the user's filters, late findings (`follow`)
    SnippetExpander       ⌃⌥E
    MessagePresenter      toasts, or messages in the island; owns both panels
    (views and panels)    GlassCardView, BubbleView, IslandView, PopupController, UnderlineOverlay, ToastPanel, FieldWatcher, KeyGuard, Panels
  Review/                 one finished check on screen; the only code that writes fixes into a field
    ReviewSession         its state (a value: snapshot, FixList, mode, live)
    ReviewController      opening, popups, navigation, ending; +Underlines (measure, redraw, watcher events), +Live (typing), +Apply (writes)
    FocusGrace            waits for focus to settle on a surface
  Paragraph/              the bar beside the caret's paragraph, its action list and result card (⌃⌥P)
  Skills/                 SkillsStore: Application Support folder, bundled-file sync, live reload, activation, Settings actions
  Models/                 ModelController (backend choice, Apple availability, DeepSeek key, balance, test), AppleIntelligence, APIKeyStore
  Surface/                reading and writing fields: Accessibility (AX, Clipboard, Log), TextSurface + SurfaceResolver and one file per
                          strategy (Composite, NestedBlocks, GeckoBlocks, Mirror, MarkerEditor, DormantCanvas), RichText, quirks, FieldProbe
  MenuBar/                MenuBarController (icon, menu, popover, status), StatusItem, PopoverView
  Windows/                SettingsController, OnboardingController, WhatsNewController: when each window opens and what its actions do
  Settings/ Onboarding/ WhatsNew/ Updates/ Insights/   the windows and their views (including Panes/SkillsPane), AppSettings, UpdateController (Sparkle), InsightsController (⌃⌥D)
  System/                 ShortcutController + HotKey, WorkspaceMonitor (front app, Spaces, displays), AccessibilityAccess, LoginItem,
                          SingleInstance, LegacyMigration
  Design/                 tokens, glass, shared components, DEBUG gallery
App/Tests/GrammarTests/          review and settings tests on a field in memory (`FakeSurface`): no permission, no model
Packages/Checks/Sources/GrammarChecks/
  Skills/Skill.swift            SkillDocument/Codable schema, validation, precompiled matchers, SkillDefinition and SkillCheck
  Skills/SkillCatalog.swift     folder loading, per-file errors, BundledSkills resource discovery
  Resources/Skills/             README, _template.skill.json, inclusive-language.skill.json, plain-language.skill.json
Packages/Core/Sources/GrammarCore/        pure Swift, no AppKit, unit-tested
  Prompt.swift                  the benchmarked few-shot system prompt, with the scoped UK line (`system(for: EnglishVariant)`)
  Suggestion.swift              `FixSeverity`, dynamic `AdvancedPromptContext`, and the deterministic `SuggestionValidator` shared by all LLM paths
  LLMClient.swift               `Corrector` protocol; minimal OpenAI-compatible chat client for benchmark runners and tests; detects truncated replies
  AppleModel.swift              Apple's on-device model (macOS 26+, weak-linked `FoundationModels`): `AppleModelAvailability`, `AppleModelError` (fatal or skip), `AppleModelClient`, output cap and truncation rule
  ModelBackend.swift            `ModelSource` (local / apple / cloud), `ModelBackend.choose` (which backend a check uses, or why none), `freshInstallSource` (Apple's model as the fresh-install default)
  OllamaClient.swift            remote Tailscale Ollama client (`POST /api/chat`, non-streaming, `think:false`), wake/status, `Corrector` + `RemoteChatClient`
  CloudCatalog.swift            CloudProvider (base URL, key shape) and the cloud models (reasoning/temperature settings, benchmark)
  PostFilter.swift              clean wrappers, similarity guard (Ratcliff/Obershelp = difflib), style-only filter
  Diff.swift                    word-level diff → UTF-16 `Edit`s
  ProofreadEngine.swift         ProofreadEngine: paragraph chunks → model → filters → edits
  CheckPipeline.swift           sentence cache (only changed sentence runs go to the model), cursor-first order, scope; CheckScheduler (typing pause, stale-pass cancel)
  FixList.swift                 fixes in any order (UTF-16 range shifting), n of N, card swap text and underline range (FixDisplay); live review: textEdited, reconcile, followParagraphs / relocate (documents of paragraph fields); Apply all groups (one write per paragraph run)
  IgnoredFixes.swift            fixes the user ignored, by sentence, so later checks leave them out
  ClipboardLease.swift          when the user's clipboard is saved around a paste fallback and when it goes back (once per apply, only while it still holds Grammar's paste), pure state for `Clipboard`
  PasteOnlyFields.swift         field kinds (pid, role, DOM classes) that ignore the Accessibility write and take only a paste (Slack), learned while running so later writes paste at once (`PasteOnly` in the app)
  TextChange.swift              one contiguous change between two field values (common prefix/suffix, surrogate-safe)
  ScrollChange.swift            `ScrollChangeDetector`: a text change right after a scroll with no key pressed (a field that holds only the lines near the screen), and how long to wait until the field rests before showing underlines (`settleDelay`)
  MirrorGeometry.swift          maps rects of an off-screen text copy onto the screen through the caret: zoom, line spacing (learned from caret samples), the caret page's text area
  TextWindow.swift              how two reads of a field that holds a window of whole paragraphs line up (shift, overlap, one edit inside)
  BlockBreaks.swift             a value whose blocks touch with no separator (Gecko): `text` with a `\n` added at each break, range mapping both ways, `writable` (no write over a break; an insertion at a block's edge takes a neighbour character along)
  CanvasShape.swift             which focused element is a document canvas that hides its text until asked (Pages, Word), used by `CanvasWake`
  BlockListShape.swift          which text areas are the blocks of one document in a block editor (editable text areas under the highest list below the contenteditable root, code blocks left out), pure rule on an abstract tree, used by `NestedBlocksStrategy`
  ParagraphFieldShape.swift     which sibling text fields are the paragraphs of one document (unlabelled, childless text areas stacked top to bottom), used by `SiblingParagraphsStrategy`
  SharedTextOffset.swift        a field's offset into a shared text: range mapping both ways, the proof rule (`AXStringForRange` at the shared start reads the field's own value, at 0 not)
  SegmentMap.swift              a document made of several text fields (paragraph per element): joined text, document ↔ segment-local ranges
  TextLeafMap.swift             lines up a rich editor's static-text leaves with its AXValue (UTF-16), splits ranges into leaf-local pieces
  FixCategory.swift             diff classifier (spelling / grammar / clarity / punctuation) + reason templates
  CheckOptions.swift            EnglishVariant, CheckLevel, PromptChoice (what picks the prompt and keys the sentence cache), CheckOptions (the settings a check uses)
  EditFilter.swift              settings post-filters on edits: casual text, slang, UK collective nouns, Oxford comma, capitals and a final period added to text written in lowercase, word-level language leaks (`leaksLanguage`), check level
  SerialComma.swift             Oxford comma: spot an edit that only adds or removes a serial comma (plain-text list shape, precision-first)
  ProtectedTokens.swift         URLs, emails, @mentions, #tags, code, paths, identifiers, emoji, non-Latin words; `extra:` merges in the code blocks `CheckPipeline` / `ProofreadEngine` find once per check (off for a selection, `Scope.protectBlocks`)
  AppRules.swift                AppMode (on / casual / manual / off), the built-in skip list (terminals and code editors, password managers, remote desktops) with default modes, chat apps; CodeAppLearner (learned Manual: 3 code fields, no prose); the user's choice always wins
  CodeDetector.swift            precision-first line shapes: `scan` returns the verdict (a field that is code), the code blocks (runs of code lines with at least two strong lines, one blank line may sit inside; `blocks(in:)` on the whole text) and whether real prose is left outside them; the automatic check skips only a field that is code and nothing else (`skipsAutomaticCheck`)
  LanguageGate.swift            the first language rules (NLLanguageRecognizer, precision first: English function words, blanking code and links); `foreignRanges` reports what a check skips (for `eval/language_report.py`)
  TextLanguage.swift            `TextLanguage` (English, other, unsure) and `LanguageDetector`: a generic English-only boundary, not per-language detection. English and ambiguous/short text stay on the English path; clearly non-English text is never sent. Per-sentence fallbacks keep mixed paragraphs bounded without any language-specific filters
  RewriteDetector.swift         rewrite detection (guards measured with `eval/rewrite_report.py`)
  SpellingVariant.swift         US/UK respelling pairs (never respell a correct word into the other variant)
  UpdateRules.swift             `UpdateFeed` (a valid feed address + public key), `UpdateTiming` (when an automatic install may run), `UpdateNudge` (popup badge: pill, banner from day 7, version order), `UpdateText` (all update strings)
  WhatsNew.swift                What's new entries (`whatsnew.json`), `releases(from:to:)` (skipped versions included), `decide` (once per version, silent on a fresh install or downgrade), `history` (the changelog)
  PopupKeyMap.swift             `Shortcut` (key code, Carbon modifiers, label) and the popup keys: matching (keypad Enter, ↑ ↓ aliases, ⌘ leniency), recording rules and conflicts, key-guard roles
Packages/Core/Tests/            Swift Testing suites
App/Info.plist                  bundle ID com.arthuryin.grammar, LSUIElement, CFBundleIconFile AppIcon
App/Art/                        icon and DMG background sources (SVG) and rendered files
App/Localization/               <lang>.lproj/Localizable.strings: interface translations (keys = the English text), bundled into Contents/Resources
App/WhatsNew/                   whatsnew.json (hand-written per release, newest first) + images/; bundled into Contents/Resources/WhatsNew
Scripts/check-strings.py        builds with the compiler's list of localizable strings and reports missing, stale and %-format-mismatched translations per language
Scripts/check-whats-new.py      checks whatsnew.json: shape on every build; release.sh fails without a new, edited entry for the version; --html writes Sparkle's notes
Scripts/make-app.sh             build + bundle (Sparkle.framework and bundled Skills) + sign inside out (Developer ID with hardened runtime + timestamp when the keychain has one, else Local Code Signing) → build/Grammar.app; --install → ~/Applications; `GRAMMAR_FEED_URL` + `GRAMMAR_UPDATE_KEY` turn the updater on
Scripts/make-art.sh             renders App/Art/AppIcon.svg → AppIcon.icns and dmg-background.svg → .tiff (1x + 2x); outputs committed, needs rsvg-convert
Scripts/make-dmg.sh             styled DMG (background, app left, Applications right, no toolbar) via dmgbuild in build/.dmg-venv; no Finder scripting
Scripts/test-update.sh          local updater test: old build + newer build signed with a throwaway key + a feed on 127.0.0.1:8765 (build/update-test/)
Scripts/release.sh              official release: Developer ID build with the updater, notarized + stapled app and DMG, signed appcast.xml; --publish creates the GitHub release (docs/releasing.md)
eval/                           Python benchmark (stdlib only) + results; eval/filter = Swift tool that scores the settings with Core; eval/runner = `grammar-eval-run` (Apple's model or llama-server, timed, for the bench kit)
Scripts/make-bench-kit.sh       bench kit for a macOS 26 Mac without Xcode or Python (runner + cases + Scripts/bench-kit/run-apple.sh) → build/grammar-bench-kit.zip
docs/bench/                     long-field benchmark page
```

Check flow: hotkey → `CheckCoordinator.check` → `AX.snapshot` (focused element → `SurfaceResolver` → `TextSurface`) → `CheckPipeline` (one request per paragraph; `PostFilter`, `Diff`, `EditFilter`) + `ChecksController` (writing checks, DeepSeek review, the user's filters) → `ReviewController.open` (`FixList`, `TextSurface.lineRects` → underlines) → click → popup → `TextSurface.replace` per fix.

Runtime path: logs in `~/Library/Logs/Grammar/grammar.log` (written only with Settings › Privacy › Logs on).

## Commands

DEBUG demo flags (own defaults suite, never the real state): `--settings-demo <pane> [--dark]`, `--onboarding-demo <step> [--dark] [--trusted] [--key]`, `--popover-demo [--dark]`, `--paragraph-demo [menu|nokey|rewrite|ai] [--dark]`, `--whats-new-demo`, `--demo-popups`, `--gallery`. With `GRAMMAR_DEMO_SNAPSHOT=<file.png>` the onboarding, popover and What's new demos draw their window into that file and quit (works with the screen locked). `open -a Grammar --args -logEnabled YES` logs one run without changing the setting.

```sh
swift build                                   # app + core
swift test                                    # core unit tests
Scripts/make-app.sh --install                 # build, sign, install, launch
Scripts/release.sh 1.0.1 2 --publish          # notarized DMG + appcast → GitHub release (clean tree needed)
python3 eval/bench.py eval/results fewshot gemma4:e2b         # benchmark an Ollama model (see eval/README.md)
python3 eval/guard.py eval/results                            # scores after post-filters
python3 eval/false_fixes_report.py            # known wrong suggestions stay fixed (no model); add a line per new one
python3 eval/settings_report.py eval/results_settings   # settings (US/UK, level, casual, protect) via Core
python3 eval/language_report.py               # English boundary: English never left out or labelled foreign; foreign text left out (no model)
python3 eval/code_report.py                   # code detector: prose never taken for code, no block outside fences, source files are code with no residual prose, mixed cases (no model)
GRAMMAR_PROSE_DIRS=<dir> python3 eval/code_report.py   # same, plus every .md under <dir> as extra prose
```

Run `swift build` and `swift test` after every change. For app changes, also run `Scripts/make-app.sh --install` and check the real app.

## Rules and invariants

- **Eval gate:** any change to the prompt, post-filters, or model files needs an `eval/` run. Compare with `eval/results/` (or `eval/results_apple/`) and record the numbers with the change. `eval/false_fixes_report.py` must stay all ok; every wrong suggestion found gets a line in `eval/false_fixes.jsonl`.
- **Keep `Prompt.system` byte-identical** across requests so provider prefix caches stay warm. Per-user settings (US/UK) go in once per session, never per request (`Prompt.system(for:)`). Per-app settings (Casual), the check level and protected tokens are post-filters (`EditFilter`), never prompt text.
- **All ranges are UTF-16 `NSRange`**, because the Accessibility API uses UTF-16. Emoji break anything else.
- **Never write text you haven't verified.** `AX.replace` checks the original is still at the range before writing, proves the selection (`AX.select(el, range, in:)`: the selected text must be the original; Chrome's selection read-back lies), and checks the prefix after. The paste fallback runs only when the field is unchanged, still focused, and its app is frontmost. The user's clipboard goes back after every apply that pasted (`Clipboard.holding` / `begin`+`end` around any new paste path), never left holding Grammar's text. Truncated or too-different model replies are rejected. Don't weaken these checks.
- **Privacy:** never read `AXSecureTextField` fields or anything while `IsSecureEventInputEnabled()`. No telemetry. Logs are off by default (`logEnabled`); when on they stay local, and text snippets are a second switch, also off by default (`Log.snippet`, `Log.pair`).
- **Cloud (BYOK) and Ollama:** automatic/hotkey text leaves the Mac only with a remote Ollama URL or a saved DeepSeek key and `onlineChecksEnabled` on; document and paragraph buttons are explicit user-initiated sends. DeepSeek has no zero data retention; Settings › Models and Settings › Privacy say so. API keys live only in the Keychain (`APIKeyStore`), never in UserDefaults, logs or toasts.
- **Signing:** `make-app.sh` signs with the keychain's Developer ID Application identity (hardened runtime + secure timestamp) when there is one, else with `Local Code Signing` (docs/self-signed-certificate.md). Keep one identity per Mac: switching, or ad-hoc (`-`), resets the Accessibility permission. The bundle ID is `com.arthuryin.grammar` and never changes once released (Sparkle refuses an update with another ID; it also resets Accessibility). `LegacyMigration` copies what older bundle IDs left without modifying them.
- **Updates:** never start Sparkle in a build without a feed, and never let a found version open a window or take the keyboard while another app is in use (`UpdateController`). System profiling stays off. The update signing key is never in the repository; `test-update.sh` makes a throwaway one under `build/`.
- The core package must stay free of AppKit, so it can be reused (Windows, a CLI, tests).
- **UI text is English only.** Keep the existing pattern (`Text("…")` literals, `String(localized: "…")` where a `String` is needed) so the app stays consistent, but there are no translations to add. Never treat text used as data (raw values, defaults keys, comparisons, logs, the prompt, practice and demo text with mistakes) as UI text.
- Swift 6 toolchain in Swift 5 language mode (`swiftLanguageModes: [.v5]`). App types that touch UI are `@MainActor`.
- This repository is public source: keep private plans, pricing, licensing and business notes out of it (code, comments, commit messages, docs).

## Testing in real apps

- **Never send blind keystrokes** (⌘W, Return, ⌘A/⌘C) through System Events. Send a keystroke only after checking that the front app is the expected one, and abort otherwise. Don't re-activate the target app while the panel should have focus.
- Read results through the app's AppleScript dictionary (for example `text of document 1` in TextEdit) or Accessibility, not through the clipboard.
- Close test tabs and documents by URL or name (`close (every tab … whose URL contains …)`), never with keystrokes.
- **Never test in Slack, Discord, Telegram, or Mail compose** by pressing Return; it sends the message. Ask a person to test those apps.
- Grammarly Desktop may be running. It captures Return and restarts through its `com.grammarly.ProjectLlama.Shepherd` launch agent. Ask before stopping it.

## Workflow

- Commit only when asked, directly to `master` (the only branch, never `main`). Don't create a feature branch unless the user explicitly asks.
- Before reporting work as done: build, test, and reinstall the app when app code changed.
- **When asked to build or release a new version:** settle the What's new screen first ([docs/releasing.md](docs/releasing.md#whats-new)). Read the commits since the last tag (`git log $(git tag --sort=-v:refname | head -1)..HEAD`), then ask whether to **update** the screen (draft a user-facing entry at the top of `App/WhatsNew/whatsnew.json`, show it, and let the person approve or edit it) or **hide** it (`{"version": "x.y.z", "date": "yyyy-MM-dd", "hidden": true}`). Check with `Scripts/check-whats-new.py x.y.z`, preview with `.build/debug/Grammar --whats-new-demo`, commit, then run `Scripts/release.sh`.
