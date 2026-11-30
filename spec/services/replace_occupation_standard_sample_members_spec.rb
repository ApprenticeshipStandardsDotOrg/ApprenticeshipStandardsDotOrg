require "rails_helper"

RSpec.describe ReplaceOccupationStandardSampleMembers do
  let!(:original) { create(:occupation_standard, sample_set: true) }
  let!(:replacement) { create(:occupation_standard) }
  let(:plan) { {"expected_ids" => [original.id], "final_ids" => [replacement.id]} }
  let(:reviews) { instance_double(OccupationStandardSourceReviews, verified_ids: [replacement.id]) }

  before do
    allow(OccupationStandardSourceReviews).to receive(:new).with("reviews.json").and_return(reviews)
  end

  it "previews by default and applies an idempotent replacement without deleting records" do
    expect(described_class.new(plan: plan, source_reviews: "reviews.json").call[:dry_run]).to be true
    expect(original.reload.sample_set).to be true

    service = described_class.new(plan: plan, source_reviews: "reviews.json", dry_run: false)
    expect { service.call }.not_to change(OccupationStandard, :count)
    expect(OccupationStandard.where(sample_set: true).ids).to eq [replacement.id]
    expect(service.call[:already_applied]).to be true
  end

  it "refuses a changed or unreviewed baseline without modifying membership" do
    allow(reviews).to receive(:verified_ids).and_return([])

    expect { described_class.new(plan: plan, source_reviews: "reviews.json", dry_run: false).call }.to raise_error(ArgumentError, /verified source review/)
    expect(original.reload.sample_set).to be true
    expect(replacement.reload.sample_set).to be false
  end

  it "refuses a stale membership plan" do
    create(:occupation_standard, sample_set: true)

    expect { described_class.new(plan: plan, source_reviews: "reviews.json", dry_run: false).call }.to raise_error(ArgumentError, /membership changed/)
    expect(original.reload.sample_set).to be true
  end
end
