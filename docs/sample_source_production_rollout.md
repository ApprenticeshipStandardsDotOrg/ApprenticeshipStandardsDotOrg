# Deploying the reviewed sample and converting its replacements

This procedure applies the reviewed membership plan. It does not randomly
reselect 500 records or force-refresh the whole sample. Keep private manifests,
payloads, logs and exports in ignored `tmp/`. Set `PRODUCTION_APP` privately in
your operator shell. Commands below are instructions, not authorization to run
unrequested production changes.

## 1. Deploy the code

Review and commit the intended application, `bin/` scripts, regression specs and
documentation; keep `tmp/` out of git. Merge through the normal deployment path.
`.github/workflows/deploy.yml` builds web, worker, aiworker and release images,
deploys staging first, then production. Wait for that workflow/release to succeed.
This change adds no migration, but the normal release hook still runs migrations
and after-party tasks. A code deployment does not update sample membership.

```sh
heroku releases --app "$PRODUCTION_APP"
heroku ps --app "$PRODUCTION_APP"
```

## 2. Set and verify worker capacity

For the approved Standard-2X/six-thread trial:

```sh
heroku ps:type aiworker=standard-2x --app "$PRODUCTION_APP"
heroku config:set AI_CONVERSION_CONCURRENCY=6 AI_CONVERSION_REQUEST_TIMEOUT=600 AI_CONVERSION_MAX_RETRIES=2 --app "$PRODUCTION_APP"
# Run only if no aiworker is currently enabled.
heroku ps:scale aiworker=1 --app "$PRODUCTION_APP"
```

Skip changes already applied. Changing config vars creates a release and restarts
the app's dynos; wait for its release phase and worker registration before
enqueueing. The general worker remains on `default` at its own concurrency.
The AI launcher sets its process-local database pool to its concurrency. Keep
aggregate web/general/AI database connections within the database's capacity.

The deployed client defaults to the same 600-second timeout and two-retry limit;
the explicit config values make the intended policy visible. The retry limit
applies to newly enqueued payloads. Existing retry jobs retain their earlier
serialized limit and need individual review before any targeted recovery.

Six threads is a measured trial, not a demonstrated optimal setting. API wait
can dominate time, but PDF text/response allocation and child persistence consume
memory and CPU. Watch memory, completed PDFs per minute, provider throttling,
database timeouts, retries and restarts. R14/R15 events support investigating
memory pressure; a dyno being `up` does not establish the cause of an earlier
crash. If memory pressure persists, reduce threads before rerunning failed jobs.

