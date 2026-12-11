# The federal catalog repeats many RAPIDS codes: case variants, alternate-title
# variants and "(NOF)" twins. Resolve those repeats to one reference occupation,
# but leave genuinely different occupations sharing a code unresolved.
class MatchReferenceOccupation
  RESTRICTED_VARIANT = /\((?:NOF|[^)]*\bonly)\)/i
  TITLE_MATCH_THRESHOLD = 0.6

  def self.call(code:, titles: [])
    return if code.blank?

    exact = resolve(Occupation.where(rapids_code: code).to_a, titles)
    return exact if exact

    # Printed approach/specialty suffixes may be absent from the reference catalog.
    resolve(Occupation.where(rapids_code: code[/\A\d+/]).to_a, titles) if code.match?(/\A\d+[A-Z]+\z/)
  end

  def self.resolve(candidates, titles)
    candidates = candidates.reject { |candidate| candidate.title.match?(RESTRICTED_VARIANT) }.presence || candidates
    if candidates.many?
      scores = candidates.index_with { |candidate| titles.map { |title| similarity(candidate.title, title) }.max.to_f }
      best = scores.values.max
      candidates = candidates.select { |candidate| scores[candidate] == best } if best >= TITLE_MATCH_THRESHOLD
    end
    return unless candidates.map { |candidate| words(candidate.title) }.uniq.one?

    candidates.min_by { |candidate| [candidate.created_at, candidate.id] }
  end
  private_class_method :resolve

  def self.similarity(left, right)
    left = words(left)
    right = words(right)
    return 0.0 if left.empty? || right.empty?

    (left & right).size.fdiv((left | right).size)
  end
  private_class_method :similarity

  def self.words(title)
    title.to_s.gsub(/\([^)]*\)/, " ").downcase.scan(/[a-z0-9]+/).uniq
  end
  private_class_method :words
end
