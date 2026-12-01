require "json"
require "digest"

# Field-scoped, source-reviewed corrections. Payloads remain private; no provider
# calls, baseline changes or identity replacement occur here.
class ApplyReviewedAIRepairs
  FIELDS = %w[title description code hours].freeze
  PROCESS_FIELDS = %w[title description default_hours minimum_hours maximum_hours].freeze
  KINDS = %w[registration_agency related_instructions work_processes].freeze

  def initialize(payload:, dry_run: true)
    @payload = payload
    @dry_run = dry_run
  end

  def call
    raise ArgumentError, "Unsupported repair payload" unless @payload["version"] == 1 && @payload["repairs"].is_a?(Array) && @payload["repairs"].any?

    repairs = @payload.fetch("repairs")
    identities = repairs.map { |repair| [repair["baseline_id"], repair["kind"]] }
    raise ArgumentError, "Duplicate repair targets" unless identities.uniq.size == identities.size

    results = []
    OccupationStandard.transaction(requires_new: true) do
      repairs.sort_by { |repair| [repair.fetch("baseline_id"), repair.fetch("kind")] }.each do |repair|
        results << apply(repair)
      end
      raise ActiveRecord::Rollback if @dry_run
    end
    {dry_run: @dry_run, repairs: results}
  end

  def self.state(attempt, kind)
    standard = attempt.occupation_standard
    if kind == "registration_agency"
      {"agency_type" => standard.registration_agency.agency_type, "state" => standard.registration_agency.state&.abbreviation,
       "parsed" => attempt.parsed_response.slice("registrationAgencyType", "registrationState", "state")}
    elsif kind == "related_instructions"
      {"rows" => standard.related_instructions.order(:sort_order, :id).map { |row| row.attributes.slice(*FIELDS) },
       "parsed" => attempt.parsed_response["relatedInstructions"]}
    elsif kind == "work_processes"
      {"rows" => standard.work_processes.order(:sort_order, :id).map do |row|
        PROCESS_FIELDS.index_with { |field| row.public_send(field) }.merge("competencies" => row.competencies.order(:sort_order, :id).pluck(:title))
      end, "parsed" => attempt.parsed_response["workProcesses"]}
    else
      raise ArgumentError, "Unsupported repair kind"
    end
  end

  def self.fingerprint(attempt, kind)
    Digest::SHA256.hexdigest(JSON.generate(state(attempt, kind)))
  end

  private

  def apply(repair)
    kind = repair.fetch("kind")
    raise ArgumentError, "Unsupported repair kind" unless KINDS.include?(kind)
    evidence = repair.fetch("evidence")
    unless evidence.is_a?(Array) && evidence.any? && evidence.all? { |item| item["page"].is_a?(Integer) && item["page"].positive? && item["quote"].present? }
      raise ArgumentError, "Repair requires source page evidence"
    end
    baseline = OccupationStandard.lock.find(repair.fetch("baseline_id"))
    raise ArgumentError, "Repair baseline cannot be AI-created" if baseline.source_ai_conversion?
    unless OccupationStandardSourceReviews.fingerprint(baseline) == repair.fetch("baseline_fingerprint")
      raise ArgumentError, "Baseline/source review changed"
    end
    pdf = baseline.source_imports.grep(Imports::Pdf).find { |item| item.id == repair.fetch("pdf_id") }
    raise ArgumentError, "Repair source PDF is not linked to baseline" unless pdf
    pdf.lock!
    raise ArgumentError, "Repair source attachment changed" unless pdf.file.blob&.checksum == repair.fetch("blob_checksum")
    attempt = pdf.ai_import_for(baseline)
    raise ArgumentError, "No valid, unambiguous AI comparison; convert/review the source first" unless attempt&.occupation_standard
    standard = attempt.occupation_standard
    raise ArgumentError, "Repair must target an AI-created standard" unless standard.source_ai_conversion?
    standard.lock!
    attempt.lock!
    desired = repair.fetch("desired")
    desired_state = desired_state(kind, desired)
    already_applied = self.class.state(attempt, kind) == desired_state
    return {baseline_id: baseline.id, ai_id: standard.id, kind: kind, already_applied: true} if already_applied
    unless self.class.fingerprint(attempt, kind) == repair.fetch("expected_fingerprint")
      raise ArgumentError, "AI repair field changed; review a fresh preview before applying"
    end
    raw = attempt.response
    parsed = attempt.parsed_response.deep_dup
    if kind == "registration_agency"
      state = State.find_by!(abbreviation: desired.fetch("state"))
      agency = RegistrationAgency.registration_agency_for_state(state, requested_agency_type: desired.fetch("agency_type"))
      raise ArgumentError, "Requested agency conflicts with state mapping" unless agency&.agency_type == desired.fetch("agency_type")
      standard.update!(registration_agency: agency)
      parsed.merge!(desired_state.fetch("parsed"))
    elsif kind == "related_instructions"
      standard.related_instructions.destroy_all
      desired_state.fetch("rows").each_with_index { |row, index| standard.related_instructions.create!(**row.symbolize_keys, sort_order: index + 1) }
      parsed["relatedInstructions"] = desired_state.fetch("rows")
      parsed["reviewedInstructionRequirements"] = Array(desired["requirements"])
      standard.touch
    else
      standard.work_processes.destroy_all
      desired_state.fetch("rows").each_with_index do |row, index|
        process = standard.work_processes.create!(**row.slice(*PROCESS_FIELDS).symbolize_keys, sort_order: index + 1)
        row.fetch("competencies").each_with_index do |title, position|
          process.competencies.create!(title: title, sort_order: position + 1)
        end
      end
      parsed["workProcesses"] = desired_state.fetch("parsed")
      standard.touch
    end
    parsed["reviewedCorrections"] = Array(parsed["reviewedCorrections"]) + [{"kind" => kind, "sourceChecksum" => repair["blob_checksum"],
                                                                             "evidence" => evidence, "rawResponseSha256" => Digest::SHA256.hexdigest(raw.to_s)}]
    attempt.update!(parsed_response: parsed)
    raise "Raw provider response changed" unless attempt.response == raw

    {baseline_id: baseline.id, ai_id: standard.id, kind: kind, already_applied: false}
  end

  def desired_state(kind, desired)
    if kind == "registration_agency"
      state = desired.fetch("state")
      agency = desired.fetch("agency_type")
      raise ArgumentError, "Invalid requested registration context" unless state.match?(/\A[A-Z]{2}\z/) && %w[oa saa].include?(agency)

      {"agency_type" => agency, "state" => state, "parsed" => {"registrationAgencyType" => agency, "registrationState" => state, "state" => state}}
    elsif kind == "work_processes"
      reviewed_work_process_state(desired.fetch("rows"))
    else
      rows = desired.fetch("rows")
      unless rows.is_a?(Array) && rows.any? && rows.all? { |row| (row.keys - FIELDS).empty? && row["title"].present? && row["hours"].is_a?(Integer) && row["hours"] >= 0 }
        raise ArgumentError, "Invalid reviewed course rows"
      end
      rows = rows.map { |row| FIELDS.to_h { |key| [key, row[key]] } }
      raise ArgumentError, "Reviewed course hours do not match source total" unless rows.sum { |row| row.fetch("hours") } == desired.fetch("total_hours")

      {"rows" => rows, "parsed" => rows}
    end
  end

  def reviewed_work_process_state(rows)
    unless rows.is_a?(Array) && rows.any? && rows.all? { |row| valid_reviewed_process?(row) }
      raise ArgumentError, "Invalid reviewed work-process rows"
    end

    rows = rows.map { |row| PROCESS_FIELDS.index_with { |field| row[field] }.merge("competencies" => row.fetch("competencies")) }
    parsed = rows.map do |row|
      row.slice(*PROCESS_FIELDS).compact.transform_keys { |key| key.camelize(:lower) }
        .merge("competencies" => row.fetch("competencies").map { |title| {"title" => title} })
    end
    {"rows" => rows, "parsed" => parsed}
  end

  def valid_reviewed_process?(row)
    return false unless row.is_a?(Hash) && (row.keys - PROCESS_FIELDS - ["competencies"]).empty?
    return false unless row["title"].is_a?(String) && row["title"].present?
    return false unless row["description"].nil? || row["description"].is_a?(String)
    return false unless row["competencies"].is_a?(Array) && row["competencies"].all? { |title| title.is_a?(String) && title.present? }

    hours = row.values_at("default_hours", "minimum_hours", "maximum_hours")
    hours.compact.all? { |hour| hour.is_a?(Integer) && hour >= 0 } &&
      (hours[1].nil? || hours[2].nil? || hours[1] <= hours[2])
  end
end
