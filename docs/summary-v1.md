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

`classification.ruleVersion` and `classification.catalogRevision` are strings identifying the rule set and language catalog in the running program. The ledger does not store historical versions per record, so these values cannot establish which versions classified earlier activity.

`coverage.incompleteSources` is the integer count of sources currently marked incomplete. A repaired source leaves this count when marked complete. The ledger does not record unresolved volumes. Even zero incomplete sources cannot guarantee full coverage. `coverage.limitation` is the string “Observed Git activity only. Missing observations do not establish inactivity.”

## Language objects

`language` is the Unicode language name as stored. Four fields each contain a metrics object. `overall` covers all activity, `independent` and `ai-assisted` cover the corresponding declarations, and `unassigned` covers activity without a declaration. Each mode has its own dates and span. Modes can overlap on the same date, which counts only once in `overall`.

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
