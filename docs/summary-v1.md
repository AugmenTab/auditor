# Auditor JSON summary, version 1

The root object covers the full local ledger, including archived activity. All fields below are present. Only `span` and `average` in a metrics object can be `null`. Object member order has no meaning.

| Root field | Type | Meaning |
| --- | --- | --- |
| `schemaVersion` | integer | Always `1` |
| `timezone` | string | Always `UTC`, including date and year boundaries |
| `definitions` | object | Three strings explaining `activeDays`, `span` and `average` as defined below |
| `classification` | object | Current classifier metadata |
| `coverage` | object | Current scan completeness and observation limits |
| `languages` | array | One object per active language in ascending Unicode code point order, empty when there is no activity |

`classification.ruleVersion` and `classification.catalogRevision` are strings identifying the rule set and language catalog in the running program. These fields identify the exporter only. Ledgers from schema 2 onward retain historical methods and versions for newly ingested commits. Use the optional v2 report below for that evidence.

`coverage.incompleteSources` is the integer count of sources currently marked incomplete. A repaired source leaves this count when marked complete. Version 1 omits unresolved volumes. Even zero incomplete sources cannot guarantee full coverage. `coverage.limitation` is the string “Observed Git activity only. Missing observations do not establish inactivity.”

## Language objects

`language` is the Unicode language name as stored. Four fields each contain a metrics object. `overall` covers all activity, `independent` and `ai-assisted` cover activity with that effective mode, and `unassigned` covers the rest. The mode comes from a source declaration, a recorded AI co-author match or the configured fallback, in that order. The report does not say which one applied. Each mode has its own dates and span. Modes can overlap on the same date, which counts only once in `overall`.

## Metrics objects

| Field | Type | Meaning |
| --- | --- | --- |
| `activeDays` | integer | Number of distinct UTC author dates with nonzero language additions or deletions |
| `span` | object or `null` | `first` and `last` are inclusive active date endpoints, each an ISO `YYYY-MM-DD` string |
| `average` | object or `null` | Exact active days per calendar year, as a reduced fraction with integer `numerator` and positive integer `denominator` |
| `yearly` | array | Objects with integer `year` and integer `activeDays` for that UTC calendar year, ascending from the first through the last year inclusive |
| `additions` | integer | Total language lines added |
| `deletions` | integer | Total language lines removed |

The average divides `activeDays` by the number of years in the span before reducing the fraction. Partial years count once. Intervening years with zero activity appear in `yearly` and count toward the divisor. For an empty mode, all counts are zero, `yearly` is empty, and `span` and `average` are `null`.

## Privacy

The summary excludes project and source identifiers, paths, commit identifiers and messages, personal details, source material, and library or framework evidence. Language labels and aggregate dates and counts are public.

## Version 2

`auditor export --summary-version 2` sets `schemaVersion` to integer 2 and
adds the required root object `provenance`. The existing fields retain their
v1 semantics. The default and `--summary-version 1` still emit exactly v1.

- `unknownCommits` counts retained commits with no historical classification
  run. All schema 1 commits fall in this group, even after migration. Their
  known language counts contribute to metrics, but their methods, versions
  and unresolved volumes cannot be reconstructed.
- `history` is an array grouped by `ruleVersion`, `language`, and `method`
  in that order. Each row includes these three strings and integer `additions`
  and `deletions`. For method `unclassified`, `language` is JSON null.
  Sum these rows for known unresolved volume. Other methods are `filename`,
  `extension`, `shebang`, `modeline`, `syntax` and `override`. Counts describe
  historical sides processed under the recorded rules. Rule identifiers
  include the pinned catalog revision. Runs without eligible lines add no rows.
  User override paths and configuration contents remain private.
- `localLanguages` lists current project-specific metadata independent of
  activity. Look up `language` equal to `Black` to obtain `extension` equal
  to `.blk` and `color` equal to `#000000`. The upstream catalog revision
  does not imply upstream recognition of Black.

The SQLite snapshot preserves the ledger schema and individual records with
either report version. Only the snapshot supports restoration.
