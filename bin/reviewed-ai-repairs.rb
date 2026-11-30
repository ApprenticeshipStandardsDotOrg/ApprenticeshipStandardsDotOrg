# Rails runner entry point. Send one private JSON line on stdin; never put source
# records or credentials in a committed file or command-line argument.
require "json"
action = ENV.fetch("AI_REPAIR_ACTION", "preview")
abort "Unknown AI_REPAIR_ACTION" unless %w[inspect preview apply].include?(action)
payload = JSON.parse($stdin.gets || raise("Missing newline-terminated repair payload"))
if action == "inspect"
  rows = payload.fetch("repairs").map do |repair|
    baseline = OccupationStandard.find(repair.fetch("baseline_id"))
    pdf = baseline.source_imports.grep(Imports::Pdf).find { |item| item.id == repair.fetch("pdf_id") }
    attempt = pdf&.ai_import_for(baseline)
    row = {baseline_id: baseline.id, source_matches: pdf && pdf.file.blob&.checksum == repair["blob_checksum"],
           baseline_review_matches: OccupationStandardSourceReviews.fingerprint(baseline) == repair["baseline_fingerprint"],
           ai_id: attempt&.occupation_standard_id, valid_comparison: !!attempt&.occupation_standard}
    if attempt&.occupation_standard
      row[:field_state] = ApplyReviewedAIRepairs.state(attempt, repair.fetch("kind"))
      row[:current_fingerprint] = ApplyReviewedAIRepairs.fingerprint(attempt, repair.fetch("kind"))
      row[:matches_reviewed_before] = row[:current_fingerprint] == repair["expected_fingerprint"]
    end
    row
  end
  puts JSON.pretty_generate(read_only: true, repairs: rows)
else
  result = ApplyReviewedAIRepairs.new(payload: payload, dry_run: action != "apply").call
  puts JSON.pretty_generate(result)
end
