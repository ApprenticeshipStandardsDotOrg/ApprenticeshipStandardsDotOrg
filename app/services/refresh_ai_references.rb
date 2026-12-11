# Applies current reference-occupation and approach rules to existing AI-created
# standards without another provider call. Raw responses, UUIDs and children are kept.
class RefreshAIReferences
  def initialize(attempts: OpenAIImport.all, dry_run: true)
    @attempts = attempts
    @dry_run = dry_run
  end

  def call
    changes = []
    scope.find_each do |attempt|
      standard = attempt.occupation_standard
      next unless standard.source_ai_conversion? && attempt.extraction_errors.empty?

      change = changes_for(attempt, standard)
      next if change.empty?

      changes << {id: standard.id, title: standard.title}.merge(change.transform_values { |(before, after)| [label(before), label(after)] })
      apply(attempt, standard, change) unless @dry_run
    end
    changes
  end

  private

  def scope
    @attempts.where.not(occupation_standard_id: nil).includes(occupation_standard: :occupation, import: {file_attachment: :blob})
  end

  def changes_for(attempt, standard)
    change = {}
    occupation = MatchReferenceOccupation.call(code: standard.rapids_code, titles: [standard.title, standard.existing_title].compact)
    change[:occupation] = [standard.occupation, occupation] if occupation && occupation != standard.occupation
    approach = approach_evidence(attempt, standard)
    change[:ojt_type] = [standard.ojt_type, approach.ojt_type, approach.evidence] if approach&.ojt_type
    change
  end

  def approach_evidence(attempt, standard)
    return unless standard.ojt_type == "time" && standard.rapids_code.to_s.match?(/(?:CB|HY)\z/)
    return unless attempt.import.file.attached?

    text = PdfTextExtractor.new(attempt.import.file).call
    single = attempt.parsed_response["singleOccupation"] != false && attempt.import.linked_occupation_scope != "multiple"
    # Any stated approach, even a conflicting one, outranks the code suffix.
    return if OJTTypeEvidence.new(text: text, single_occupation: single).call.evidence.any?

    OJTTypeEvidence.from_code_suffix(code: standard.rapids_code, text: text)
  end

  def apply(attempt, standard, change)
    OccupationStandard.transaction do
      attributes = change.transform_values { |values| values[1] }
      standard.update!(attributes)
      if change[:ojt_type]
        before, after, evidence = change[:ojt_type]
        warning = "OJT approach corrected from #{before} to #{after} using the printed RAPIDS code suffix"
        attempt.update!(parsed_response: attempt.parsed_response.merge(
          "ojtType" => after, "ojtTypeEvidence" => evidence,
          "extractionWarnings" => Array(attempt.parsed_response["extractionWarnings"]) + [warning]
        ))
      end
    end
  end

  def label(value)
    value.is_a?(Occupation) ? "#{value.rapids_code} #{value.title}" : value
  end
end
