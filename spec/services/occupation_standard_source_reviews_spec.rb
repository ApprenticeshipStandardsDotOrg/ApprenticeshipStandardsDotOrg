require "rails_helper"

RSpec.describe OccupationStandardSourceReviews do
  it "requires an explicit review manifest" do
    expect { described_class.new(nil) }.to raise_error(described_class::InvalidManifest, /SAMPLE_SOURCE_REVIEWS/)
  end

  it "accepts reviewed content and invalidates the review when a child changes" do
    standard = create(:occupation_standard, :with_work_processes)
    create(:data_import, occupation_standard: standard)
    with_manifest(standard) do |reviews|
      expect(reviews.verified_ids).to eq [standard.id]

      standard.work_processes.first.update!(title: "A different schedule")

      expect(reviews.verified_ids).to be_empty
    end
  end

  it "invalidates a review when the source attachment changes" do
    standard = create(:occupation_standard, :with_work_processes)
    import = create(:imports_pdf)
    create(:data_import, occupation_standard: standard, import: import)
    with_manifest(standard) do |reviews|
      import.file.attach(io: StringIO.new("a replacement PDF"), filename: "replacement.pdf", content_type: "application/pdf")

      expect(reviews.verified_ids).to be_empty
    end
  end

  it "does not approve exclusions or reviews without evidence" do
    standard = create(:occupation_standard, :with_work_processes)
    with_manifest(standard, status: "excluded") { |reviews| expect(reviews.verified_ids).to be_empty }
    with_manifest(standard, evidence: []) { |reviews| expect(reviews.verified_ids).to be_empty }
  end

  it "keeps the review valid when only sample membership changes" do
    standard = create(:occupation_standard, :with_work_processes)
    create(:data_import, occupation_standard: standard)
    with_manifest(standard) do |reviews|
      standard.update!(sample_set: true)

      expect(reviews.verified_ids).to eq [standard.id]
    end
  end

  it "does not certify a baseline without an attached PDF" do
    standard = create(:occupation_standard, :with_work_processes)
    with_manifest(standard) { |reviews| expect(reviews.verified_ids).to be_empty }
  end

  it "excludes zero RAPIDS placeholders even with a matching review" do
    standard = create(:occupation_standard, :with_work_processes, rapids_code: "0000")
    create(:data_import, occupation_standard: standard)
    with_manifest(standard) { |reviews| expect(reviews.verified_ids).to be_empty }
  end

  def with_manifest(standard, status: "verified", evidence: [{"page" => 1, "quote" => "Mechanic"}])
    Tempfile.create(["source-reviews", ".json"]) do |file|
      file.write(JSON.generate(version: 1, reviews: [{id: standard.id, status: status,
                                                      fingerprint: described_class.fingerprint(standard), reason: "Source schedule reviewed", evidence: evidence}]))
      file.flush
      yield described_class.new(file.path)
    end
  end
end
