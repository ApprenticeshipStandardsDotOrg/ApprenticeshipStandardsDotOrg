require "rails_helper"

RSpec.describe ApplyReviewedAIRepairs do
  let!(:baseline) { create(:occupation_standard, :with_work_processes, :with_data_import, title: "Mechanic", rapids_code: "0308") }
  let(:pdf) { baseline.data_imports.first.import }
  let!(:national) { create(:registration_agency, :for_national_program, agency_type: :oa) }
  let!(:ai) { create(:occupation_standard, source: :ai_conversion, title: baseline.title, rapids_code: baseline.rapids_code, registration_agency: national) }
  let!(:attempt) { create(:open_ai_import, import: pdf, occupation_standard: ai, response: '{"provider":"original"}', parsed_response: {"registrationAgencyType" => "oa", "registrationState" => nil, "state" => nil}) }
  let!(:washington) { create(:state, abbreviation: "WA") }
  let!(:state_agency) { create(:registration_agency, state: washington, agency_type: :saa) }
  let(:kind) { "registration_agency" }
  let(:desired) { {"state" => "WA", "agency_type" => "saa"} }
  let(:repair) do
    {"kind" => kind, "baseline_id" => baseline.id, "pdf_id" => pdf.id, "blob_checksum" => pdf.file.blob.checksum,
     "baseline_fingerprint" => OccupationStandardSourceReviews.fingerprint(baseline),
     "expected_fingerprint" => described_class.fingerprint(attempt, kind), "desired" => desired,
     "evidence" => [{"page" => 1, "quote" => "Approved by Washington State Apprenticeship and Training Council"}]}
  end
  let(:payload) { {"version" => 1, "repairs" => [repair]} }

  it "previews with rollback even inside another transaction" do
    raw = attempt.response
    result = described_class.new(payload: payload).call

    expect(result[:dry_run]).to be true
    expect(ai.reload.registration_agency).to eq national
    expect(attempt.reload.response).to eq raw
    expect(attempt.parsed_response).not_to have_key "reviewedCorrections"
  end

  context "with a reviewed work-process schedule" do
    let(:kind) { "work_processes" }
    let(:desired) { {"rows" => [{"title" => "Pumps", "minimum_hours" => 20, "maximum_hours" => 30, "competencies" => ["Inspect seals", "Replace bearings"]}]} }

    it "previews, applies and reapplies a schedule without changing other fields" do
      old_process = create(:work_process, occupation_standard: ai, title: "Existing work")
      instruction = create(:related_instruction, occupation_standard: ai, title: "Safety")
      reviewed = payload.deep_dup
      raw = attempt.response

      described_class.new(payload: reviewed).call
      expect(ai.reload.work_processes.ids).to eq [old_process.id]
      expect(attempt.reload.parsed_response).not_to have_key "workProcesses"

      described_class.new(payload: reviewed, dry_run: false).call
      process = ai.reload.work_processes.sole
      expect(process).to have_attributes(title: "Pumps", minimum_hours: 20, maximum_hours: 30)
      expect(process.competencies.pluck(:title)).to eq ["Inspect seals", "Replace bearings"]
      expect(ai.related_instructions.ids).to eq [instruction.id]
      expect(attempt.reload.response).to eq raw
      expect(attempt.occupation_standard_id).to eq ai.id
      expect(attempt.parsed_response["workProcesses"]).to eq [
        {"title" => "Pumps", "minimumHours" => 20, "maximumHours" => 30, "competencies" => [{"title" => "Inspect seals"}, {"title" => "Replace bearings"}]}
      ]
      expect(described_class.new(payload: reviewed, dry_run: false).call[:repairs].first[:already_applied]).to be true
    end

    it "rejects reversed hour ranges" do
      reviewed = payload.deep_dup
      reviewed["repairs"].first["desired"]["rows"].first["maximum_hours"] = 19
      expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /Invalid reviewed work-process rows/)
    end
  end

  it "applies one field, retains identity/raw response, and is idempotent" do
    reviewed = payload.deep_dup
    raw = attempt.response
    described_class.new(payload: reviewed, dry_run: false).call

    expect(ai.reload.registration_agency).to eq state_agency
    expect(attempt.reload.response).to eq raw
    expect(attempt.occupation_standard_id).to eq ai.id
    expect(attempt.parsed_response["state"]).to eq "WA"
    expect(described_class.new(payload: reviewed, dry_run: false).call[:repairs].first[:already_applied]).to be true
  end

  it "refuses changed source attachments and changed target fields" do
    reviewed = payload.deep_dup
    reviewed["repairs"].first["blob_checksum"] = "changed"
    expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /attachment changed/)
    reviewed = payload.deep_dup
    attempt.update!(parsed_response: {"state" => "OR"})
    expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /AI repair field changed/)
    expect(ai.reload.registration_agency).to eq national
  end

  it "refuses a source review whose baseline changed" do
    reviewed = payload.deep_dup
    baseline.work_processes.first.update!(title: "Changed baseline")

    expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /review changed/)
  end

  it "refuses invalid AI comparisons rather than bypassing validation" do
    reviewed = payload.deep_dup
    attempt.update!(extraction_errors: ["Missing approach"])

    expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /No valid/)
  end

  context "with a reviewed curriculum" do
    let(:kind) { "related_instructions" }
    let(:desired) { {"rows" => [{"title" => "Safety", "description" => nil, "code" => nil, "hours" => 20}], "total_hours" => 20, "requirements" => ["Continuing education remains separate"]} }

    it "replaces only instruction, synchronizes parsed data and preserves processes" do
      process = create(:work_process, occupation_standard: ai, title: "Existing work")
      create(:related_instruction, occupation_standard: ai, title: "Generic outline")
      reviewed = payload.deep_dup
      described_class.new(payload: reviewed, dry_run: false).call

      expect(ai.reload.related_instructions.pluck(:title, :hours)).to eq [["Safety", 20]]
      expect(ai.work_processes.ids).to eq [process.id]
      expect(attempt.reload.parsed_response["relatedInstructions"]).to eq desired["rows"]
      expect(described_class.new(payload: reviewed, dry_run: false).call[:repairs].first[:already_applied]).to be true
    end

    it "rejects a source total mismatch without changing any fields" do
      reviewed = payload.deep_dup
      reviewed["repairs"].first["desired"]["total_hours"] = 21

      expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /source total/)
    end
  end

  it "rolls back the batch if a later repair fails" do
    reviewed = payload.deep_dup
    reviewed["repairs"] << repair.deep_dup.merge("kind" => "related_instructions", "desired" => {"rows" => [], "total_hours" => 0})

    expect { described_class.new(payload: reviewed, dry_run: false).call }.to raise_error(ArgumentError, /course rows/)
    expect(ai.reload.registration_agency).to eq national
  end
end
