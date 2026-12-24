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

Measured 2026-12-24 with `ai_style_fit.py`. AUROC: 0.5 is chance, 1 is perfect. “Before” is the model of 1.1.0 build 15, scored with its raw value where the app showed no rate (under 50 words). These texts were not fitted, except the 70 college essays inside `final`.

| Words | `final` before | `final` now | `final2` before | `final2` now |
|---|---|---|---|---|
| under 25 | 0.508 | 0.624 | 0.488 | 0.633 |
| 25–49 | 0.508 | 0.697 | 0.479 | 0.717 |
| 50–99 | 0.540 | 0.736 | 0.489 | 0.786 |
| 100–149 | 0.570 | 0.771 | 0.510 | 0.826 |
| 150–299 | 0.613 | 0.796 | 0.546 | 0.859 |
| 300 and more | 0.659 | 0.805 | 0.667 | 0.880 |
| all | 0.547 | 0.729 | 0.522 | 0.782 |
| AI found at 1% / 5% false alarms | 5% / 12% | 14% / 29% | 2% / 8% | 21% / 39% |
| Human “some” / “strong” | 2.4% / 0.2% | 0.6% / 0.1% | 1.8% / 0.0% | 0.2% / 0.0% |
| AI “some” / “strong” | 8.7% / 1.6% | 13.1% / 7.2% | 3.8% / 0.3% | 10.5% / 4.6% |

- **Round 2** (before the limits below) marked 32% of the US college application essays as “some” and 8% as “strong”: it knew polished first-person writing only from machines. Round 3 added the 70 essays, CC-licensed web pages and news to the fit, and raises the limits until no kind of human text passes 4.5% “some” or 0.8% “strong” in cross-validation. That costs detection: “some” fell from 22.6% to 13.1% of the AI texts in `final` and from 20.7% to 10.5% in `final2`; “strong” hardly changed. Both sets had been read before, so they only check for a loss.
- **Application essays, not fitted:** 107 essays (625 pieces) from admissions pages of Johns Hopkins, Hamilton, Connecticut College and Tufts, archived before November 2022: “some” 3.7% (95% interval 2.1–5.7), “strong” 0.5% (0–1.1); round 2: 29.0% and 5.4%; build 15: 1.8% and 0%.
- **`final3`** (22,480 human pieces), “some” / “strong”, round 2 → now: news analysis by academics (360info) 10.6 / 1.2 → 2.7 / 0.6; IvyPanda academic essays 5.8 / 0.5 → 1.4 / 0.3; Public Domain Review 4.9 / 0.5 → 1.1 / 0.2; Paul Graham 3.9 / 0.1 → 0.9 / 0.1; work emails (Enron) 1.9 / 0.1 → 0.3 / 0.0; personal web pages 2.6 / 0.2 → 0.5 / 0.1; letters 2.7 / 0.9 → 2.7 / 0.9 (111 pieces). By mistake it was scored once with the lower limits first; the choice was already made and didn't change. Its 84 `college-new` essays show 14.4 / 6.9, but that set names no authors or dates (2024), and rows 22–69 look generated (one template, “a testament to my perseverance”); the other rows show 4.7 / 1.9.
- **Non-native writers:** EssayForum 0.2 / 0.0 (5,079 pieces), TOEFL 0.9 / 0.0 (325), Chinese learners 2.2 / 0.0 (93).
- **Weak spots:** AI text edited to sound human (12% “some”), newer models in Reddit style (3% “some”), anything under 50 words.
- **DeepSeek as a judge:** three prompts on 46 dev texts (AUROC 0.777 for the shipped one, 0.755 and 0.782 for new ones, local model 0.892), so the shipped prompt stayed and its share was set to 0.2. On 156 `final` texts with the round 2 model: local 0.746, DeepSeek alone 0.647, blend 0.749. The judge adds the reasons and rewrites, not accuracy.
- Tried and dropped: boosted trees on the measurements alone (clearly worse), a larger share for DeepSeek.
