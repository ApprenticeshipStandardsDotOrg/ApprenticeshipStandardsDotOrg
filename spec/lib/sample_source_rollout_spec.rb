require "rails_helper"
require "sidekiq/api"

RSpec.describe "Sample source rollout runner" do
  let!(:original) { create(:occupation_standard, sample_set: true) }
  let!(:replacement) { create(:occupation_standard, :with_work_processes, :with_data_import) }
  let!(:prompt) { create(:open_ai_prompt, default: true) }
  let(:action) { "preview" }
  let(:payload) do
    {version: 1, plan: {expected_ids: [original.id], final_ids: [replacement.id]},
     source_reviews: {version: 1, reviews: [{id: replacement.id, status: "verified", reason: "Reviewed source",
                                             fingerprint: OccupationStandardSourceReviews.fingerprint(replacement), evidence: [{page: 1, quote: "Mechanic"}]}]}}
  end
  let(:marked) { Set.new }

  before do
    allow($stdin).to receive(:gets) { JSON.generate(payload) + "\n" }
    allow(ENV).to receive(:fetch).and_call_original
    allow(ENV).to receive(:fetch).with("SAMPLE_REVIEW_ACTION", "preview").and_return(action)
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with("CHATGPT_API_KEY").and_return("test")
    allow(Sidekiq::Queue).to receive(:all).and_return([])
    [Sidekiq::WorkSet, Sidekiq::RetrySet, Sidekiq::ScheduledSet].each { |type| allow(type).to receive(:new).and_return([]) }
    allow(Sidekiq::ProcessSet).to receive(:new).and_return([{"queues" => ["ai_conversion"], "busy" => 0, "concurrency" => 3}])
    redis = double("rollout Redis")
    allow(redis).to receive(:call) do |command, *args|
      case command
      when "SMEMBERS" then marked.to_a
      when "SET" then "OK"
      when "SADD" then marked.add(args.last)
      when "EVAL" then 1
      end
    end
    allow(Sidekiq).to receive(:redis).and_yield(redis)
  end

  def run_rollout
    load Rails.root.join("bin/sample-source-rollout.rb"), true
  end

  def use_final_membership
    original.update!(sample_set: false)
    replacement.update!(sample_set: true)
  end

  it "previews membership changes without applying them" do
    expect { run_rollout }.to output(/"dry_run": true/).to_stdout
    expect(original.reload.sample_set).to be true
    expect(replacement.reload.sample_set).to be false
  end

  context "when explicitly applying" do
    let(:action) { "apply" }

    it "uses the validated replacement service" do
      expect { run_rollout }.to output(/"dry_run": false/).to_stdout
      expect(original.reload.sample_set).to be false
      expect(replacement.reload.sample_set).to be true
    end
  end

  context "when previewing conversions" do
    let(:action) { "enqueue_preview" }

    it "reports a missing comparison without enqueueing it or treating empty error strings as arrays" do
      use_final_membership
      expect(PdfReaderJob).not_to receive(:perform_later)

      expect { run_rollout }.to output(/"replacements_pending": 1/).to_stdout
    end
  end

  context "when enqueueing conversions" do
    let(:action) { "enqueue" }

    it "enqueues only the replacement source once across repeated invocations" do
      use_final_membership
      job = instance_double(PdfReaderJob, successfully_enqueued?: true, job_id: "reviewed-job")
      expect(PdfReaderJob).to receive(:perform_later).once.with(import_id: replacement.data_imports.first.import_id, open_ai_prompt: prompt, force: false).and_return(job)

      expect { run_rollout }.to output(/"job_id": "reviewed-job"/).to_stdout
      expect { run_rollout }.to output(/"enqueued": \[\]/).to_stdout
    end

    it "skips a source already running using Sidekiq's decoded work record" do
      use_final_membership
      item = {"args" => [{"job_class" => "PdfReaderJob", "arguments" => [{"import_id" => replacement.data_imports.first.import_id}]}]}
      work = double("active work", job: double("job record", item: item))
      allow(Sidekiq::WorkSet).to receive(:new).and_return([["process", "thread", work]])
      expect(PdfReaderJob).not_to receive(:perform_later)

      expect { run_rollout }.to output(/"queued_running_or_retrying": 1/).to_stdout
    end

    it "holds missing comparisons on sources with valid siblings for review" do
      use_final_membership
      2.times do |index|
        standard = create(:occupation_standard, source: :ai_conversion, title: "Unrelated occupation #{index}", rapids_code: "999#{index}")
        create(:open_ai_import, import: replacement.data_imports.first.import, occupation_standard: standard, extraction_errors: [])
      end
      expect(PdfReaderJob).not_to receive(:perform_later)

      expect { run_rollout }.to output(/"review_required_pdf_ids": \[\s*"#{replacement.data_imports.first.import_id}"/).to_stdout
    end

    it "refuses source content changed since review" do
      use_final_membership
      payload
      replacement.work_processes.first.update!(title: "Different source schedule")
      expect(PdfReaderJob).not_to receive(:perform_later)

      expect { run_rollout }.to raise_error(/Stale\/missing source reviews/)
    end

    it "refuses an unapproved model or prompt change" do
      use_final_membership
      payload[:conversion_settings] = {model: "unapproved"}
      expect(PdfReaderJob).not_to receive(:perform_later)

      expect { run_rollout }.to raise_error(/Model\/prompt differ/)
    end
  end
end
