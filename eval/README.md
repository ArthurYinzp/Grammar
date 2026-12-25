# eval — grammar-correction benchmark

Gate for any prompt, model, or post-filter change. Python 3, stdlib only.

## Files

| File | Purpose |
|---|---|
| `dataset.py` | 80 test cases: `ERR` (45 with errors), `OK` (22 correct, must stay unchanged), `CASUAL` (6 chat lines), `EDGE` (7 tricky: non-English, injection, questions), `PARAGRAPH` (5 sentences, 7 errors). Settings sets (42 more, scored separately): `UK_OK` (8), `UK_ERR` (6), `CHAT` (8), `CHAT_ERR` (6), `LEVEL` (7, expected output per check level), `PROTECT` (7). Language gate sets (no model, `language_report.py`): `LANG_FOREIGN` (14), `LANG_SHORT` (6), `LANG_MIXED` (4), `LANG_ENGLISH` (12). |
| `bench.py` | Core runner + prompts (`basic`, `fewshot`, `fewshot-uk` = `Prompt.systemUK`). Default backend: Ollama (`localhost:11434`). `BENCH_SETTINGS=0` skips the settings sets. |
| `guard.py` | Applies the post-filters (similarity < 0.75 → drop, style-only change → drop) and reports raw → guarded scores. |
| `code_report.py` | Code detector gate: every benchmark input, `LANG_ENGLISH`, the repo's Markdown docs (fenced code removed) and the long-field page must stay prose; the 67 adversarial prose cases in `code_cases.json` must stay prose too; source files must count as code. Via `filter/ --code` (`CodeDetector.scan`). No model needed. |
| `language_report.py` | English boundary gate: runs every benchmark input, `LANG_ENGLISH`, the repo's docs and the long-field page (must stay English), `LANG_FOREIGN` (fully left out) and `LANG_MIXED` (foreign sentences only) through `LanguageGate` via `filter/ --language`. No model needed. |
| `rewrite_cases.py`, `rewrite_report.py` | Rewrite detection (`RewriteDetector`): 62 extra inputs scored through Core (`filter/ --rewrite`) against `results_rewrite_e4b.json` and `results_settings/`. `-v` lists rewrites, `-t` the ratio table. |
| `settings_report.py` | Scores the settings (US/UK, check level, casual, protect) on a `fewshot` + `fewshot-uk` run through Core (`grammar-eval-filter`), and verifies `bench.py`'s prompts are byte-identical to `Prompt.swift`. |
| `false_fixes.jsonl`, `false_fixes_report.py` | Regression file of wrong suggestions replayed through `CheckPipeline` (`filter/ --false-fixes`). Must stay all ok: run it with every post-filter, cache or prompt change, and add a line for every new wrong suggestion. No model needed. |
| `checks/`, `checks_report.py` | Rule and recorded-LLM gate for the writing checks. Rule datasets are exact matches; LLM span and `advanced` datasets record `replies.jsonl` (`--live` with `GRAMMAR_DEEPSEEK_KEY`) and score precision/recall/F0.5 plus false alarms on clean cases. `checks/skills`: `cases.jsonl` (own sentences of every Skill rule), `heldout.jsonl` and `independent.jsonl` (whole sentences, errors by class and correct look-alikes; reported only, never edited to pass). |
| `ai_style_corpus.py`, `ai_style_fit.py` | Cut public texts (sources and licences in the script; none are in the repository) into pieces, and fit and measure the local AI-style model on them. See [AI rate](#ai-rate). |
| `filter/` | Swift CLI tool (`grammar-eval-filter`, not part of the app) used by `settings_report.py`, `false_fixes_report.py`, `language_report.py`, `code_report.py` and `rewrite_report.py`. |
| `runner/` | `grammar-eval-run` (executable target, not part of the app): runs cases through Apple's on-device model (`--apple`, `AppleModelClient`) or an OpenAI-compatible endpoint (`--server URL`, `LLMClient`) and times each reply. Needs no Xcode or Python on the target Mac. |
| `export_cases.py` | Writes `cases.jsonl` (every `bench.py` case with stable IDs) and `page.jsonl` (the paragraphs of `docs/bench/long-field-300-fixes.html`) for the runner. |
| `bench_remote.py` | Turns a bench kit's returned `results/` into standard result JSONs in `results_apple/`, prints the speed table, then runs `report.py`, `guard.py` and `settings_report.py`. |
| `report.py` | Prints summary per results file; optional model substrings dump mismatches. |
| `results/` | Ollama benchmark runs (`<model>__<prompt>.json`). |
| `results_apple/` | Apple Intelligence runs (`eval/bench_remote.py`). |
| `results_settings/` | Recorded `fewshot` and `fewshot-uk` runs used by `settings_report.py` and `rewrite_report.py`. |

## Usage

```sh
# Local via Ollama
python3 eval/bench.py eval/results fewshot gemma4:e2b

# Reports
python3 eval/report.py eval/results                # raw scores
python3 eval/guard.py eval/results                 # scores after post-filters
python3 eval/false_fixes_report.py                 # known wrong suggestions stay fixed (-v lists every case)
python3 eval/settings_report.py eval/results_settings
python3 eval/language_report.py                    # English boundary (no model)
python3 eval/code_report.py                        # code detector (no model)
python3 eval/checks_report.py                      # writing checks (rules + recorded LLM)
```

## Apple Intelligence on another Mac

Apple's on-device model needs macOS 26 with Apple Intelligence on, so it can be measured on a second Mac with no Xcode and no Python.

```sh
Scripts/make-bench-kit.sh          # → build/grammar-bench-kit.zip
```

On the macOS 26 Mac: unzip, then in Terminal:

```sh
./run-apple.sh                     # quality (US, UK), first token, guardrails, lanes, long-field page
```

If macOS blocks the runner after AirDrop or a download, run `xattr -dr com.apple.quarantine .` in the kit folder. Back on the dev Mac, score everything with:

```sh
python3 eval/bench_remote.py ~/Downloads/grammar-bench-results/results
```

## AI rate

Measured 2026-12-25 with the app's own code (`grammar-eval-checks --ai-features`); the share of texts marked “some” (from 30) / “strong” (from 65). The coefficients are those of 2026-12-24; the limits, the passages of long texts and the chat-tool marks are new. All four sets had been read before, so they show the trade, not an untouched test.

| Set | Texts | Before | Now |
|---|---|---|---|
| `final` human | 11,274 | 0.6% / 0.1% | 6.8% / 1.1% |
| `final` AI | 8,290 | 13.1% / 7.2% | 34.0% / 15.5% |
| `final` humanized AI | 1,047 | 11.9% / 5.1% | 34.7% / 16.5% |
| `final2` human | 10,665 | 0.2% / 0.0% | 3.1% / 0.2% |
| `final2` AI | 8,933 | 10.5% / 4.6% | 35.4% / 16.0% |
| `final3` human | 22,480 | 1.3% / 0.3% | 9.8% / 2.1% |
| College application essays (115 essays) | 673 | 4.9% / 0.7% | 25.6% / 6.4% |
| All human | 45,092 | 0.9% / 0.2% | 7.7% / 1.5% |
| All AI | 17,223 | 11.8% / 5.9% | 34.7% / 15.7% |

- **Limits:** the 95% and 99% quantiles of the 4,593 human dev pieces the model wasn't fitted on, mostly Reddit answers, so other kinds of writing pass them more often. Fitted pieces were left out of the choice: they measure too well (with them the unseen dev texts showed 7.4% “some”). Before, no kind of human text was allowed above 4.5% / 0.8%.
- **AI found by length** (`final`, “some”): under 25 words 15%, 25–49 29%, 50–99 40%, 100–149 45%, 150–299 42%, 300 and more 36%.
- **Human kinds above 10% “some” or 3% “strong”:** `college-new` 41.2 / 15.2 (376 pieces, partly generated, see below), application essays 25.6 / 6.4, `old_testset` 24.1 / 13.0 (54), computer science reports 21.9 / 4.0 (654), news analysis by academics 18.7 / 5.1 (2,745), biomedical 17.9 / 0 (39), Chinese learners 12.9 / 2.2 (93), IvyPanda essays 12.0 / 2.6 (5,636), Public Domain Review 11.2 / 2.3 (1,416), pre-2022 Wikipedia 10.6 / 1.2 (682), old literature 10.1 / 2.7 (1,556).
- **Other non-native writers:** EssayForum 3.0 / 0.2 (5,079), TOEFL 7.7 / 0.9 (325), ELLIPSE 6.2 / 0 (128).
- **Weak spots:** Grok 4.6 (5% “some”), Gemini 3.7 Flash (7–8%) and GPT-5.6 (13–17%) writing Reddit posts; anything under 25 words.
- **Long texts:** a document of 600 words or more is rated by the higher half of its passages of about 200 words, held to the limits of 100 words. On 3,000 such documents of LLMTrace and DACTYL (never fitted, but used to choose this rule): human 0.2 / 0.1 → 4.6 / 0.4, AI 58.0 / 50.8 → 85.3 / 69.5; at 1% false alarms it finds 75% against 66% for the whole text at once. From 300 to 599 words passages gain nothing.
- **`college-new`** names no authors or dates, and rows 22–69 look generated (one template, “a testament to my perseverance”).
- **AUROC** of the model (unchanged): `final` 0.729, `final2` 0.782; under 25 words 0.62–0.63, 300 and more 0.81–0.88.
- **Other detectors**, on a fixed sample of the same sets (1,725 human, 1,000 AI pieces; AUROC, AI found at 1% / 5% false alarms): Gradient (DeBERTa-v3-large, 1.7 GB) 0.849, 20 / 45; Vanguard (ModernBERT-large, 1.6 GB) 0.795, 22 / 42; tropa-mini 0.789, 16 / 39 (by the makers of the `wasit` set); this model 0.732, 11 / 26; Fakespot 0.703; desklib 0.653; rasbt ModernBERT 0.601; TMR 0.580; E5-small 0.515. Vanguard at 4 bits (189 MB) no longer gives its own scores (rank correlation 0.68). None ships: no neural model is loaded.
- **Perplexity and Fast-DetectGPT curvature** (SmolLM2 135M and 360M, same sample): AUROC 0.55–0.60 alone, no clear gain beside Vanguard; at 5% false alarms overall the curvature marks 31% of the TOEFL texts (8 of 26).
- **DeepSeek as a judge** (2026-12-24): three prompts on 46 dev texts (AUROC 0.777 for the shipped one, 0.755 and 0.782 for new ones, local model 0.892), so the shipped prompt stayed and its share was set to 0.2. On 156 `final` texts: local 0.746, DeepSeek alone 0.647, blend 0.749. The judge adds the reasons and rewrites, not accuracy.
- Tried and dropped: boosted trees on the measurements alone (clearly worse), a larger share for DeepSeek.
