# CLAUDE.md

Guidance for Claude Code when working in this repository.

## What this is

**Grammar** is an open-source (GPL-3.0), Grammarly-like grammar checker for macOS. It checks English text in any app's text field with Apple's built-in on-device model (macOS 26+), and with DeepSeek when the user saves an API key; with neither, nothing is checked. Text leaves the Mac only with a saved key. A menu-bar app for Apple Silicon, macOS 14+.

Quick start: `swift build && swift test`, then `Scripts/make-app.sh --install` to try the real app. The rules that matter most: all ranges are UTF-16, never write text you haven't verified, never read secure fields (see [Rules and invariants](#rules-and-invariants)).

### Check flow

- **Hotkey:** **⌃⌥G** checks the focused field, or the selection if there is one.
- **One-shot manual review:** a hotkey check opens as soon as this Mac has findings; DeepSeek's join the open review when they come (`ChecksController.follow`), without moving the fix on screen (`FixList.holdsCurrent`). With no local findings it waits for DeepSeek, 45 s at most. A review DeepSeek didn't finish says so with Try again; “No mistakes” only after it ended. Fixes of a sentence stay separate; only those that depend on each other become one edit (`FixList.consolidateDependent`: they touch, move a word, or are two halves of a pair). Applying Grammar's own fixes does not immediately re-check the corrected sentence; a live re-check runs only after the user types again.
- **Automatic check** (`ActiveSurfaceHub` / `FocusTracker`, needs a usable model and "Underline mistakes as I type"): one shared AX observer captures an immutable text/selection snapshot per focus or edit event; caret-only moves reuse the text and refresh only the selection. The focused editable text area is checked after a typing pause or on focus. Underlines only; Esc mutes the field until focus moves; ignored fixes stay ignored (`SuppressionStore`).
- **Live review:** after a whole-field check, typing keeps the review: fixes follow the text and edited sentences are checked again after a pause (`CheckScheduler`). With a selection, typing ends the review.
- **Fix keys** (defaults; every one can be changed in Settings › Shortcuts, `PopupKeyMap` in Core): ⏎ applies all (`FixList.applyAllCount`: only the auto-applicable ones; the popup moves on to the rest, and applies the one shown when there are none), ⇧⏎ this one, ⇥ ignores, ← → move, Esc closes. Esc with no popup, or leaving the field, clears the underlines.
- **Skipped automatically:** single-line fields (except prose fields that only report as single-line: the Messages composer, Reminders titles and notes; `AX.isProseTextField`), apps set to Manual or Off (`AppRules`: terminals and code editors Manual, password managers and remote desktops Off), fields that hold nothing but code (`CodeDetector`; a field with prose and code is checked, its code blocks protected), and text that isn't English (`CheckOptions.skips`, from `LanguageDetector`'s sentence labels): Grammar checks English only.

### Reading and writing fields