Relevant Heroku references:
[dyno sizes](https://devcenter.heroku.com/articles/dyno-sizes),
[memory behavior](https://devcenter.heroku.com/articles/dyno-memory-behavior),
[config-var restarts](https://devcenter.heroku.com/articles/config-vars).

## 3. Build the private transfer payload locally

From the reviewed checkout, with the original audit artifacts available:

```sh
mkdir -p tmp/reviewed-sample-rollout/production
bundle exec ruby bin/build-sample-source-rollout.rb \
  tmp/reviewed-sample-rollout/plan.json \
  tmp/reviewed-sample-rollout/source-reviews.json \
  tmp/reviewed-sample-rollout/production-payload.json \
  tmp/reviewed-sample-rollout/conversion-preflight.json
```

The one-off validation/export commands below explicitly use Standard-2X memory;
this is separate from the AI worker's dyno size.

Build the plan against the actual current production membership and the desired
final local membership. Do not use an intermediate local replacement plan as the
production starting set. Revalidate the complete final review manifest, including
zero-placeholder exclusions, before packaging. The payload contains the original/final member IDs, only the final members'
verified reviews, and the approved conversion settings. The builder prints its
SHA-256 and member/replacement counts. It emits one newline-terminated JSON
record so the remote runner does not need to wait for an EOF from the CLI.
It contains no credentials and must not be committed.

The optional fourth argument pins the requested model, reasoning, JSON mode and
database prompt hash from the local conversion preflight. Enqueue refuses a
mismatch in production. Review differences rather than automatically activating
a prompt, changing the production model, or regenerating baseline fingerprints.

## 4. Export current production reports before changing membership

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'COUNT=0 BASELINE_ONLY=false bundle exec rails "occupation_standards:sample_set_score_report[-]"' \
  > tmp/reviewed-sample-rollout/production/scores-before.csv

heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'COUNT=0 BASELINE_ONLY=false bundle exec rails "occupation_standards:sample_set_report[-]"' \
  > tmp/reviewed-sample-rollout/production/structure-before.csv
```

Check that each file is CSV with the intended UUID set. Do not interpret startup
log lines as CSV data. These commands stream files directly to the local shell;
files written inside a one-off dyno disappear with that dyno and are not available
to the next invocation. See [Heroku one-off dynos](https://devcenter.heroku.com/articles/one-off-dynos).

## 5. Preview the exact membership replacement

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'SAMPLE_REVIEW_ACTION=preview bundle exec rails runner bin/sample-source-rollout.rb' \
  < tmp/reviewed-sample-rollout/production-payload.json \
  > tmp/reviewed-sample-rollout/production/membership-preview.log
```

Read the output and check the counts against the audit plan. The runner checks
every final source review against the **production** baseline attributes,
registration agency, child rows and attachment identity/checksum. It also checks
that current membership is the pinned original or already-applied final set.
The preview does not alter membership or enqueue jobs.

If it reports stale/missing reviews or changed membership, stop and investigate
those production records. Local fingerprints are not evidence that production
data is identical. Do not recompute production fingerprints merely to bypass the
guard or overwrite production baselines with local data.

## 6. Apply the reviewed membership once

After the preview is accepted:

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'SAMPLE_REVIEW_ACTION=apply bundle exec rails runner bin/sample-source-rollout.rb' \
  < tmp/reviewed-sample-rollout/production-payload.json \
  > tmp/reviewed-sample-rollout/production/membership-apply.log
```

The operation revalidates the input, changes only `sample_set` transactionally,
preserves size and UUIDs, and is idempotent. It does not delete or rewrite
standards, child data, attachments or existing AI comparisons. A code rollback
does not roll back database membership; retain the original plan and handle any
intentional membership rollback separately.

## 7. Preview replacement-only conversions

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'SAMPLE_REVIEW_ACTION=enqueue_preview bundle exec rails runner bin/sample-source-rollout.rb' \
  < tmp/reviewed-sample-rollout/production-payload.json \
  > tmp/reviewed-sample-rollout/production/conversion-preview.log
```

Review settings, live worker queues/concurrency, available/pending replacement
comparisons, source errors and the proposed PDF jobs. Counts can differ from
local because production may already have completed conversions. Membership and
reviews must still match. This action does not enqueue jobs.

The scope is only `final_ids - expected_ids`. PDFs are deduplicated. A valid
report-selected comparison is reused. A PDF with no attempts gets `force: false`;
a missing comparison on a PDF with existing attempts gets `force: true` so the
normal converter can retry and safely update matched AI UUIDs. A shared source
can produce/update sibling AI occupations on that same PDF. Inspect ambiguous
or failed comparisons separately; report selection is not itself a source audit.

Queued, running, retrying and scheduled PDF jobs are skipped. This also avoids
duplicating an earlier production refresh. Do not run the full-sample forced
refresh or `reset_sample_ai_conversions` for this operation.

## 8. Enqueue once and monitor

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'SAMPLE_REVIEW_ACTION=enqueue bundle exec rails runner bin/sample-source-rollout.rb' \
  < tmp/reviewed-sample-rollout/production-payload.json \
  > tmp/reviewed-sample-rollout/production/conversion-enqueue.log

heroku logs --tail --dyno aiworker --app "$PRODUCTION_APP"
```

The runner checks the approved model/prompt settings and live AI worker, uses an
enqueue lock, and records enqueued source PDFs in Redis under this plan's hash.
Repeated invocations skip those PDFs, even if a later validation failure leaves
their comparison pending. The marker is not a success claim. Do not delete it
to trigger bulk retries; investigate individual errors before authorizing an
explicit source-specific forced retry. Retain the enqueue output/job IDs.

Check status as often as needed without enqueueing:

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'SAMPLE_REVIEW_ACTION=status bundle exec rails runner bin/sample-source-rollout.rb' \
  < tmp/reviewed-sample-rollout/production-payload.json \
  > tmp/reviewed-sample-rollout/production/conversion-status.log
```

Queue drain alone is not successful extraction. Review `source_errors` and
remaining pending comparisons; inspect Sidekiq failures/retries and server
memory in the dashboard. Stored responses may already exist after a persistence
or indexing error—inspect them before repeating paid calls.
The status fields cover replacements; pre-existing gaps among retained members
are outside this targeted enqueue scope.

## 9. Export and validate the new cohort

Repeat step 4 with `scores-after.csv` and `structure-after.csv` output paths.
Validate exactly the planned final UUID set and 500 rows. Keep pending comparison
counts beside the scores. This is a new cohort, so its aggregate percentage is
not a before/after extraction-improvement measurement against the old sample.

Deployment, membership replacement and AI conversion are separate steps. The
readable source-audit policy and manifest limitations are documented in
[sample source reviews](sample_source_reviews.md).

## 9. Apply reviewed field corrections and align the local database

A code deployment and membership replacement do not transfer local corrections.
Use the separate [reviewed AI repair workflow](reviewed_ai_repairs.md) after the
intended conversions. Inspect and preview each private payload in production;
then apply only when its source and field-state guards pass. A missing or invalid
comparison must be resolved first. A changed target field requires a fresh source
review, not automatically replacing its fingerprint.

The enqueue runner reports `review_required_pdf_ids` and excludes them from its
automatic enqueue list: forcing a PDF with valid existing AI results can rewrite
those siblings. Review saved/canary responses for those sources before any
intentional force refresh. Existing queued/running/retry work is also excluded.
Do not run a broad full-sample forced refresh to establish consistency.

Export final production score and structural CSVs on the exact final UUID set.
Retain pending/error rows and compare with local by UUID using the same report
version. Identical membership does not imply identical historical AI outputs:
provider reruns can differ. Treat production as the authority after the reviewed
rollout, rather than repeatedly regenerating both databases to chase agreement.

Once all intended local-only changes have been applied/reconciled in production
and private evidence/payloads are saved, an intentional production-to-local refresh
can establish a common database snapshot:

```sh
POSTGRES_USER=ck bin/pull_production_database
```

This command replaces the development database and requires its explicit database
name confirmation. Do not run it before the reviewed corrections are safely
represented in production. It also rebuilds development Elasticsearch; see
[development Elasticsearch](development-elasticsearch.md). Export the same local
reports afterward and compare membership, score rows and prompt hashes with the
production snapshot. Subsequent production changes may create new divergence.
The rollout instructions do not authorize a restore or any production mutation.
