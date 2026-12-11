# ApprenticeshipStandards.org agent guide

Use this file as durable repository context. Inspect the relevant code before acting: this is a map and a set of constraints, not a substitute for the current implementation.

## Product and domain

ApprenticeshipStandards.org publishes searchable occupational standards: the on-the-job learning (OJL/OJT), competencies, related technical instruction (RTI/RSI), wages, and registration context for registered apprenticeship programs.

- `OccupationStandard` is a particular standard used by a sponsor/program. It is the primary public record and has a stable UUID used in external links.
- `Occupation` is a reference occupation from the federal RAPIDS occupation list. A RAPIDS code identifies that reference occupation; many standards can relate to it.
- `Onet` is an O*NET-SOC reference record. O*NET codes can change across releases, represented by `OnetMapping`.
- OA means the US Department of Labor Office of Apprenticeship. SAA means a State Apprenticeship Agency. `RegistrationAgency` records the governing agency type and optional state.
- States are not uniformly OA or SAA. Use `RegistrationAgency.registration_agency_for_state`; do not infer agency type from general intuition. California can have either and has explicit handling. Use the [federal apprenticeship system directory](https://www.apprenticeship.gov/about-us/apprenticeship-system) for jurisdiction defaults and the main Standards packet’s cover, registration approval/signature block, or Registration Agency definition for program-specific authority. An OA field office can register a program in some SAA jurisdictions. Appendix A’s National/State Occupation checkbox describes occupation scope. A cooperation credit is weaker evidence than a registration approval. For listed SAA states that method returns the SAA even when OA was requested. Do not replace this with a blanket OA-to-National override: many SAA documents carry federal template wording, and a full-sample replay lost more agency matches than it gained.
- Standards may be time-based, competency-based, or hybrid. Time-based work processes carry hours; competency-based processes carry competencies; hybrid data may carry both.
- National standard types are program standard, guideline standard, and occupational framework. A blank type is meaningful and should not be silently classified.

Extraction logic and tests must work for both OA and SAA documents. Do not improve the current OA sample by introducing OA-specific assumptions that reduce generality.

## Core data map

`OccupationStandard` belongs to a required `RegistrationAgency` and optionally to `Occupation`, `Organization`, and `Industry`. It owns ordered `WorkProcess`, `RelatedInstruction`, and `WageStep` records. A work process owns ordered `Competency` records.

Important `OccupationStandard` fields include `title`, `rapids_code`, `onet_code`, `ojt_type`, OJT/RSI hour ranges, `national_standard_type`, `source`, `status`, registration dates, and its stable UUID. Sources are `manual_upload`, `rapids_api`, `onet_api`, and `ai_conversion`.

Document provenance has two paths:

```text
StandardsImport or another parent
  -> Import STI tree (Uncategorized/Doc/Docx/DocxListing/Pdf)
       -> DataImport -> OccupationStandard       # spreadsheet/manual import
       -> OpenAIImport -> OccupationStandard     # AI PDF conversion
```

- `Import` is STI and belongs to a polymorphic parent. Source files ultimately resolve to an `Imports::Pdf` leaf; Active Storage owns the actual file.
- `DataImport` belongs optionally to an `Imports::Pdf`, an `OccupationStandard`, and a user. It is not the provenance link for an AI-created standard.
- `OpenAIImport` belongs to the source `Import`, stores raw/parsed responses and extraction errors, and optionally belongs to the generated standard.
- A PDF can own several `open_ai_imports`, one per extracted occupation. Each links to its own AI standard. Use `Import#ai_import_for(standard)` to select a comparison by occupation; the legacy singular `open_ai_import` alone does not describe the whole PDF.
- An AI-created standard can therefore have no `data_imports` and still have valid source provenance through `open_ai_import`.
- Use `OccupationStandard#source_imports`, `#source_documents`, and `#source_urls` when presenting provenance. Public visibility can be inherited from either the PDF import or its root; use `#public_document?`/`#public_source_document` rather than assuming a `DataImport` exists.
- Database foreign keys protect referenced rows, but optional associations allow incomplete historical records. Diagnose missing provenance rather than inventing links.

Be cautious with deletion or deduplication. Public/admin URLs contain occupation-standard UUIDs and may be referenced externally. Prefer updating a matched standard and replacing owned child data transactionally over deleting/recreating the standard. Before treating `rapids_code` as a database-unique key, inspect real duplicates and scope: it identifies the reference occupation, while multiple sponsor standards may legitimately share it.

## Ingestion pipelines

### RAPIDS reference occupations and O*NET

- `occupation:rapids_codes_scraper` runs `ScrapeRAPIDSCode`. It downloads the federal apprenticeship occupation workbook and updates `Occupation` reference records with RAPIDS code, O*NET relationship, and expected time/competency/hybrid hours.
- `occupation:onet_code_scraper` runs `ScrapeOnetCodes`. It refreshes current-version `Onet` records and calls `OnetWebService` for related data.
- Both rake tasks run only on Sunday unless `FORCE=true`. That guard does not schedule them; check the deployed scheduler separately before stating how often production invokes them.
- `Onet::CURRENT_VERSION` and mappings between releases matter. Do not flatten O*NET codes to SOC-only values inside the application model; reporting may deliberately remove the decimal suffix.

### RAPIDS occupation standards

- `rapids:import_data` enqueues `ImportDataFromRAPIDSJob` on Monday, or with `FORCE=true`. Again, an external scheduler must invoke the rake task.
- The job pages through RAPIDS work-process responses, maps each payload through `RAPIDS::OccupationStandard`, builds `RAPIDS::WorkProcess` children for a new record, fetches the source document when available, and links it through a completed `DataImport`.
- Current matching in `RAPIDS::OccupationStandard` uses title and organization. `ImportDataFromRAPIDSJob` assigns mutable attributes to existing records but only builds work processes and fetches/links documents for new records, allowing older children/provenance to coexist with refreshed attributes. Inspect this code carefully before refresh work; it is a plausible mismatch mechanism, not proof of any record's history. A holistic refresh should preserve the existing `OccupationStandard` UUID, update mutable attributes and owned children transactionally, retain provenance, and be idempotent.
- The PDF/source document is the best authority for what the approved standard says. RAPIDS is authoritative for the current API representation and may disagree with that document. Surface and audit meaningful conflicts—especially OJT type/hours—instead of silently choosing one source.

### Spreadsheet/manual imports

`ProcessDataImportJob` drives the legacy structured import path. It calls the detail, related-instruction, wage-schedule, and work-process import services, marks the standard in review, then reloads it and updates Elasticsearch. Changes here can affect child replacement, counters, provenance, and search indexing.

### Uploaded source documents and scrapers

State/bulletin scrapers create import trees and enqueue processing. `scraper:states` is Sunday-gated and queues the individual scraper jobs. `Imports::Doc`/`Docx` convert to PDF; `DocxListing` fans out; `Imports::Uncategorized` classifies a child. Keep import-tree parentage, `public_document`, metadata, status, and Active Storage attachments intact.

Word files can contain embedded Word, Excel, or PDF documents that LibreOffice renders only as icons. `ExtractEmbeddedDocuments` recovers payloads; `AppendEmbeddedDocumentsToPdf` converts and appends them. This needs LibreOffice and `pdfunite` from `poppler-utils`. Inspect the source and resulting PDF before calling a conversion complete. Repair an existing PDF attachment through `RepairEmbeddedImportPdf`; do not reprocess its Word parent casually, because that creates a new PDF import. The user's preference is direct replacement without retaining PDF backups. See `docs/embedded-document-repair.md`.

## AI PDF extraction

The active flow is:

```text
Imports::Pdf
  -> PdfReaderJob
  -> ConvertPdfImportWithAI
  -> PdfTextExtractor (pdftotext -layout, PDF::Reader fallback)
  -> ChatGptGenerateText + OpenAIPrompt.default
  -> parsed JSON and validation
  -> OpenAIImport
  -> OccupationStandard and child records only when validation succeeds
```

Current implementation details to re-check before experiments:

- `ChatGptGenerateText` defaults to `gpt-4o-mini`, temperature zero, through the chat API. Controlled comparisons can set `AI_CONVERSION_MODEL`, `AI_CONVERSION_REASONING_EFFORT`, and `AI_CONVERSION_JSON=true`; reasoning requests omit temperature unless effort is `none`. All models use a positive `AI_CONVERSION_REQUEST_TIMEOUT` (default 600 seconds). `PdfReaderJob` sets its native Sidekiq retry limit from nonnegative `AI_CONVERSION_MAX_RETRIES` (default 2, meaning at most three executions for a newly enqueued job). Existing queued/retry payloads retain their serialized retry settings; changing the class default does not rewrite them. Repeated API timeouts and retry backoff can look like a stalled final batch; inspect jobs/logs before changing concurrency. JSON enforcement prevents syntax errors, not extraction/attribution errors. Record the actual provider model, prompt/input hashes, usage, errors and retained UUIDs in ignored evaluation artifacts; defaults do not establish which model produced an older stored result.
- The editable/default prompt is stored in `OpenAIPrompt`, not only in source code.
- Changing `OpenAIPrompt::DEFAULT_PROMPT` alone does not update an existing database default. `open_ai_prompts:create_default` activates the code-defined prompt; check the current default and evaluate a candidate before replacing it.
- `ConvertPdfImportWithAI` accepts an `occupations` array, normalizes common response-key variants, resolves OA/SAA registration agencies, and persists separate processes/competencies/related instruction for each occupation. Inventory-only multi-occupation responses, missing title/OJT type, unresolved agency, duplicate sections, and incomplete document counts remain validation/review cases. Valid sibling occupations can still be saved.
- Received conversion responses store `OpenAIImport` records, including extraction/JSON errors. Upstream transport timeouts occur before persistence and currently escape to Sidekiq retries without storing that call's response/attempt; an absent attempt row does not prove no API request occurred. A standard is saved and linked only when its validation succeeds. Explicit `force` retries clear failed attempts and refresh safely matched AI standards in place, retaining UUIDs; manual/RAPIDS standards must not be overwritten. Normal calls reuse stored results. Job warnings and the admin import's `ai_conversion_errors` expose stored failures; inspect Sidekiq exceptions separately for transport failures.
- When building section/page windows, preserve physical PDF page numbers and validate against the PDF page count. `pdftotext` can end with a form feed; do not count the resulting trailing split fragment as another page or discard real blank pages.
- Unsuccessful section-routing/block-classification prototypes and their optional strict-schema client support were removed from the application. Their ignored evaluation artifacts are historical; the default whole-document model/prompt remains the production path.
- Layout loss during PDF-to-text conversion is a major potential error source. Diagnose extracted text, prompt/model output, normalization, and persistence separately.
- A genuinely separate occupation needs its own attributable schedule or occupational objective. Repeated titles, alternate titles, and stale template footers are not sufficient evidence. Preserve continuation rows and report unresolved boundaries. Flat competency rows must not be duplicated as invented child competencies.
- `MatchAIOccupation` selects the correct source result; `PersistAIOccupation` updates safely matched AI records and owned children. Appendix/program context matters when occupations share a code or title. Preserve ambiguous previous records for review rather than guessing or deleting their UUIDs. See `docs/multi-occupation-extraction.md`.
- A legacy printed occupation SYMBOL can disagree with the current reference catalog assignment for the same code. Check the source title and O*NET relationship before treating an exact code hit as proof of a correct reference link. Keep administrative MA#/program identifiers separate; repair baseline expectations independently from source-faithful extracted codes. A legacy AI record carrying an administrative code can trigger the refresh identity guard when a later response contains the printed occupation code. Review source identity and the preserved record before replaying a saved response, and resolve any conflicting catalog link separately.
- Reference-occupation resolution preserves the extracted RAPIDS code: `MatchReferenceOccupation` tries the exact catalog code, then the numeric base code for printed alphabetic suffixes, before the O*NET fallback. The catalog repeats many codes: case variants, alternate-title variants, `(NOF)` twins and "(... Only)" variants. The matcher drops restricted variants, prefers the best title match to the extracted title or existing title at 0.6 or better, and returns a candidate only when the remaining titles are equal after removing parentheses. Different occupations sharing a code stay unresolved. `occupation_standards:refresh_ai_references` (dry run by default) applies the matcher and the code-suffix approach rule to stored AI standards without AI calls, keeping UUIDs and raw responses. It runs inline in the rake process and queues no Sidekiq jobs. `open_ai_prompts:create_default` affects only later conversions; existing AI content changes only when its PDF is reconverted. A reference-link improvement does not establish that the source and RAPIDS baseline agree.
- `RAPIDSCodeEvidence` recovers a unique explicit RAPIDS/RAIS code or aligned legacy SYMBOL column only for a single-occupation source. Conversion rejects known WSATC/MA#/ATP/RA-number program identifiers, preserves valid extracted codes and raw responses, and records normalization evidence/warnings. Missing or rejected codes are filled only from unique source evidence, not inferred from titles or hours. Shared/ambiguous source labels remain unresolved.
- `OJTTypeEvidence` conservatively audits checked approach choices, explicit approach statements, and explicit mastery-based completion requirements. As weaker fallback evidence, approved by the user on 2026-12-11, a printed RAPIDS code ending CB or HY replaces a model answer of "time" when the document states no approach (`OJTTypeEvidence.from_code_suffix`). It never overrides stated evidence or fills a blank answer. On the December sample it gained 15 points and lost none. Conversion can reconcile an unambiguous single-occupation result from this evidence, retaining the raw response and recording `ojtTypeEvidence` plus a warning in the parsed response. Shared sources and conflicting evidence are excluded. Both text extractors can omit checkbox graphics; approximate years and required RI hours do not establish a time-based/hybrid OJL approach. `occupation_standards:ojt_audit[input.csv,tmp/ojt-audit.csv]` audits fixed CSV IDs with source quotes/pages and no AI calls or database changes. Distinguish baseline/PDF conflicts from AI errors; keep the score rubric unchanged. See `docs/ai_sample_set_report.md`.

Treat extraction improvement as an evaluation problem, not prompt guesswork:

1. Compare expected and generated values field-by-field on a fixed sample.
2. Classify failures (source text loss, selection, schema/normalization, hallucination, or persistence).
3. Change one layer at a time and retain it only if the aggregate result improves without unacceptable OA/SAA regressions.
4. Report exact-value and structural metrics, plus important semantic errors such as OJT hours/type and missing processes or competencies.
5. Use a representative OA and SAA holdout before calling a change general.

Do not replace the architecture solely because one model performs poorly. The highest-impact experiments are usually controlled model comparisons on the same extracted text and prompt, followed by better document/layout input if errors originate before the model.

### CSV benchmarks and sample refreshes

- A local `results.csv` may contain the current benchmark export. Treat it as input data, not a fixture to overwrite or commit. For comparisons, capture its exact standard UUIDs, source files/text, prompt/version, model, and scoring rules. Do not reselect the sample between experiments.
- `OccupationStandardSampleSetScoreReport` produces the eleven-point score CSV ending in `total_percentage`: seven one-point identity/context fields plus two points each for work-process/competency text and related-instruction text. Keep the rubric fixed while measuring extraction changes. Instruction text includes descriptions, so course titles without their printed topics earn only one of two points. High text similarity does not prove correct hours, counts, or hierarchy. The CSV also includes adjacent baseline/AI pairs for saved titles, O*NET and RAPIDS codes, competency and work-process counts, and summed work-process hours. Both sides use persisted records for these columns, with blank values for a missing record. Hours use each work process's maximum, minimum, or default hours in that order. The admin score CSV streams rows in batches without request query caching. AI counts and hours are aggregated in SQL for the selected comparisons per batch. Content scoring still reads the parsed AI response.
- RAPIDS score comparison accepts equal numeric values with optional trailing alphabetic suffixes, ignoring leading zeros and letter case; exact legacy nonnumeric codes still match. Nonletter suffixes do not qualify. This changes report scoring only, preserving stored codes and occupation pairing.
- The score gives no credit for missing baseline codes/reference links, including both sides absent. Quantify those unavailable points and source-supported code disagreements before treating all losses as extraction errors. Version adjudicated ground truth separately; do not silently alter the rubric. Single-linked report scope reflects baseline associations, not verified PDF occupation count. Compare current extracted text, raw response, and persisted children to locate content loss; matching row counts can conceal omitted curriculum topics.
- `ApplyReviewedAIRepairs` provides field-scoped, source-reviewed AI corrections for registration agency, related instruction, and work schedules with nested competencies, with preview rollback, source/baseline/field drift guards and idempotent apply. It resolves the existing AI identity through the source, retains raw responses/UUIDs, and synchronizes native fields with parsed data. Apply after the intended conversions; a code deployment does not transfer local repairs. A forced reconversion replaces repaired fields, so reapplying needs refreshed AI-field fingerprints, after which that guard no longer confirms the replaced state. Repairs fix individual sample records and do not show pipeline accuracy: report the score with and without them. See `docs/reviewed_ai_repairs.md`.
- The score cannot see structure. Token overlap gives full credit when a model folds a whole course list into one item, or turns a flat task table into a heading with child competencies. When evaluating a prompt or model, also compare work-process, competency and course row counts and hours with the baseline, and reject changes that buy score with structure. With `gpt-4o-mini`, run-to-run variation can match the size of a prompt wording change. Measure on a fixed set and confirm on a fresh holdout.
- The default prompt asks for course topics and outlines in each related-instruction `description`. Giving `gpt-4o-mini` a separate topics array made it collapse course lists into one item. `gpt-5.4-mini` read course lists better but lost work processes and left OJT type blank on the holdout.
- `OccupationStandardSampleSetReport` is the detailed structural report: processes, competencies, hours, instruction, and mismatch categories. Use it alongside the total percentage and direct PDF review.
- Zero-only RAPIDS placeholders (including alphabetic suffixes) are ineligible for reviewed sample selection even if a manifest fingerprint matches. Eligibility checks do not retroactively clear existing `sample_set` flags. Audit the current cohort and use a reviewed replacement plan to remove legacy placeholders while preserving sample size. Blank codes on otherwise verified state standards remain eligible; inspect printed source labels for placeholders during review.
- Attachment presence does not verify baseline/PDF agreement. Sample selection now requires `SAMPLE_SOURCE_REVIEWS=tmp/source-reviews.json`: `OccupationStandardSourceReviews` admits only verified baseline reviews with unchanged fingerprints of attributes, agency, child rows and source attachments. Previously converted source PDFs may be reused. Evidence quality must be established by the audit; hashes only detect changed inputs. An insufficient verified pool aborts an applied selection before changing membership. `occupation_standards:replace_sample_members[plan.json,reviews.json]` defaults to dry run, validates exact original/final membership and all final reviews, and transactionally changes only membership without deleting standards or comparisons. See `docs/sample_source_reviews.md`; keep record-level manifests/exports in ignored `tmp/`.
- Keep confirmed baseline/source conflicts separate from incomplete or unverified baselines. OCR/render source pages before treating text absence as missing content. Title scoring retains unique-token Jaccard overlap at 0.8 and also credits identical title words after removing a trailing parenthesized RAPIDS version label followed by an approach label. This report-only rule preserves other parenthetical qualifiers and does not affect pairing, stored titles, RAPIDS points, or OJT points. A failed title point alone does not prove a wrong PDF. Unique-token text scores also hide repeated rows, so audit counts, hierarchy and hours independently. A replaced cohort is a new benchmark version, and newly missing AI comparisons are pending rather than measured failures.
- `FORCE=true DRY_RUN=true bundle exec rails occupation_standards:enqueue_sample_ai_conversions` previews refreshes, including previously converted PDFs. Remove `DRY_RUN=true` only for an intended run. `COUNT` limits source PDFs, not occupation-standard rows; one PDF can produce several standards. Omitting `COUNT` covers all selected source PDFs; `COUNT=0` explicitly disables a positive limit inherited from the environment. `BASELINE_ONLY=true` deliberately narrows the scope and is not a full-sample evaluation. For an explicit full refresh, set `COUNT=0 BASELINE_ONLY=false`; enqueueing finishes before Sidekiq completes the conversions.
- Export scores with `bundle exec rails 'occupation_standards:sample_set_score_report[tmp/sample-scores.csv]'`; export detailed metrics with `bundle exec rails 'occupation_standards:sample_set_report[tmp/sample-structure.csv]'`. Check the exported UUID set against the fixed benchmark. The tasks use current `sample_set` membership, which can differ from an older CSV.
- Use explicit forced refreshes to preserve matched AI standard UUIDs. `occupation_standards:reset_sample_ai_conversions` deletes records and is not the routine prompt-evaluation workflow.
- Distinguish missing conversions, wrong occupation pairing, reference-link failures, formatting differences, missing baseline fields, and genuine PDF/RAPIDS conflicts. Preserve printed RAPIDS suffixes and legacy occupation `SYMBOL` codes; do not mistake state program numbers, `MA#`, or `WSATC` identifiers for occupation codes. Do not copy expected baseline values into extraction solely to improve the score.
- Keep benchmark exports, evaluation scripts, inputs, responses, and dated results under ignored `tmp/`. Put a short dated summary and artifact paths in the local session handoff, not evolving score tables or private record IDs in this guide.

## Search, background work, and operations

- Elasticsearch backs occupation and occupation-standard search; the documented development version is 8.10.3. Feature flags select some Elasticsearch versus SQL paths. Keep index mappings, eager loading, and fallback behavior in mind.
- A raw PostgreSQL restore does not synchronize Elasticsearch. `bin/pull_production_database` now invokes the development-only `development:reindex` task after a successful restore: it restores synonyms, force-rebuilds both search indexes, and checks bulk errors/counts. Elasticsearch must already be running. If indexing fails, the database remains restored; retry the task using the printed connection settings instead of pulling again. See `docs/development-elasticsearch.md`. Missing search documents can cause an `after_commit` indexing error after conversion data has already persisted. Inspect stored results and restore the local index before repeating paid AI calls; saved responses can be replayed for persistence verification.
- Occupation-standard pages can be query-heavy. Avoid per-row calls to `open_ai_import`, imports, work processes, competencies, registration agency/state, or organization without appropriate preloading. Bullet is enabled in tests to catch these regressions.
- Preloading a singular association does not populate its plural association's cache. When import rendering reads `open_ai_imports`, update parent collection scopes too: `Admin::StandardsImportsController` renders nested imports after edits/uploads and must preload `imports: :open_ai_imports`, independently of `Admin::ImportsController`.
- `Import` defines a placeholder `data_imports` association scoped to `none`; `Imports::Pdf` overrides it. Joining `OpenAIImport.joins(import: :data_imports)` uses the base reflection and adds `1=0`, even when actual rows are PDFs. Use a `DataImport` subquery or an explicit `Imports::Pdf` scope for source-baseline joins/counts.
- Sidekiq runs Active Job work. The general `worker` consumes `default` with three threads. `PdfReaderJob` uses `ai_conversion`, consumed by a separate `aiworker` process through `ruby bin/ai-worker`. `AI_CONVERSION_CONCURRENCY` defaults to 10 and the launcher sets its process-local `RAILS_MAX_THREADS` to match the database pool. Both deployment workflows and container release validation include the AI worker image. Enable its dyno after deployment; publishing an image alone does not scale it up. Already serialized jobs retain their old queue. See `docs/ai-workers.md` for rollout, backlog, and capacity guidance.
- A reviewed sample correction has a separate replacement-only rollout: `bin/build-sample-source-rollout.rb` produces an ignored, single-line stdin payload; `bin/sample-source-rollout.rb` supports explicit membership preview/apply and conversion preview/enqueue/status actions. Each invocation revalidates the cohort/reviews. Enqueue targets only newly added baselines without report-selected comparisons, deduplicates PDFs, skips queued/running/retry/scheduled work, and uses a Redis lock/per-plan PDF ledger to avoid repeated enqueues. Model/prompt settings can be pinned in the payload. A recorded enqueue is not proof of extraction success; pending validation/pairing errors still require review. See `docs/sample_source_production_rollout.md`. Heroku one-off files are ephemeral; stream private payloads on stdin and capture exports locally. Config changes may still be in release phase when the CLI returns; verify live Sidekiq concurrency rather than relying on an old one-off's environment. Sources with already-valid AI siblings are excluded from automatic force enqueue and reported for review; a force conversion can otherwise rewrite those siblings. Sidekiq 8 work payloads are decoded through `work.job.item`, not assumed to be hashes.
- For targeted production operations without a deploy, stream a script on stdin with `heroku run --no-tty --exit-code -a APP 'bundle exec rails runner -' < script.rb`, embedding private record lists at build time under ignored `tmp/`. Give it preview, apply and status actions. One-off stdout mixes in application and New Relic log lines; strip them before parsing an exported CSV.
- Redis configuration should use `REDIS_URL` directly. Do not reintroduce indirection through `REDIS_PROVIDER` without a demonstrated need.
- Image processing requires the `ruby-vips` gem and the system `libvips` library. Both CI and the runtime image need the native package.
- New Relic, router logs, and error reporting are diagnostic evidence. For Heroku H12/H14 or memory incidents, correlate slow transactions, SQL/query counts, GC, dyno memory, external calls, and queue load before tuning concurrency.

Deployment-specific names, credentials, IDs, and private operational notes do not belong here. Put local-only context in `tmp/codex-context.md`; `tmp/`, `codex_resume.sh` and `ai_resume.sh` are gitignored.

## Session continuity

- During every substantive work session, maintain this guide with critical durable behavior, commands, decisions, and pitfalls discovered in current code. Consolidate existing guidance and remove superseded facts rather than appending a session transcript. Do not manufacture updates when nothing durable changed.
- Before handing work back, refresh `tmp/codex-handoff.md` with a date, completed work, validation and its scope, local versus deployed state, remaining work, and paths to important artifacts. Keep machine-specific/private operational facts in the small `tmp/codex-context.md`. Neither file may contain credentials, signed storage URLs, dumps, or personal data.
- `ai_resume.sh codex|claude [task]` starts either tool at the repository root with the local operational context and the newest handoff sections. Put the latest section first in the handoff, because older ones are left in the file rather than inlined. `AI_RESUME_PRINT=1` prints the prompt without starting a session. `codex_resume.sh` is the older Codex-only launcher and inlines the whole handoff. Claude Code reads `CLAUDE.md`, which imports this guide; keep shared knowledge here and only Claude-specific instructions there.
- At a fresh start, read `tmp/codex-context.md` and `tmp/codex-handoff.md` when present and not already supplied by the launcher, then inspect `git status` and current implementation. Treat dated counts, prompt activation, database synchronization, deployment state, and test results as historical evidence to verify when relevant, not permanent facts or authorization for remote actions.

Shared application hosts:

- Local public: `http://example.localhost:3000`
- Local admin: `http://admin.example.localhost:3000`
- Production public: `https://apprenticeshipstandards.org`
- Production admin: `https://admin.apprenticeshipstandards.org`

## Working in this repository

- Preserve unrelated local changes. Inspect `git status` before editing.
- Prefer focused fixes backed by a regression spec. Run the narrow spec first, then the relevant group or full suite when requested.
- The local PostgreSQL role commonly needs `POSTGRES_USER=ck`, for example: `POSTGRES_USER=ck bundle exec rspec path/to/spec.rb`.
- Elasticsearch should be running for search/system specs. Do not assume a container is required if the host service is available.
- Run relevant specs and lint touched files during development. Before creating any PR, run both CI lint commands, `bundle exec standardrb` and `bundle exec erb_lint --lint-all`.
- GitHub Actions jobs using the pinned `ruby/setup-ruby` use `ubuntu-24.04`. That action pin rejects Ubuntu 26.04 runners before lint, tests, or Heroku release steps start.
- CI runs `after_party:generate_synonym_set` before RSpec, leaving a persisted UX synonym. Specs that need an exact or empty synonym table must isolate their rows inside the example transaction rather than assume an empty database.
- Use Rails models/services and transactions for data repair. Default to a dry run, print counts and reasons, make targeting explicit, and make production tasks idempotent.
- Never commit exports, production data, credentials, signed object-storage URLs, app names the user considers sensitive, or files under `tmp/`.
- For factual questions about existing behavior, inspect and explain first; do not change code unless asked.

## Where to look first

- Domain model: `app/models/occupation_standard.rb`, `occupation.rb`, `onet.rb`, `registration_agency.rb`
- Import provenance: `app/models/import.rb`, `app/models/imports/`, `data_import.rb`, `open_ai_import.rb`
- RAPIDS: `app/jobs/import_data_from_rapids_job.rb`, `app/models/rapids/`, `app/services/rapids/`, `lib/tasks/rapids.rake`
- Reference catalogs: `app/services/scrape_rapids_code.rb`, `scrape_onet_codes.rb`, `onet_web_service.rb`, `lib/tasks/occupation.rake`
- AI extraction: `app/jobs/pdf_reader_job.rb`, `app/services/convert_pdf_import_with_ai.rb`, `match_ai_occupation.rb`, `persist_ai_occupation.rb`, `pdf_text_extractor.rb`, `chat_gpt_generate_text.rb`
- Benchmarks: `app/services/occupation_standard_sample_set_score_report.rb`, `occupation_standard_sample_set_report.rb`, `lib/tasks/occupation_standard_sample.rake`; full refresh runbook: `docs/ai_sample_set_report.md`; extraction architecture: `docs/multi-occupation-extraction.md`
- Structured import: `app/jobs/process_data_import_job.rb`, `app/services/import_occupation_standard_*`
- Schema truth: `db/schema.rb`; deployment history and repairs: `db/migrate/` and `lib/tasks/deployment/`
- Search: `app/models/concerns/elasticsearchable.rb`, query objects, and occupation-standard controllers/views
