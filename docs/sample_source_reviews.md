# Source agreement for the sample set

A PDF attachment establishes provenance, not agreement between the document and
the stored baseline. RAPIDS API work processes can differ from the approved PDF;
legacy structured imports can also have incorrect titles, codes, hierarchy,
hours, or document associations. Validate the baseline against the PDF before
using it as expected output in an extraction benchmark.

## Review policy

Freeze the original member UUIDs and record each source import, blob checksum,
PDF hash, extracted-text hash, and relevant pages. Check every member, including
records with a blank historical `source`. Keep three dispositions separate:

- `verified`: source screening/review supports inclusion, with the scope and
  limitations recorded in `reason` and `evidence`.
- `excluded`: a confirmed baseline/source conflict, with occupation-specific
  evidence.
- `review`: incomplete or ambiguous evidence; do not describe these as confirmed
  wrong PDFs. An empty instruction baseline, missing agency, or poor text
  extraction alone does not prove an occupational mismatch.

Review occupation identity and aliases, printed codes, approach, process and
competency content/counts/hierarchy, instruction, and hours. Check for repeated
rows and missing continuation sections. A source narrative and its table can
disagree; reconcile ranges and totals before declaring the baseline wrong.
Shared documents require occupation-specific attribution. Inspect rendered pages
and use OCR where needed before treating absent extracted text as absent content.
Actually blank, truncated, or schedule-free PDFs are unsuitable for certifying
the missing schedules, even if their cover has the correct title.

Zero-only RAPIDS codes such as `0000` are placeholders and are excluded even
with a matching verified review. Check printed source labels as well as stored
codes when reviewing replacements. A blank code on a state standard without a
printed RAPIDS identifier does not by itself disqualify the standard.

Use source evidence, independently of the AI comparison or its score, to vet
replacements. Record changes to agency and approach composition. A changed cohort
is a new benchmark version; do not compare its aggregate accuracy directly with
an older cohort. Missing AI comparisons remain pending until separately run.

## Reviewed manifests

Keep manifests and record-level exports under ignored `tmp/`, rather than
committing operational UUIDs or source data. A manifest has this shape:

```json
{
  "version": 1,
  "reviews": [
    {
      "id": "<baseline UUID>",
      "status": "verified",
      "fingerprint": "<OccupationStandardSourceReviews.fingerprint(standard)>",
      "reason": "Describe the source review and its limitations",
      "evidence": [{"pdf_id": "<source UUID>", "page": 3, "quote": "Source evidence"}]
    }
  ]
}
```

`OccupationStandardSourceReviews` checks eligibility and binds the disposition to
current baseline attributes, registration agency, child rows, and source
attachments. Changes invalidate the fingerprint. Sample membership and timestamps
are excluded from it. A nonempty evidence array is required, but the loader does
**not** determine whether the review's semantic conclusions are correct: the audit
must establish those and state any automated screening limitations. A matching
hash certifies unchanged input, not correct content.

Sample selection requires an explicit manifest:

```sh
SAMPLE_SOURCE_REVIEWS=tmp/source-reviews.json DRY_RUN=true \
  bundle exec rails occupation_standards:select_sample
```

The selector admits only current verified baselines, including explicitly requested
manual conversions. AI-created standards remain excluded. A reviewed baseline
can already have an AI comparison on its source PDF. Applying an undersized sample
raises before changing existing membership; a dry run can show a shortfall.

## Targeted replacement

To retain reviewed original members and replace only removals, prepare a JSON plan
with `expected_ids` (the complete original membership) and `final_ids` (the complete
replacement membership). Arrays must have unique IDs and equal, positive sizes.
All final members must have current verified reviews.

```sh
# Defaults to dry run; explicit DRY_RUN makes the intent clear.
DRY_RUN=true bundle exec rails \
  'occupation_standards:replace_sample_members[tmp/plan.json,tmp/source-reviews.json]'

# Apply an intended, reviewed plan in the current environment.
DRY_RUN=false bundle exec rails \
  'occupation_standards:replace_sample_members[tmp/plan.json,tmp/source-reviews.json]'
```

The service checks current membership and review fingerprints, then transactionally
updates only `sample_set`. Standards, UUIDs, timestamps, children, provenance, and
AI comparisons are preserved. Reapplying the same plan is idempotent. Changed
membership or stale reviews abort the operation. It does not deploy or synchronize
database changes; a production application needs separate authorization and
revalidation against that database.

## Why title scores are not source audits

`OccupationStandardSampleSetScoreReport` scores the raw baseline/AI titles using
unique lowercase ASCII alphanumeric tokens. Their Jaccard overlap must be at least
0.8 to earn the title point. The occupation pairing code separately normalizes
parentheses and approach suffixes, uses codes, and can resolve unique aliases.
Thus a correctly paired title can lose its point because the baseline includes
revision/code/approach text. Conversely, word order and repeated tokens have no
effect on this score. Do not remove a baseline solely for a low title score or
change the eleven-point rubric while cleaning source agreement.

The same unique-token behavior makes duplicated processes invisible to text
similarity. Structural checks and direct source evidence remain necessary.

## Ingestion mechanisms to investigate

The current RAPIDS matcher finds an existing standard by title and organization.
It assigns mutable attributes, but `ImportDataFromRAPIDSJob` builds work processes
and fetches/links the source only for new records. A later API representation can
therefore coexist with earlier child data and provenance. New records also accept
API DWA/task rows without comparing them with the document; `RAPIDS::WorkProcess`
reads `tasks.first`. These are observable implementation risks, not proof of the
historical cause of any particular bad record. Inspect saved payloads and import
history before attributing an individual conflict or changing ingestion behavior.
