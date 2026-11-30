# AI conversion workers

`PdfReaderJob` enqueues on `ai_conversion`. The `aiworker` process runs only that
queue, with 10 threads by default. The general `worker` runs `default` with three
threads for scrapers, document conversion, and other jobs. Both Procfile and
container deployment paths define these processes; CI publishes and releases a
separate `aiworker` image from the same application layers.

Run locally with `POSTGRES_USER=ck ruby bin/ai-worker` alongside the general
worker. Set `AI_CONVERSION_CONCURRENCY=6` to change AI threads per process.
The launcher sets `RAILS_MAX_THREADS` inside that process to the same value so
the database pool follows concurrency without changing web or general workers.
Database URL pool parameters, if configured, must also accommodate this value.

## Rollout and existing jobs

Deploy the code and enable at least one `aiworker` dyno before enqueueing new
conversions. Publishing the new image does not itself scale the process up.
After deployment, use `heroku ps:scale aiworker=1 --app <app>` for the intended
environment. Change threads using
`heroku config:set AI_CONVERSION_CONCURRENCY=6 --app <app>`; scale the process
count independently with `ps:scale aiworker=2`. These are operator commands,
not actions performed by this change.

Jobs already queued, scheduled, or retrying keep their serialized `default`
queue. Leave the general worker running to drain them. The queue change does
not accelerate that existing backlog. Do not enqueue a second forced sample
refresh while the first is pending: that would repeat paid API calls. If the
current backlog must be accelerated immediately, plan an explicit targeted
queue migration with workers quieted; do not bulk move the default queue,
which also contains unrelated jobs.

## Throughput and capacity

Ten threads is a starting configuration, not a measured optimal value. With
network wait dominating, it permits up to ten concurrent conversions per AI
process instead of sharing three threads with all jobs. PDF extraction and
database persistence still consume CPU and memory. Increase concurrency in
steps after observing queue latency, completed PDFs per minute, job duration,
memory/GC, database connections, and API throttling/retries. Watch extraction
review errors separately from Sidekiq failures.

Budget connections across all processes: each AI worker has a pool equal to
its thread count, in addition to general workers, web processes, and operational
connections. Provider token/request limits may cap throughput before thread
capacity does. Sidekiq retries failed jobs; avoid increasing threads further
when throttling or database contention is already growing.

## Request timeouts and retries

`AI_CONVERSION_REQUEST_TIMEOUT` defaults to 600 seconds for every model and must
be a positive integer. `AI_CONVERSION_MAX_RETRIES` defaults to 2 and must be a
nonnegative integer: a newly enqueued `PdfReaderJob` gets its original execution
and at most two automatic Sidekiq retries. Exhausted jobs remain in Sidekiq's
dead set for deliberate review. These settings do not change the model, prompt
or extraction validation. Restart the AI worker after changing its environment
or deploying this code.

Old job payloads retain their serialized retry policy. Quiet consumers and inspect
saved results before deliberately replacing specific timeout jobs with a fresh
bounded budget. Do not bulk reset the retry set or requeue successful documents.

If the final jobs appear idle, inspect the retry set as well as the queue and
busy count. Large responses can repeatedly time out and wait in backoff while
Sidekiq itself is healthy. Previously, non-GPT-5.4 requests inherited the SDK's
120-second timeout; logs showing that cutoff identify an older client/process.
Transport failures occur before a new OpenAIImport response is saved. Increasing
concurrency does not lengthen the timeout, and re-enqueueing cannot recover a
response that was never received.

Config changes create a release and restart the app's dynos; wait for the
release phase before inspecting the new worker. Verify actual concurrency in
`Sidekiq::ProcessSet`, since a one-off launched while the release is pending can
still see the preceding release's environment. Dyno size and thread count are
independent controls. For a Standard-2X worker, six threads can be trialed while
measuring memory and throughput; this is not a measured capacity guarantee.
See the [reviewed sample rollout](sample_source_production_rollout.md) for the
replacement-only conversion commands and the separate membership operation.

See [Sidekiq's concurrency and queue documentation](https://github.com/sidekiq/sidekiq/wiki/Advanced-Options)
and the [sample refresh runbook](ai_sample_set_report.md).
