# Applying source-reviewed AI corrections

`ApplyReviewedAIRepairs` applies deliberately reviewed fields to an existing,
valid source-matched AI standard. It preserves its UUID, raw provider response,
and fields outside the reviewed correction. It never changes baseline expectations, selects
a sample, calls a provider or bypasses failed extraction validation.

Private JSON payloads belong under ignored `tmp/`. Version1 has a `repairs` array.
Each repair specifies `baseline_id`, `pdf_id`, `blob_checksum`,
`baseline_fingerprint`, `expected_fingerprint`, `kind`, `desired`, and nonempty
`evidence` entries containing a physical `page` number and source `quote`.
Baseline fingerprints use `OccupationStandardSourceReviews.fingerprint`;
field fingerprints use `ApplyReviewedAIRepairs.fingerprint(attempt, kind)`.
Fingerprints are guards against drift, not semantic proof of evidence.

Supported kinds:

- `registration_agency`: desired `state` and `agency_type`, checked against
  `RegistrationAgency.registration_agency_for_state`.
- `related_instructions`: desired ordered `rows` (`title`, `description`, `code`,
  `hours`), a verified `total_hours`, and optional separate `requirements` strings.
  This bounded operation requires explicit nonnegative integer hours per row and
  a sum matching the reviewed source total. It does not handle unknown/ranged
  hours. The parsed response and native child records are updated together.
- `work_processes`: desired ordered `rows` with `title`, optional `description`,
  optional nonnegative `default_hours`, `minimum_hours` and `maximum_hours`,
  and an ordered `competencies` array of titles. Use an empty competencies array
  for flat rows. Omit hours absent from the source. The parsed schedule and native
  work processes and competencies are replaced together.

All repairs are atomic. Preview defaults to rollback, including when called in
another transaction. An already-matching desired state is a no-op. Otherwise a
changed target field, source, baseline review or invalid/missing AI comparison
aborts the batch. Normalized evidence records the original response hash;
original provider output remains intact. Subsequent forced conversions can
replace corrected data, so apply reviewed repairs after the intended conversions
and review them again after any later refresh.

```sh
# Inspect actual source/AI identities and the current field state without writes.
AI_REPAIR_ACTION=inspect bundle exec rails runner bin/reviewed-ai-repairs.rb \
  < tmp/reviewed-ai-repairs.json

# Validate and execute in a transaction that is rolled back.
AI_REPAIR_ACTION=preview bundle exec rails runner bin/reviewed-ai-repairs.rb \
  < tmp/reviewed-ai-repairs.json

# Apply an intended, reviewed payload in the current environment.
AI_REPAIR_ACTION=apply bundle exec rails runner bin/reviewed-ai-repairs.rb \
  < tmp/reviewed-ai-repairs.json
```

For production, deploy the code first and stream the private payload to the same
runner through a non-TTY one-off. Local AI IDs are not assumed to exist remotely;
the runner selects the comparison by baseline and source. If it is missing,
complete/review that source conversion first. If target fields differ, inspect the
fresh values and source evidence before preparing a newly reviewed fingerprint.
Do not automatically rewrite fingerprints merely to make apply succeed.

```sh
heroku run --no-tty --exit-code --size standard-2x --app "$PRODUCTION_APP" \
  'AI_REPAIR_ACTION=inspect bundle exec rails runner bin/reviewed-ai-repairs.rb' \
  < tmp/reviewed-ai-repairs.json
```

Use `preview`, then `apply`, only when the inspection supports the intended
correction. Capture before/after score and structural exports on the same fixed
cohort. Check unrelated fields/rows and retain the payload/audit privately.
A code deployment alone does not transfer local data corrections.
