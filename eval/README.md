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
| `checks/`, `checks_report.py` | Rule and recorded-LLM gate for the writing checks. Rule datasets are exact matches; LLM span and `advanced` datasets record `replies.jsonl` (`--live` with `GRAMMAR_DEEPSEEK_KEY`) and score precision/recall/F0.5 plus false alarms on clean cases. |
| `ai_style_fit.py` | Fits and measures the local AI-style model on public texts that are not in the repository (sources in the script). Held out: Wikipedia, biomedical papers, news, Chinese learners; Google, DeepSeek, xAI and the textsight models. Last run (565 human, 207 AI texts held out): AUROC 0.83 (0.68 before the model), “strong” on 0 human texts and 11% of AI texts, “some” on 6% and 49%; humanized AI text mostly passes (4%). |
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
