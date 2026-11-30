require "rails_helper"

RSpec.describe RAPIDSCodeEvidence do
  def audit(text, single: true)
    described_class.new(text: text, single_occupation: single).call
  end

  it "preserves a uniquely labelled printed occupation code and its page" do
    result = audit("Cover\fRAPIDS Code: 0845R\nRAPIDS Code: 0845R")

    expect(result.code).to eq "0845R"
    expect(result.evidence.first).to include(page: 2, quote: "RAPIDS Code: 0845R")
  end

  it "does not infer codes from hours or administrative program identifiers" do
    expect(audit("WSATC-2232 MA#1071 RA-000943 ATP89-526\n8000 hours").code).to be_nil
    %w[WSATC-2232 MA#1071 RA-000943 ATP89-526].each do |code|
      expect(described_class.administrative?(code)).to be true
    end
    expect(described_class.administrative?("0845R")).to be false
  end

  it "uses the SYMBOL column rather than SIC, SOC or the administrative suffix" do
    text = "Occupational Title:  SIC #  SOC #  SYMBOL  SUFFIX  Term\nPlumber  1711  47-2152  0432  000  8000"

    expect(audit(text).code).to eq "0432"
  end

  it "leaves conflicting and shared occupation codes unresolved" do
    expect(audit("RAPIDS Code: 0845R\nRAPIDS Code: 0432").code).to be_nil
    expect(audit("RAPIDS Code: 0845R", single: false).code).to be_nil
  end

  it "does not accept zero placeholders or partial version identifiers" do
    expect(audit("RAPIDS Code: 0000\nRAPIDS Code: 0845V1").code).to be_nil
    expect(audit("RAPIDS Code: 0845-12").code).to be_nil
  end

  it "preserves PDF reader fallback page numbers" do
    result = audit("--- Page 1 ---\nCover\n--- Page 2 ---\nRAIS: 0432")

    expect(result.evidence.first).to include(page: 2, code: "0432")
  end
end
