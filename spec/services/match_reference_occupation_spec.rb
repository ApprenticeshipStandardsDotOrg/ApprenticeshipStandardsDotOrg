require "rails_helper"

RSpec.describe MatchReferenceOccupation do
  it "prefers the standard entry over its NOF twin for exact and suffixed codes" do
    create(:occupation, rapids_code: "0308", title: "Industrial Maintenance Mechanic (NOF)")
    expected = create(:occupation, rapids_code: "0308", title: "MAINT MECHANIC (Any Ind) (Alternate Title: Industrial Maintenance Mechanic)")

    expect(described_class.call(code: "0308", titles: ["Industrial Maintenance Mechanic"])).to eq expected
    expect(described_class.call(code: "0308CB", titles: ["Industrial Maintenance Mechanic"])).to eq expected
  end

  it "treats titles differing only by case or parentheses as one occupation" do
    expected = create(:occupation, rapids_code: "0124", title: "DIESEL MECHANIC (Alternate Title: Equipment Repairer)", created_at: 1.day.ago)
    create(:occupation, rapids_code: "0124", title: "Diesel Mechanic")

    expect(described_class.call(code: "0124HY", titles: ["Transit Bus Technician"])).to eq expected
  end

  it "uses a restricted entry when the catalog has nothing else" do
    expected = create(:occupation, rapids_code: "0308", title: "Mechanic (NOF)")

    expect(described_class.call(code: "0308CB")).to eq expected
  end

  it "leaves different occupations and blank codes unresolved" do
    create(:occupation, rapids_code: "2098", title: "User Experience Designer")
    create(:occupation, rapids_code: "2098", title: "Digital Accessibility Technician")

    expect(described_class.call(code: "2098CB", titles: ["Baker"])).to be_nil
    expect(described_class.call(code: nil)).to be_nil
  end
end
