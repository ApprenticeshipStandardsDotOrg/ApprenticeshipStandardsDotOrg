class RAPIDSCodeEvidence
  Result = Data.define(:code, :evidence)
  ADMINISTRATIVE_CODE = /\A(?:WSATC[-:#]?\d|MA#\d|ATP\d|RA-\d)/i
  CODE = /\A\d{3,5}[a-z]*\z/i

  def self.administrative?(code)
    code.to_s.gsub(/\s+/, "").match?(ADMINISTRATIVE_CODE)
  end

  def initialize(text:, single_occupation:)
    @text = text
    @single_occupation = single_occupation
  end

  def call
    return Result.new(code: nil, evidence: []) unless @single_occupation

    evidence = []
    pages = @text.to_s.split("\f")
    if pages.one? && @text.to_s.start_with?("--- Page 1 ---\n")
      pages = @text.split(/^--- Page \d+ ---\n/).drop(1)
    end
    pages.each_with_index do |page, page_index|
      lines = page.lines
      lines.each_with_index do |line, index|
        line.scan(/\b(?:RAPIDS|RAIS)(?:\s+(?:OCCUPATION\s+)?CODE)?\s*[:#]\s*(\d{3,5}[a-z]*)(?![a-z0-9-])/i) do |match|
          evidence << entry(match.first, line.strip, page_index + 1)
        end
        headers = line.strip.split(/\s{2,}/)
        next unless headers.include?("SYMBOL") && headers.include?("SUFFIX") && headers.any? { |header| header.include?("SOC") }

        lines[index + 1, 2].each do |row|
          cells = row.strip.split(/\s{2,}/)
          next unless cells.size == headers.size

          code = cells[headers.index("SYMBOL")]
          evidence << entry(code, "#{line.strip}\n#{row.strip}", page_index + 1) if code.match?(CODE)
        end
      end
    end
    evidence.reject! { |item| item[:code].match?(/\A0+[a-z]*\z/i) }
    codes = evidence.map { |item| item[:code] }.uniq
    Result.new(code: codes.one? ? codes.first : nil, evidence: evidence)
  end

  private

  def entry(code, quote, page)
    {code: code.upcase, page: page, quote: quote}
  end
end
