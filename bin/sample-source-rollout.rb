# Run through Rails runner. The private payload arrives on stdin, never in argv
# or a committed file. Each invocation validates the production snapshot anew.
require "json"
require "digest"
require "tempfile"
require "sidekiq/api"

action = ENV.fetch("SAMPLE_REVIEW_ACTION", "preview")
abort "Unknown SAMPLE_REVIEW_ACTION" unless %w[preview apply enqueue_preview enqueue status].include?(action)
payload = JSON.parse($stdin.gets || raise("Missing newline-terminated rollout payload"))
raise "Unsupported payload version" unless payload["version"] == 1
plan = payload.fetch("plan")
final = plan.fetch("final_ids")
replacement_ids = final - plan.fetch("expected_ids")
plan_hash = Digest::SHA256.hexdigest(JSON.generate(plan))

Tempfile.create(["sample-source-reviews", ".json"]) do |file|
  file.write(JSON.generate(payload.fetch("source_reviews")))
  file.flush
  if %w[preview apply].include?(action)
    stale = final - OccupationStandardSourceReviews.new(file.path).verified_ids
    raise "Stale/missing source reviews: #{stale.join(",")}" if stale.any?
    result = ReplaceOccupationStandardSampleMembers.new(plan: plan, source_reviews: file.path, dry_run: action == "preview").call
    puts JSON.pretty_generate(result.except(:removed, :added).merge(removed_count: result[:removed].size, added_count: result[:added].size, plan_sha256: plan_hash))
    next
  end

  raise "Current membership differs from reviewed final set" unless OccupationStandard.where(sample_set: true).ids.sort == final.sort
  verified = OccupationStandardSourceReviews.new(file.path).verified_ids
  stale = final - verified
  raise "Stale/missing source reviews: #{stale.join(",")}" if stale.any?
  scope = OccupationStandard.where(id: replacement_ids)
  report = OccupationStandardSampleSetScoreReport.new(scope, filters: {})
  pending = report.send(:scope).select { |standard| report.send(:open_ai_import_for, standard)&.occupation_standard.nil? }
  pdfs = pending.map do |standard|
    sources = standard.source_imports.grep(Imports::Pdf)
    raise "Ambiguous replacement source for #{standard.id}" unless sources.one?
    sources.first
  end.uniq(&:id)

  pdf_argument = lambda do |item|
    data = item["args"]&.first
    if data.is_a?(Hash) && data["job_class"] == "PdfReaderJob"
      data.fetch("arguments").first["import_id"]
    end
  end
  in_flight = Sidekiq::Queue.all.flat_map { |queue| queue.map { |job| pdf_argument.call(job.item) } }
  in_flight += Sidekiq::WorkSet.new.map { |_process, _thread, work| pdf_argument.call(work.job.item) }
  in_flight += Sidekiq::RetrySet.new.map { |job| pdf_argument.call(job.item) }
  in_flight += Sidekiq::ScheduledSet.new.map { |job| pdf_argument.call(job.item) }
  # A force conversion refreshes every matched occupation in a PDF. Do not
  # rewrite valid siblings just to fill one missing comparison automatically.
  review_required = pdfs.select do |pdf|
    pdf.open_ai_imports.any? { |attempt| attempt.occupation_standard_id.present? && attempt.extraction_errors.empty? }
  end
  marker_key = "sample-source-rollout:#{Rails.env}:#{plan_hash}:enqueued"
  previous = Sidekiq.redis { |redis| redis.call("SMEMBERS", marker_key) }
  todo = pdfs.reject { |pdf| in_flight.include?(pdf.id) || previous.include?(pdf.id) || review_required.include?(pdf) }
  processes = Sidekiq::ProcessSet.new.map { |process| {queues: process["queues"], busy: process["busy"], concurrency: process["concurrency"]} }
  prompt = OpenAIPrompt.default
  settings = {model: ENV.fetch("AI_CONVERSION_MODEL", "gpt-4o-mini"), reasoning_effort: ENV["AI_CONVERSION_REASONING_EFFORT"],
              json_mode: ENV["AI_CONVERSION_JSON"] == "true", prompt_sha256: Digest::SHA256.hexdigest(prompt.prompt)}
  result = {
    action: action, captured_at: Time.current.iso8601, plan_sha256: plan_hash, sample_count: final.size,
    replacement_count: replacement_ids.size, replacements_available: replacement_ids.size - pending.size,
    replacements_pending: pending.size, pending_pdf_count: pdfs.size,
    queued_running_or_retrying: pdfs.count { |pdf| in_flight.include?(pdf.id) },
    previously_enqueued_for_plan: pdfs.count { |pdf| previous.include?(pdf.id) },
    review_required_pdf_ids: review_required.map(&:id),
    enqueue_candidates: todo.map { |pdf| {pdf_id: pdf.id, force: pdf.open_ai_imports.any?} },
    source_errors: pdfs.filter_map { |pdf| {pdf_id: pdf.id, errors: pdf.ai_conversion_errors} if pdf.ai_conversion_errors.present? },
    processes: processes, settings: settings, expected_settings: payload["conversion_settings"],
    conversion_settings_match: !payload["conversion_settings"] || settings.stringify_keys == payload["conversion_settings"],
    prompt_id: prompt.id, prompt_matches_code: prompt.prompt == OpenAIPrompt::DEFAULT_PROMPT,
    transport_policy: {request_timeout: Integer(ENV.fetch("AI_CONVERSION_REQUEST_TIMEOUT", "600")), max_retries: PdfReaderJob.get_sidekiq_options.fetch("retry")}
  }

  if action == "enqueue"
    raise "Model/prompt differ from reviewed conversion settings" unless result[:conversion_settings_match]
    raise "No ai_conversion worker is consuming jobs" unless processes.any? { |process| process[:queues].include?("ai_conversion") }
    raise "CHATGPT_API_KEY is not configured" if ENV["CHATGPT_API_KEY"].blank?
    lock_key = "#{marker_key}:lock"
    token = SecureRandom.uuid
    acquired = Sidekiq.redis { |redis| redis.call("SET", lock_key, token, "NX", "EX", "600") }
    raise "Another enqueue operation is in progress" unless acquired
    begin
      # Reread after locking so concurrent invocations cannot enqueue the same PDF.
      previous = Sidekiq.redis { |redis| redis.call("SMEMBERS", marker_key) }
      jobs = todo.reject { |pdf| previous.include?(pdf.id) }.map do |pdf|
        force = pdf.open_ai_imports.any?
        job = PdfReaderJob.perform_later(import_id: pdf.id, open_ai_prompt: prompt, force: force)
        raise "Enqueue failed for #{pdf.id}" unless job.successfully_enqueued?
        Sidekiq.redis { |redis| redis.call("SADD", marker_key, pdf.id) }
        {pdf_id: pdf.id, job_id: job.job_id, force: force}
      end
      result[:enqueued] = jobs
    ensure
      Sidekiq.redis { |redis| redis.call("EVAL", "if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) else return 0 end", 1, lock_key, token) }
    end
  end
  puts JSON.pretty_generate(result)
end
