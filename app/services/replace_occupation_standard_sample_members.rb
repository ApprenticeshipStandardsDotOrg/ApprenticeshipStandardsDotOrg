class ReplaceOccupationStandardSampleMembers
  def initialize(plan:, source_reviews:, dry_run: true)
    @plan = plan
    @source_reviews = source_reviews
    @dry_run = dry_run
  end

  def call
    expected = unique_ids("expected_ids")
    final = unique_ids("final_ids")
    raise ArgumentError, "Replacement must preserve the sample size" unless expected.size == final.size && expected.any?

    OccupationStandard.transaction do
      OccupationStandard.where(id: expected | final).order(:id).lock.load
      current = OccupationStandard.where(sample_set: true).ids.sort
      unless [expected, final].include?(current)
        raise ArgumentError, "Sample membership changed since the audit; create a new plan"
      end
      verified = OccupationStandardSourceReviews.new(@source_reviews).verified_ids
      raise ArgumentError, "Every final member must have an unchanged, verified source review" unless (final - verified).empty?

      already_applied = current == final
      unless @dry_run || already_applied
        OccupationStandard.where(id: expected - final).update_all(sample_set: false)
        OccupationStandard.where(id: final - expected).update_all(sample_set: true)
      end
      {dry_run: @dry_run, already_applied: already_applied, sample_size: final.size,
       removed: expected - final, added: final - expected}
    end
  end

  private

  def unique_ids(key)
    ids = @plan.fetch(key)
    raise ArgumentError, "#{key} must contain unique IDs" unless ids.is_a?(Array) && ids.uniq.size == ids.size

    ids.sort
  end
end
