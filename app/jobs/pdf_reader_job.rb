class PdfReaderJob < ApplicationJob
  include Sidekiq::Job::Options

  MAX_RETRIES = Integer(ENV.fetch("AI_CONVERSION_MAX_RETRIES", "2"))
  raise ArgumentError, "AI_CONVERSION_MAX_RETRIES must be nonnegative" if MAX_RETRIES.negative?

  sidekiq_options retry: MAX_RETRIES
  queue_as :ai_conversion

  def perform(import_id:, open_ai_prompt: OpenAIPrompt.default, force: false)
    pdf = Imports::Pdf.find(import_id)

    result = ConvertPdfImportWithAI.new(
      import: pdf,
      open_ai_prompt: open_ai_prompt,
      force: force
    ).call
    Rails.logger.warn("AI conversion for import #{pdf.id}: #{result.errors.join("; ")}") if result.errors.any?
    result
  end
end
