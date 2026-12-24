# Grammar Skills

Skills are editable detection rules for Grammar. The app owns the execution engines; this folder owns the rules.
Edit a file here and Grammar reloads it automatically. No rebuild or reinstall is needed.

This folder is the live copy in:

`~/Library/Application Support/Grammar/Skills`

## Start a new skill

1. Copy `_template.skill.json` in this folder (or click **Create Skill** in **Grammar Settings › Skills**).
2. Rename the copy so it ends in `.json` and does **not** start with `_`, for example `team-style.json`.
3. Give it a unique lowercase `id`, then edit `rules`.
4. In **Settings › Skills**, enable the skill and check the rule count and status.

Files beginning with `_` or `.` are ignored. `README.md` is documentation only.

## Top-level format

| Field | Required | Meaning |
|---|---:|---|
| `schemaVersion` | no | Must be `1`. Defaults to `1`. |
| `id` | yes | Stable unique ID: 2–64 lowercase letters, digits, `.`, `_`, `-`. Its check ID is `skill.<id>`. |
| `name` | yes | Name shown in Settings › Skills. |
| `description` | no | Short explanation shown in Settings. |
| `category` | yes | A category from the table below; sets the popup category and color. |
| `severity` | no | `error`, `suggestion`, or `preference`. Defaults from the category. A rule may override it. |
| `trigger` | no | `asYouType` (default; hotkey and live review) or `onDemand` (hotkey/document panel only). |
| `priority` | no | Integer; default `20`. Higher wins when two findings overlap. |
| `enabled` | no | Default `true`. This is the initial state; the switch in Settings stores your choice separately. |
| `define` | no | `{"NAME": "regex"}`: parts used in several rules, written `{{NAME}}` in `find`, `before` and `after`. |
| `rules` | yes | Non-empty array of rules. Put more specific rules first when they may overlap. |

## Detection classes

Grammar Skills v1 has five local, deterministic rule types:

| `type` | Use it for | Default matching | Default replacement |
|---|---|---|---|
| `phrase` | Words and phrases that should become another wording | Whole words, case-insensitive, spaces match any whitespace | Keeps the original capitalization |
| `term` | Canonical names, products, and terminology | Whole words, case-insensitive | Always uses the exact `replace` spelling |
| `regex` | Punctuation, spacing, repeated patterns, or capture-group rewrites | ICU regular expression, case-sensitive | Uses the exact `replace` string |
| `words` | A list of wrong and right forms that share one reason and one context | Whole words, case-insensitive | The entry's right form, in the original capitalization |
| `article` | “a” or “an” before the word `find` describes | ICU regular expression for the next word | The article the word's first sound needs; nothing when the sound isn't certain |

In `phrase`, `term` and `words` rules an apostrophe in `find` matches both `'` and `’`, a preceding “a” or “an” changes with the
new wording, and a phrase alone between quotation marks is left alone.

Every rule has:

| Field | Required | Meaning |
|---|---:|---|
| `id` | yes | Unique within the skill; also appears in diagnostics. |
| `type` | yes | `phrase`, `term`, `regex`, `words`, or `article`. |
| `find` | not for `words` | Literal text for `phrase`/`term`; ICU pattern for `regex` and `article`. |
| `replace` | not for `words`, `article` | Replacement text. Use `""` to delete, or `$1`, `$2` for regex capture groups. |
| `words` | for `words` | `{"wrong": "right", …}`. A key may be a phrase, without hyphens. Without `before` and `after` every entry has an ID of its own (`skill-id/wrong`), so one can be turned off alone. |
| `reason` | yes | Explanation shown in the correction popup. In a `words` rule `%@` stands for the correction. |
| `enabled` | no | Default `true`; turn one rule off without deleting it. |
| `caseSensitive` | no | Default `false` for `phrase`/`term`, `true` for `regex`. |
| `preserveCase` | no | Default `true` for `phrase`, `false` for `term`/`regex`. |
| `wholeWord` | no | Default `true` for `phrase`/`term`, `false` for `regex`. |
| `canAutoApply` | no | Default `true`. `false` keeps the fix out of Apply All while still allowing confirmation. Use it for wording preferences. |
| `dotMatchesNewlines` | no | Regex option; default `false`. |
| `anchorsMatchLines` | no | Regex option; default `false`. |
| `severity` | no | Optional rule-level override of the skill severity. |
| `before` | no | Optional ICU regex for the 160 characters immediately before the match. The string ends at the match boundary, so `\\b(?:think|hope)\\s*$` can test an immediate prefix. |
| `after` | no | Optional ICU regex for the 160 characters immediately after the match. The string starts at the match boundary, so `^\\s*(?:please|now)` can test an immediate suffix. |
| `alternatives` | no | Optional list of other replacements for the same match. The first two distinct alternatives are retained. |
| `needs` | no | Lower-case words, one of which is in every match. The rule is skipped for a paragraph without them, which keeps a costly regex fast. |
| `formerIDs` | no | IDs of earlier rules this one replaces (`skill-id/rule-id` for a rule of another skill). A rule the user turned off stays off. |

### Categories

`spelling`, `grammar`, `clarity`, `punctuation`, `rewrite`, `academic`, `translation`, `tone`, `fluency`,
`inclusive`, `readability`, `citation`, `style`, `aiStyle`.

### JSON escaping for regex

JSON requires backslashes in regex to be doubled. For example, a word boundary is written as `\\b`, and `$1`
refers to the first capture group:

```json
{
  "id": "duplicate-word",
  "type": "regex",
  "find": "\\b(\\p{L}+)\\s+\\1\\b",
  "replace": "$1",
  "reason": "This word is repeated.",
  "caseSensitive": false
}
```

## What runs automatically

- Text in URLs, code, protected names, and the user's personal dictionary follows Grammar's normal protections.
- Invalid JSON, a duplicate skill ID, an unknown category, or an invalid regex appears under **Needs attention**
  in Settings › Skills; other valid skills still load.
- Changes to a skill invalidate cached paragraph results automatically, so the next check uses the new rules.

Algorithmic checks such as long-sentence/passive-voice metrics, citation parsing, AI-style signal scoring, and
cloud model prompts stay in the app engine and are not represented by this folder format. The Email tab and
Reports tab in the document panel also stay in the engine because they analyse whole-document structure and
readability rather than match individual phrases.

## Bundled English packs

The shipped packs cover common spelling, essential grammar, common learner errors (“although … but”, “discuss about”,
“informations”), punctuation and spacing, email clarity and tone,
concise phrasing, business clarity, academic style and repeated/redundant wording. The business and academic
packs use `onDemand`, so they run on the check shortcut or in the document panel instead of underlining every
informal phrase while typing.
