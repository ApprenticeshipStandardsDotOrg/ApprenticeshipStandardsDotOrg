require "rails_helper"
require "csv"

RSpec.describe OccupationStandardSampleSetScoreReport do
  def report_row(standard)
    CSV.parse(described_class.new(OccupationStandard.where(id: standard.id), filters: "").to_csv, headers: true).first
  end

  let(:baseline) do
    create(:occupation_standard, :with_data_import, source: :rapids_api,
      title: "Industrial Maintenance Mechanic", onet_code: "49-9041.00", rapids_code: "0308")
  end
  let(:actual) do
    create(:occupation_standard, source: :ai_conversion, title: "Industrial Maintenance Mechanic!",
      occupation: baseline.occupation, onet_code: baseline.onet_code, rapids_code: baseline.rapids_code,
      registration_agency: baseline.registration_agency, ojt_type: baseline.ojt_type)
  end

  def convert(response = {})
    create(:open_ai_import, import: baseline.data_imports.first.import, occupation_standard: actual, parsed_response: response)
  end

  it "awards all 11 points for matching fields and equivalent content with different grouping" do
    create(:work_process, occupation_standard: baseline, title: "Maintain pumps", description: nil)
    create(:work_process, occupation_standard: baseline, title: "Repair motors", description: nil)
    create(:related_instruction, occupation_standard: baseline, title: "Safety procedures", description: nil)
    convert("workProcesses" => [{"title" => "Maintain pumps and repair motors"}],
      "relatedInstructions" => [{"title" => "Safety"}, {"title" => "Procedures"}])

    row = report_row(baseline)
    expect(row["id"]).to eq "https://admin.apprenticeshipstandards.org/admin/occupation_standards/#{baseline.id}"
    expect(row["registration_agency_name"]).to eq baseline.registration_agency.to_s
    expect(row["source_pdf_occupation_scope"]).to eq "single"
    expect(row["baseline_title"]).to eq baseline.title
    expect(row.headers.take(3)).to eq %w[id baseline_title ai_title]
    expect(row["ai_title"]).to eq actual.title
    expect(row.headers).not_to include("ai_id")
    expect(row["title"]).to eq "1"
    expect(row["work_processes"]).to eq "2"
    expect(row["instructions"]).to eq "2"
    expect(row["total_points"]).to eq "11"
    expect(row["total_percentage"]).to eq "100.0"
  end

  it "exports adjacent pairs of saved baseline and AI values" do
    create(:work_process, :with_competencies, occupation_standard: baseline, default_hours: 10)
    create(:work_process, occupation_standard: baseline, default_hours: 20)
    create(:work_process, occupation_standard: actual, minimum_hours: 30, maximum_hours: 40)
    actual.update!(onet_code: "49-9043.00", rapids_code: "0308R")

    expect(report_row(baseline).values_at("ai_work_process_count", "ai_work_process_hours")).to eq [nil, nil]
    convert

    row = report_row(baseline)
    fields = %w[onet_code rapids_code competency_count work_process_count work_process_hours]
    headers = fields.flat_map { |field| ["baseline_#{field}", "ai_#{field}"] }
    expect(row.headers.drop_while { |header| header != headers.first }.take(headers.length)).to eq headers
    expect(row.values_at(*headers)).to eq %w[49-9041.00 49-9043.00 0308 0308R 1 0 2 1 30 40]
  end

  it "awards the title point for a trailing RAPIDS version and approach on either title" do
    convert

    ["(0308V1) Time-Based", "(0308CB V2) Competency-Based", "(0308HYV1) Hybrid"].each do |label|
      baseline.update!(title: "Industrial Maintenance Mechanic #{label}")
      expect(report_row(baseline)["title"]).to eq "1"
    end

    baseline.update!(title: "Industrial Maintenance Mechanic")
    actual.update!(title: "Industrial Maintenance Mechanic (0308V1) Time-Based")
    expect(report_row(baseline)["title"]).to eq "1"
  end

  it "preserves meaningful parenthetical title qualifiers" do
    baseline.update!(title: "Industrial Maintenance Mechanic (Hydraulic Systems) (0308V1) Time-Based")
    convert

    expect(report_row(baseline)["title"]).to eq "0"
    expect(report_row(baseline)["source_document"]).to eq "1"
  end

  it "scores matching RAPIDS numeric codes with optional letter suffixes" do
    convert
    [["0308", "0308CB"], ["0308R", "0308cb"], ["0308CB", "308"], ["SYMBOL", "symbol"]].each do |expected, generated|
      baseline.update!(rapids_code: expected)
      actual.update!(rapids_code: generated)
      expect(report_row(baseline)["rapids_code"]).to eq("1"), "#{expected} versus #{generated}"
    end
  end

  it "rejects different RAPIDS numbers, nonletter suffixes and missing codes" do
    convert
    [["0308", "0309CB"], ["0308", "0308V1"], ["0308", "0308-12"], ["0308", "0308 CB"], [nil, nil], ["0308", nil]].each do |expected, generated|
      baseline.update!(rapids_code: expected)
      actual.update!(rapids_code: generated)
      expect(report_row(baseline)["rapids_code"]).to eq("0"), "#{expected.inspect} versus #{generated.inspect}"
    end
  end

  it "distinguishes missing content from present but differing content" do
    create(:work_process, occupation_standard: baseline, title: "Maintain pumps", description: nil)
    create(:related_instruction, occupation_standard: baseline, title: "Safety procedures", description: nil)
    convert("relatedInstructions" => [{"title" => "Accounting"}])
    actual.update!(onet_code: nil, title: "Accountant")

    row = report_row(baseline)
    expect(row["title"]).to eq "0"
    expect(row["onet_code"]).to eq "0"
    expect(row["work_processes"]).to eq "0"
    expect(row["instructions"]).to eq "1"
    expect(row["total_points"]).to eq "6"
    expect(row["total_percentage"]).to eq "54.55"
  end

  it "awards not-applicable content points only when a successful conversion exists" do
    expect(report_row(baseline)["total_points"]).to eq "0"
    convert
    expect(report_row(baseline)["work_processes"]).to eq "2"
    expect(report_row(baseline)["instructions"]).to eq "2"
  end

  it "compares an AI-selected row against its source baseline" do
    convert
    expect(report_row(actual)["id"]).to eq "https://admin.apprenticeshipstandards.org/admin/occupation_standards/#{actual.id}"
    expect(report_row(actual)["baseline_title"]).to eq baseline.title
    expect(report_row(actual)["total_points"]).to eq "11"
  end

  it "does not compare an AI row against itself or choose an ambiguous baseline" do
    convert
    create(:data_import, import: baseline.data_imports.first.import, occupation_standard: create(:occupation_standard))
    expect(report_row(actual)["source_pdf_occupation_scope"]).to eq "multiple"
    expect(report_row(actual)["total_points"]).to eq "0"
  end

  it "reports unknown when no PDF provenance is available" do
    expect(report_row(create(:occupation_standard))["source_pdf_occupation_scope"]).to eq "unknown"
  end

  it "scores the matching occupation when a source PDF produced several AI standards" do
    other = create(:occupation_standard, source: :ai_conversion, title: "Electrician", rapids_code: "0159")
    create(:open_ai_import, import: baseline.data_imports.first.import, occupation_standard: other,
      parsed_response: {"documentOccupationCount" => 2, "singleOccupation" => false})
    convert("documentOccupationCount" => 2, "singleOccupation" => false)

    expect(report_row(baseline)["total_points"]).to eq "11"
  end

  it "finds the matching baseline for an AI occupation in a multi-standard document" do
    convert("documentOccupationCount" => 2, "singleOccupation" => false)
    second_baseline = create(:occupation_standard, source: :rapids_api, title: "Electrician", rapids_code: "0159")
    create(:data_import, import: baseline.data_imports.first.import, occupation_standard: second_baseline)

    expect(report_row(actual)["baseline_title"]).to eq baseline.title
    expect(report_row(actual)["total_points"]).to eq "11"
  end

  it "does not count repeated data imports as additional occupations" do
    create(:data_import, import: baseline.data_imports.first.import, occupation_standard: baseline)
    expect(report_row(baseline)["source_pdf_occupation_scope"]).to eq "single"
  end

  it "includes competencies regardless of process boundaries" do
    process = create(:work_process, occupation_standard: baseline, title: "Repair motors", description: nil)
    create(:competency, work_process: process, title: "Inspect pumps")
    convert("workProcesses" => [{"title" => "Repair motors inspect pumps"}])
    expect(report_row(baseline)["work_processes"]).to eq "2"
  end
end