- **The check flow reads and writes through a `TextSurface`** (`TextSurface.swift`), never a raw element: one field (`SingleFieldSurface`, the `AX` helpers below on one element) or a document made of several fields (`CompositeSurface`). `SurfaceResolver` picks the surface with strategies that recognise the Accessibility tree's shape, never an app name, and falls back to the single field, so apps without a strategy keep the plain path. LibreOffice Writer gives one `AXTextArea` per paragraph on screen: `SiblingParagraphsStrategy` joins them (`SegmentMap` in Core), a write goes to one paragraph, and only while the document still holds exactly the text the fix positions refer to (`replace(expected:)`). Notion gives one editable text area per block, nested in wrappers inside a page-wide editing root: `NestedBlocksStrategy` joins the blocks near the screen (`BlockListShape` in Core; code blocks and the page title are left out), with `CompositeSurface.Traits` for what differs (clip to the root, blocks with no frame height get no underline, late positions, one editing host for the paste focus check). Google Docs (canvas) shares its text only with Tools › Accessibility › braille support on, as a hidden copy of the text around the caret: `MirrorStrategy` takes it, `MirrorSurface` maps the copy's positions onto the page (`MirrorGeometry`) and follows the copy when Docs moves its window (`TextWindow`); with braille support off, ⌃⌥G says how to turn it on (`AXError2.brailleSupportOff`).
- **Behaviour that differs between field kinds is a surface trait**, asked by the flow: `textFollowsScroll` (the text changes on scroll: follow it before measuring and between Apply all writes; a single field learns it at run time when its text changes right after a scroll with no key pressed, `ScrollChangeDetector`, as Obsidian's CodeMirror does, and such a change is re-checked at once from the sentence cache), `carry` (move fixes by paragraph identity, `FixList.followParagraphs`, instead of a whole-text diff), `settlesLate` (positions lag after a scroll: show underlines once two measurements agree), `placesCaretAfterReview`, `popupGlidesAfterApply` (after Apply the card glides to the next fix; off for Google Docs, where it hides for the paste write and pops in on the next fix once underlined). Add a strategy or a trait for a new app; don't add bundle-ID checks to the check flow (`Checking/`, `Review/`); rules that must name an app live in `Surface/AppQuirks.swift`.
- **One way to the focused field:** a shortcut or menu action goes through `FieldGate` (Off mode, permission, reading, the messages), which calls `FieldReader.snapshot`. That call may wait for an app to build its Accessibility tree, without holding the main thread; after each wait it checks that the app is still in front and that secure input is off. The automatic check uses `FieldReader.snapshotNow`, which never waits.
- Inside a surface, read text, selection and bounds only through `AX.text` / `AX.selection` / `AX.select` / `AX.bounds(el, range, text:)`, never `kAXValueAttribute` directly.
- Chromium `contenteditable` (x.com, Gmail, Notion, Slack, Obsidian) is measured through its static-text leaves (`TextLeafMap`). Mail compose (WebKit `AXWebArea`) uses text markers and is written by select + paste.
- Apps that give no text bounds get the card below the field instead of underlines. An automatic check's card never takes the keyboard until it is clicked (`ReviewSession.isQuietCard`): it stays while the user types, a closed one comes back only for a new fix, and Esc in it mutes the field.

### UI

- **Popups** (Settings › General): glass card, anchored bubble, or island (a dark capsule under the menu bar that takes ⏎ ⇧⏎ ⇥ ← → Esc and passes other keys on). Card and bubble show messages and the done line as glass toasts.
- **Menu bar:** left-click opens the popover (status, Check text, Underline as I type, Pause in {App}, Wording suggestions, model row); right-click opens the context menu.
- **Settings** (⌘,): General, Appearance (`ColorTone`, `DS.tone`; popup opacity `DS.popupOpacity`, underline wave `DS.underlineCurve`), Writing, Skills, Models (Apple Intelligence; DeepSeek key, model, balance), Apps (On / Casual / Manual / Off), Shortcuts, About.
- **Skills** (Settings › Skills): editable `*.skill.json` files in `~/Library/Application Support/Grammar/Skills`, shipped from `GrammarChecks/Resources/Skills`. Schema v1 has `phrase`, `term`, ICU `regex`, `words` (a list of wrong → right forms with one context, looked up word by word) and `article` (a/an by sound) classes, optional `before`/`after` context regexes, shared parts (`define`), `needs` (skip a paragraph without these words) and alternative replacements. A merged or renamed rule lists its old IDs in `formerIDs`, so a rule the user turned off stays off (`SkillsStore.renamedRules`). More than 300 bundled English rules and 1,100 misspellings cover common learner errors, spelling, grammar, punctuation, email clarity/tone, conciseness, business and academic wording, inclusive language, plain language and repetition. Only clear errors are `error`; wording preferences are never auto-applied. Every bundled rule needs `yes` and `no` sentences in `eval/checks/skills/cases.jsonl` (a test fails without them); a phrase rule keeps the text's apostrophe, brings its a/an along and skips a phrase alone in quotes. `SkillCatalog` validates and precompiles rules; `SkillCheck: ParagraphCheck` runs them through the same registry, protected-token filters and cache as built-in checks. `SkillsStore` seeds bundled files, keeps unmodified built-ins updated, preserves user edits, watches the folder and is the single activation point. Algorithmic checks (email structure, writing reports, readability metrics, citations, AI-style signals, cloud prompts) stay in the app engine.
- **My English level** (`EnglishLevel`, Settings › Writing, default not set): goes into `<writing_context>` in the user message (`promptLines`), so every rewrite and wording suggestion stays within the writer's CEFR level; corrections are never limited. Not set: the messages are byte-identical to before. `RewriteVocabulary` looks at the words a paragraph rewrite *adds* (above the level with a `WordLevels` list; unknown to the system spelling checker, injected by the app): too many means one retry naming them, and an unknown word is never offered. `RewriteVocabulary.versions` holds that rule for the paragraph rewrites and the panel's Rewrite tab (`ParaphraseCheck`).
- **English only:** the interface and the checks are English. `LanguageDetector` is only a generic boundary check: English enters the check, clearly non-English text is skipped (`TextLanguage`: english, other, unsure), and ambiguous/short text stays on the English path. There are no per-language thresholds or language-specific post-filters.
- **Writing settings:** the English variant (US/UK) picks the prompt once per session. “Full” keeps every correction, punctuation included; rewrites need Wording suggestions too (`CheckOptions.wording`). Check for, Casual mode and Protect names/code/links are post-filters on the reply (`EditFilter`), never prompt text. Oxford comma (default off) is one too: off drops fixes that add a serial comma, on keeps them and drops removals (`SerialComma`).
- **Onboarding:** first launch opens the Welcome window (Apple Intelligence / DeepSeek setup, Accessibility with a live-detected grant, sample check, popup style). Reopen from the right-click menu or Settings › About.
- Windows the app opens on its own (notices, updates) never activate it, so the keyboard stays in the app being typed in.

### Models and cloud

- **Apple Intelligence (macOS 26+):** `AppleModelClient` (`FoundationModels`): a fresh `LanguageModelSession` per chunk, the same prompt as instructions, greedy, permissive-transformation guardrails; refusals and per-text limits leave the sentence unchanged, a lost model stops the check. Which backend a check uses is `ModelBackend.choose` (Core: Apple's model, else DeepSeek with a key, else none); `ModelController.backend()` is the one factory. The framework is weak-linked: everything behind `#if canImport(FoundationModels)` and `#available(macOS 26, *)`. DEBUG: `--apple-model <state>` or `GRAMMAR_APPLE_MODEL=<state>` forces the availability (available, notEnabled, modelNotReady, deviceNotEligible, osTooOld).
- **DeepSeek (BYOK, opt-in):** Chat Completions (`ChatCompletionsClient`, made by `CloudClient.make`). Saving a key enables it; Settings › Models also has `onlineChecksEnabled` (default on for existing behavior), and turning it off keeps automatic/hotkey checks on this Mac. `ModelController` reads the key from the Keychain once, off the main thread (the Keychain may ask the user first), and nothing else reads it. 408/429/5xx, transient URL failures and blank JSON get exponential-backoff retries; auth/billing/model errors remain fatal.
- **Dual mode:** Apple's model fixes spelling, capitalization, punctuation and basic local grammar; DeepSeek reviews the same paragraph in parallel for complex sentence-level grammar, long/run-on sentences, clarity, academic style, translation and the AI rate (`AdvancedChecker`). The prompt is assembled from only the enabled advanced kinds; the fixed system prompt keeps the provider prefix cache warm, while `<writing_context>` in the user message carries variant/audience/tone/style rules/personal dictionary and is part of the cache key. Review fixes are verified unique quotes, carry `FixSource.advanced` and a stable rule id, and never replace an overlapping pending Apple/basic fix; a later local pass may promote a basic fix over an overlapping pending review fix. Runs on ⌃⌥G, automatic and live passes; paragraphs are cached. With no online checks, Apple stays local; explicit document/paragraph DeepSeek buttons are still user-initiated. The AI rate shows in the card footer.
- Long fields: benchmark page `docs/bench/long-field-300-fixes.html` (first check ~4 s, Apply all ~28 s). Apply all writes one group per paragraph run; `KeyGuard` holds keys while fixes are written.

### Writing checks (GrammarChecks, GrammarServices)

- **Kernel** (`Packages/Checks/Sources/GrammarChecks/Kernel`): a `Check` returns `Finding`s (verified UTF-16 edits, merged into the review with `FixList.mergeReview`, source `.checks`) and/or `Insight`s (scores, labels, highlights: the document panel). `Finding`, `ReviewFix` and `Fix` carry `ruleID`, `checkID`, `severity`, conservative `confidence`, `alternatives` and `canAutoApply` through the whole review. `CheckDescriptor` says scope, trigger (`asYouType` / `onDemand`), engine and privacy; `CheckRegistry.allows` is the one rule for what runs. `CheckRunner` runs checks together, caches paragraph checks per paragraph and merges conflicts by explicit priority, then severity/confidence; losing replacements for the same span become alternatives. The pipeline is wrapped as `ProofreadCheck`; dual mode stays `AdvancedChecker`. While typing, checks run with `CheckInput.insights` off.
- **Rules** (offline): `ReadabilityCheck` (Flesch, long sentences, passive voice, repeated words; insight only), `CitationStyleCheck` (APA, MLA, Chicago, Harvard, Cardiff Harvard; in-text vs reference list), `StyleGuideCheck`, and bundled/user `SkillCheck`s. Inclusive language and plain-language wording are Skills, not Swift arrays. `PersonalDictionary` filters every edit (`ChecksController.userFilter`).
- **LLM** (DeepSeek, BYOK): span checks (`ToneSpan`, `FluencySpan`, `HumanizeSpan`, …) composed into one request per paragraph by `ReviewComposer` (prompt fixed per composition, so byte-identical in a session); only fluency, tone and AI-style wording (off by default) go through it while typing, since `AdvancedCheck` already covers clarity, academic, translation, complex grammar and long sentences (their prompt sections are frozen by `AdvancedPromptFrozenTests`). Document checks (`ToneDetectCheck`, `ReaderReactionsCheck`, `RubricGraderCheck`, `ParaphraseCheck`, `AIJudgeCheck`) are on demand only. Every LLM edit is checked by `SuggestionValidator` (exact range, length, protected tokens, Chinese/translation shape, numbers, citations, proper names, personal dictionary and spelling-variant restoration); `ParagraphVersions` applies the same fact guards to whole-paragraph rewrites. Malformed/blank JSON gets one retry.
- **AI rate** (all through DeepSeek, no detection service): `AIStyleSignals` (local, deterministic: AI vocabulary, stock transitions, "not just X but Y", -ing tails, inflated significance, chat residue …, weighted by kind, several kinds needed; simple or non-native English is never a signal alone) for the sentence marks and the reasons, and `AIStyleModel` for the score: a logistic model of 94 KB over the text's words, word pairs and 12 length-corrected `AIStyleFeatures`, measured on running prose only (names and numbers are masked, lists, CVs and references left out), with limits for “some” and “strong” that depend on the length and put detection first (5% and 1% of the human dev texts); from 600 words the higher half of the ~200-word passages counts (`Resources/AIStyle/model.json`, fitted and measured by `eval/ai_style_fit.py`; refit whenever `AIStyleFeatures` changes) + `AIJudgeCheck` (DeepSeek, JSON, per-sentence pattern ids and a rewrite as `aiStyle` findings). `AIRateScale` is the one place for how a rate may be read: every sentence gets one (`minWords` 3), low confidence under 150 words, bands few / some / strong, never “strong” under 50 words except for chat leftovers. `AIRateScale.blend` is the one blend (panel, paragraph action, review card): 80% local, 20% DeepSeek, because DeepSeek alone tells texts apart less well; without a located quote it never raises the rate. Shown as an estimate, not proof. DeepSeek returns log probabilities only for its own tokens, so perplexity-style scoring of the user's text isn't possible.
- **Services** (`Packages/Services`): `CitationFinder` (DeepSeek turns a claim or title into up to three search queries; Crossref and OpenAlex return the publication records), `LiteratureSimilarityCheck` (DeepSeek picks distinctive sentences and queries, the indexes return abstracts, word 4-gram containment `Shingles` decides; academic literature only, not the web). `WordUsage`: how many works use a word an academic rewrite added (OpenAlex, else Crossref titles); sends that one word, only on a click. Never while typing; the document panel sends text only on a button press (no tab starts a request by itself), and its local preview never falls back to DeepSeek.
- **App**: `Checking/ChecksController.swift` (registry, runner, merge), `Checking/SnippetExpander.swift` (⌃⌥E), `Insights/` (document panel ⌃⌥D, `InsightsController`). Settings › Writing › Checks; Settings › Models. Eval: `python3 eval/checks_report.py` (rules need no model; reports precision/recall/F0.5; `--live` with `GRAMMAR_DEEPSEEK_KEY` records span and `advanced` replies; `ai_rate`: AUROC and false positives at 50, human texts include non-native student writing).

### Paragraph actions (`Paragraph/`)

- A thin bar on the left of the paragraph with the caret (`ParagraphGutterController`, subscribed to the shared `ActiveSurfaceHub` snapshots; Settings › General, default on; On and Casual apps) or ⌃⌥P opens a streamlined list (`ParagraphActionsController`, `ParagraphActionMenu`): 2 checks (AI rate, Reader reactions) and 5 rewrites (Improve, Shorter, Formal, Casual, Academic). No text bounds: no bar, ⌃⌥P only. The paragraph goes to DeepSeek only when an action is chosen; without a saved key the list is off.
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
  Checking/               what a check is and when it runs
    CheckCoordinator      the hotkey check (⌃⌥G): `FieldGate` → pipeline, checks, review → opens a review or says why not
    AutomaticCheck        checking while typing: consumes shared snapshots, CheckScheduler, mute, learned Manual
    ChecksController      what a check is made of (pipeline, AdvancedChecker, span checks), the user's filters, late findings (`follow` via `ReviewFollowTarget`)
    FieldGate             from a shortcut to the focused field, or a message that says why not
    EarlyTranslationTracker, KeyedCache   an early DeepSeek pass for Chinese; one value per model and key
    SnippetExpander       ⌃⌥E
  Input/                  what the user does in the field
    ActiveSurfaceHub      one shared FocusTracker; caches and broadcasts immutable text/selection snapshots with a generation
    FieldWatcher, FocusGrace   the field of an open review; `FocusGraceToken` waits for focus to settle on a surface
    KeyGuard, SurfaceWriteCoordinator   the guarded write every feature uses (`KeyGuard` + `Clipboard` + off-screen sync + `noteOwnWrite`)
    ShortcutController    the global shortcuts, and which of them another app holds (`taken`, shown in Settings › Shortcuts)
  Session/                ReviewSession (the state of one review, a value: snapshot, FixList, mode, live), ReviewPresenting
  Review/                 one finished check on screen
    ReviewController      owns the session: opening, popups, navigation, ending; +Underlines (when to redraw, watcher events), +Live (typing), +Apply, +Suppressions (ignore/mute/dictionary)
    ReviewUnderlines      measures and draws the underlines and the AI-risk sentences
    FixWriter             writes one fix, and follows the field's text between writes
    LiveChecks            the re-checks of a live review, in order
    CardContinuation      what becomes of the card after an Apply
    ReviewRuntime         the watcher and pending redraws of one review, cleared together
    ReviewCardBuilder     pure builders for `CardState` and `IslandReview`
  Popups/                 card, bubble, island, toasts: views and panels; MessagePresenter owns the toasts and the island
  Overlay/                UnderlineOverlay, AIRiskOverlay (`HighlightPanel`, `AIHighlightLayout`)
  Paragraph/              the bar beside the caret's paragraph, its action list and result card (⌃⌥P)
  Skills/                 SkillsStore: Application Support folder, bundled-file sync, live reload, activation, Settings actions
  Models/                 ModelController (backend choice, `DisplayInfo`, Apple availability, DeepSeek key, balance, test), AppleIntelligence, APIKeyStore
  Surface/                reading and writing fields
    AX (+Fields, +Geometry, +Text, +Write), RichText, Clipboard   the Accessibility calls; +Write holds the verified replace
    FieldReader           the focused field as a `FieldSnapshot`, or the `AXError2` that says why not
    TextSurface, SurfaceResolver   the protocol with its traits, and the strategies in order
    SingleFieldSurface and one file per strategy (Composite, NestedBlocks, GeckoBlocks, Mirror, Monaco, MarkerEditor)
    CanvasWake            asks apps that hide their document (Pages, Word) for it
    AppQuirks             every rule that names an app
  Preferences/            AppSettings (the live values), StoredSettings (keys), +Policy (what they mean for a check, through `WritingPolicy`), SettingsMigration, SettingsPane
  MenuBar/                MenuBarController (icon, menu, popover, status), StatusItem, PopoverView
  Windows/                SettingsController, OnboardingController, WhatsNewController: when each window opens and what its actions do
  Settings/ Onboarding/ WhatsNew/ Updates/ Insights/   the windows and their views (`DocumentModel`, `DocumentPanelView` + `Insights/Tabs/*`, `Panes/SkillsPane`), UpdateController (Sparkle), InsightsController (⌃⌥D; re-reads its field before every button run), OriginalityHighlights (the AI marks over the field)
  System/                 HotKey, WorkspaceMonitor (front app, Spaces, displays), AccessibilityAccess, LoginItem,
                          SingleInstance, LegacyMigration, Log, LogFile (background writes, 7 days kept)
  Design/                 tokens, glass, shared components; Feedback: `Feature`, `StatusLine`, `NeedsKeyLine`
  Demo/                   DEBUG only: demo windows, gallery, field probe (`DemoLauncher`)
App/Tests/GrammarTests/          review and settings tests on a field in memory (`FakeSurface`): no permission, no model; `FieldWriteTests`: the real Accessibility write on real text fields of the test process
Packages/Checks/Sources/GrammarChecks/    each folder uses only the ones before it: Writing, Kernel, Rules + Skills, LLM, Paragraph
  Writing/ Kernel/              the user's style settings; Check, CheckRunner, CheckRegistry, RemoteFindingGuard
  Rules/ LLM/ Paragraph/        offline checks; DeepSeek checks; paragraph actions
  Skills/Skill.swift            SkillDocument/Codable schema, validation, precompiled matchers, SkillDefinition and SkillCheck
  Skills/SkillCatalog.swift     folder loading, per-file errors, BundledSkills resource discovery
  Resources/Skills/             README, _template.skill.json and the bundled *.skill.json files
  Resources/WordLists/          CEFR and academic word lists (`WordLevels`, `WordList`), made by Scripts/make-word-lists.py; sources and licences in its README
  Resources/AIStyle/model.json  coefficients of `AIStyleModel`, written by eval/ai_style_fit.py --write
Packages/Core/Sources/GrammarCore/        pure Swift, no AppKit, unit-tested; each folder uses only the ones before it:
  Text/         Edit, Diff, TextChange, SentenceSplitter, ParagraphSplitter, ProtectedTokens, CodeDetector, LanguageGate, TextLanguage, PersonalPhrases (the dictionary's words and phrases in a text), QuoteFolding, QuoteLocator, CitationPattern
  AppLogic/     AppRules, ClipboardLease, KeyGuardPolicy, PopupKeyMap, UpdateRules, WhatsNew
  Policy/       CheckOptions, WritingPolicy, WritingDomain, FixCategory, FixSeverity, AdvancedFix, AdvancedPromptContext
  Filters/      GrammarRules, PostFilter, EditFilter, EditGuard, SuggestionValidator, FixClassifier, SerialComma, RewriteDetector, SpellingVariant
  Models/       Prompt, LLMClient, LLMJSON, JSONCompletion, ChatCompletionsClient, AppleModel, ModelBackend, CloudCatalog, DeepSeekBalance
  Engine/       CheckPipeline (the one way a text is checked; `CheckScope` in, `CheckResult` out, `CheckPass` is its state), ProofreadEngine (one reply → edits), CheckScheduler, AdvancedCheck, AdvancedChecker, AdvancedReply
  SurfaceLogic/ BlockBreaks, BlockListShape, CanvasShape, MarkerEditorShape, MirrorGeometry, ParagraphBreakMap, ParagraphFieldShape, ParagraphLabels, PasteOnlyFields, ScrollChange, SegmentMap, SharedTextOffset, TextLeafMap, TextWindow
  Review/       FixMeta, FixList (+Consolidate, +Live, +Paragraphs), FixDisplay, ConflictArbiter, SuppressionStore, IgnoredFixes (ignored fixes as salted hashes, found again after edits next to them)
Packages/Core/Tests/            Swift Testing suites
App/Info.plist                  bundle ID com.arthuryin.grammar, LSUIElement, CFBundleIconFile AppIcon
App/Art/                        icon and DMG background sources (SVG) and rendered files
App/Localization/               <lang>.lproj/Localizable.strings: interface translations (keys = the English text), bundled into Contents/Resources
App/Licenses/                   NOTICE.txt; make-app.sh puts it into Contents/Resources/Licenses with the GPL, Sparkle and word-list texts (Settings › About)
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

Check flow: hotkey → `CheckCoordinator.check` → `FieldGate` → `FieldReader.snapshot` (focused element → `SurfaceResolver` → `TextSurface`) → `CheckPipeline` (one request per paragraph; `PostFilter`, `Diff`, `EditFilter`) + `ChecksController` (writing checks, DeepSeek review, the user's filters) → `ReviewController.open` (`FixList`, `TextSurface.lineRects` → underlines) → click → popup → `FixWriter` → `TextSurface.replace` per fix.

Runtime path: logs in `~/Library/Logs/Grammar/grammar.log` (written only with Settings › General › Logs on; lines older than 7 days are dropped, `LogFile`).

## Commands

DEBUG demo flags (own defaults suite, never the real state): `--settings-demo <pane> [--dark]`, `--onboarding-demo <step> [--dark] [--trusted] [--key]`, `--popover-demo [--dark]`, `--paragraph-demo [menu|nokey|rewrite|academic|ai] [--dark]`, `--document-demo [tab] [--nokey|--busy|--error|--empty]`, `--whats-new-demo`, `--demo-popups`, `--gallery`. With `GRAMMAR_DEMO_SNAPSHOT=<file.png>` a demo draws its window into that file and quit (works with the screen locked). `open -a Grammar --args -logEnabled YES` logs one run without changing the setting.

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
python3 eval/skills_report.py <file.txt> …    # false positives of the bundled Skills on correct text, one paragraph per line (no model)
python3 eval/ai_style_fit.py <data folder>    # AI-style model on held-out texts (needs numpy, scipy and pieces.jsonl from eval/ai_style_corpus.py); --write refits it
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
- **Cloud (BYOK):** automatic/hotkey text leaves the Mac only with a saved DeepSeek key and `onlineChecksEnabled` on; document and paragraph buttons are explicit user-initiated sends. Settings › Models and the Welcome window say that DeepSeek checks text online. API keys live only in the Keychain (`APIKeyStore`), never in UserDefaults, logs or toasts.
- **Signing:** `make-app.sh` signs with the keychain's Developer ID Application identity (hardened runtime + secure timestamp) when there is one, else with `Local Code Signing` (docs/self-signed-certificate.md). Keep one identity per Mac: switching, or ad-hoc (`-`), resets the Accessibility permission. The bundle ID is `com.arthuryin.grammar` and never changes once released (Sparkle refuses an update with another ID; it also resets Accessibility). `LegacyMigration` copies what older bundle IDs left without modifying them.
- **Updates:** never start Sparkle in a build without a feed, and never let a found version open a window or take the keyboard while another app is in use (`UpdateController`). System profiling stays off. The update signing key is never in the repository; `test-update.sh` makes a throwaway one under `build/`.
- The core package must stay free of AppKit, so it can be reused (Windows, a CLI, tests).
- **UI text is English only.** Keep the existing pattern (`Text("…")` literals, `String(localized: "…")` where a `String` is needed) so the app stays consistent, but there are no translations to add. Never treat text used as data (raw values, defaults keys, comparisons, logs, the prompt, practice and demo text with mistakes) as UI text.
- Swift 6 toolchain in Swift 5 language mode (`swiftLanguageModes: [.v5]`). App types that touch UI are `@MainActor`.
- This repository is public source: keep private plans, pricing, licensing and business notes out of it (code, comments, commit messages, docs).

## Interface rules

- **No explaining text on screen.** No subtitles that repeat a label, tips, footers or marketing. A label that needs explaining gets a better label; if that isn't enough, `.explained(…)` (`Design/Feedback.swift`) puts the text in the tooltip and VoiceOver's hint.
- **What stays, in one short line:** an error and how to fix it, a missing permission or key, cost, what can't be undone, “Estimate, not proof” and “Low confidence” on an AI rate, the licence credit.
- **One pattern per situation:** running, empty, error, warning and missing setup in a window or card: `StatusLine` (spinner and a verb such as “Checking…”; at most one button). Outside a window: a toast (`MessagePresenter`); `toast(…, opens: pane)` when a setting fixes it. The hotkey check without fixes: `CheckMessage`, which says “No mistakes” only when the text was really checked.
- **No privacy labels:** no pane, lock, cloud or “where text goes” line. A card's last line names the model (`ModelLine`); a popup or panel whose buttons need DeepSeek shows `NeedsKeyLine` while no key is saved.
- **One name and symbol per function:** `Feature`, used in the menu, popover, panel and Settings › Shortcuts. Buttons: Copy, Try again, then Replace or Apply on the right as the primary one.
- **Shortcuts** appear as keycaps or menu shortcuts and in tooltips, never in sentences. Labels are nouns for settings and verbs for buttons, sentence case, no full stop (`Apple Intelligence` and `System Settings` keep their capitals).

## Testing in real apps

- **Never send blind keystrokes** (⌘W, Return, ⌘A/⌘C) through System Events. Send a keystroke only after checking that the front app is the expected one, and abort otherwise. Don't re-activate the target app while the panel should have focus.
- Read results through the app's AppleScript dictionary (for example `text of document 1` in TextEdit) or Accessibility, not through the clipboard.
- Close test tabs and documents by URL or name (`close (every tab … whose URL contains …)`), never with keystrokes.
- **Never test in Slack, Discord, Telegram, or Mail compose** by pressing Return; it sends the message. Ask a person to test those apps.
- Grammarly Desktop may be running. It captures Return and restarts through its `com.grammarly.ProjectLlama.Shepherd` launch agent. Ask before stopping it.

## Workflow

- Commit only when asked, directly to `main` (the only branch). Don't create a feature branch unless the user explicitly asks.
- Before reporting work as done: build, test, and reinstall the app when app code changed.
- **When asked to build or release a new version:** settle the What's new screen first ([docs/releasing.md](docs/releasing.md#whats-new)). Read the commits since the last tag (`git log $(git tag --sort=-v:refname | head -1)..HEAD`), then ask whether to **update** the screen (draft a user-facing entry at the top of `App/WhatsNew/whatsnew.json`, show it, and let the person approve or edit it) or **hide** it (`{"version": "x.y.z", "date": "yyyy-MM-dd", "hidden": true}`). Check with `Scripts/check-whats-new.py x.y.z`, preview with `.build/debug/Grammar --whats-new-demo`, commit, then run `Scripts/release.sh`.
