require "rails_helper"

RSpec.describe RefreshAIReferences do
  def create_attempt(**attributes)
    standard = create(:occupation_standard, source: :ai_conversion, title: "Roofer", occupation: nil, **attributes)
    create(:open_ai_import, import: create(:imports_pdf), occupation_standard: standard, response: "raw", parsed_response: {"ojtType" => standard.ojt_type}, extraction_errors: [])
  end

  def stub_text(text)
    allow(PdfTextExtractor).to receive(:new).and_return(instance_double(PdfTextExtractor, call: text))
  end

  it "previews without writing, then links the reference and corrects an unsupported approach" do
    occupation = create(:occupation, rapids_code: "0480", title: "Roofer")
    create(:occupation, rapids_code: "0480", title: "Roofer (NOF)")
    attempt = create_attempt(rapids_code: "0480HY", ojt_type: :time)
    standard = attempt.occupation_standard
    stub_text("RAPIDS CODE: 0480HY")

    changes = described_class.new.call

    expect(changes).to eq [{id: standard.id, title: "Roofer", occupation: [nil, "0480 Roofer"], ojt_type: ["time", "hybrid"]}]
    expect(standard.reload).to have_attributes(occupation: nil, ojt_type: "time")

    described_class.new(dry_run: false).call

    expect(standard.reload).to have_attributes(occupation: occupation, ojt_type: "hybrid")
    expect(attempt.reload.response).to eq "raw"
    expect(attempt.parsed_response).to include("ojtType" => "hybrid")
    expect(described_class.new(dry_run: false).call).to be_empty
  end

  it "keeps a stated approach and leaves imported standards alone" do
    create_attempt(rapids_code: "0480HY", ojt_type: :time)
    create_attempt(rapids_code: "0480HY", ojt_type: :time, source: :manual_upload)
    stub_text("RAPIDS CODE: 0480HY\nThis is a time-based apprenticeship standard.")

    expect(described_class.new(dry_run: false).call).to be_empty
  end
end
