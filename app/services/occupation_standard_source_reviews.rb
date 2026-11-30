require "digest"
require "json"

# Reviews belong to an exact baseline and its exact source attachments. Keep the
# manifest outside the repository: it contains operational record identifiers.
class OccupationStandardSourceReviews
  class InvalidManifest < StandardError; end

  PRELOADS = [:registration_agency, :related_instructions, {work_processes: :competencies},
    {data_imports: {import: {file_attachment: :blob}}}].freeze

  def initialize(path)
    raise InvalidManifest, "Provide SAMPLE_SOURCE_REVIEWS with a reviewed source-audit manifest before selecting a sample" if path.blank?

    @manifest = JSON.parse(File.read(path))
    unless @manifest["version"] == 1 && @manifest["reviews"].is_a?(Array)
      raise InvalidManifest, "Expected a version 1 source-review manifest"
    end
    ids = @manifest["reviews"].map { |review| review.fetch("id") }
    raise InvalidManifest, "Duplicate source reviews" unless ids.uniq.length == ids.length
  rescue JSON::ParserError, KeyError => error
    raise InvalidManifest, error.message
  end

  def verified_ids
    reviews = @manifest.fetch("reviews").select { |review| review["status"] == "verified" }.index_by { |review| review.fetch("id") }
    OccupationStandard.where(id: reviews.keys).includes(*PRELOADS).filter_map do |standard|
      review = reviews.fetch(standard.id)
      next if standard.rapids_code.to_s.strip.match?(/\A0+[a-z]*\z/i)
      next if standard.source_ai_conversion? || standard.registration_agency.nil? || standard.work_processes.empty?
      next unless standard.data_imports.any? { |data_import| data_import.import.is_a?(Imports::Pdf) && data_import.import.file.attached? }
      next unless review["reason"].present? && review["evidence"].is_a?(Array) && review["evidence"].any?
      next unless review["fingerprint"] == self.class.fingerprint(standard)

      standard.id
    end
  end

  def self.fingerprint(standard)
    children = lambda do |records|
      records.sort_by(&:id).map do |record|
        record.attributes.except("created_at", "updated_at")
      end
    end
    payload = {
      standard: standard.attributes.except("sample_set", "created_at", "updated_at"),
      registration_agency: standard.registration_agency&.attributes&.except("created_at", "updated_at"),
      work_processes: children.call(standard.work_processes),
      competencies: children.call(standard.work_processes.flat_map(&:competencies)),
      related_instructions: children.call(standard.related_instructions),
      sources: standard.data_imports.filter_map(&:import).uniq.sort_by(&:id).map do |import|
        blob = import.file.blob if import.respond_to?(:file)
        {import_id: import.id, type: import.type, blob_id: blob&.id, checksum: blob&.checksum}
      end
    }
    Digest::SHA256.hexdigest(JSON.generate(payload))
  end
end
