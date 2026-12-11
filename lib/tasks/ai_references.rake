namespace :occupation_standards do
  desc "Apply current reference-occupation and approach rules to AI-created standards without AI calls. Usage: DRY_RUN=false bin/rails occupation_standards:refresh_ai_references"
  task refresh_ai_references: :environment do
    dry_run = ActiveModel::Type::Boolean.new.cast(ENV.fetch("DRY_RUN", true))
    changes = RefreshAIReferences.new(dry_run: dry_run).call
    changes.each { |change| puts JSON.generate(change) }
    puts "Dry run: #{dry_run}; standards changed: #{changes.size}; occupation: #{changes.count { |change| change.key?(:occupation) }}; approach: #{changes.count { |change| change.key?(:ojt_type) }}"
  end
end
