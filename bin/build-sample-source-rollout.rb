require "json"
require "digest"

abort "Usage: ruby bin/build-sample-source-rollout.rb PLAN REVIEWS OUTPUT [CONVERSION_PREFLIGHT]" unless (3..4).cover?(ARGV.size)
plan = JSON.parse(File.read(ARGV[0])).slice("expected_ids", "final_ids")
expected, final = plan.values_at("expected_ids", "final_ids")
abort "Plan must preserve a nonempty sample with unique IDs" unless expected.is_a?(Array) && final.is_a?(Array) && expected.any? && expected.size == final.size && expected.uniq == expected && final.uniq == final
source = JSON.parse(File.read(ARGV[1]))
abort "Unsupported reviews version" unless source["version"] == 1
reviews = source.fetch("reviews").select { |row| final.include?(row.fetch("id")) }
abort "Every final ID needs exactly one verified review" unless reviews.map { |row| row.fetch("id") }.sort == final.sort && reviews.all? { |row| row["status"] == "verified" }
payload = {version: 1, plan: plan, source_reviews: {version: 1, reviews: reviews}}
if ARGV[3]
  settings = JSON.parse(File.read(ARGV[3])).fetch("settings")
  payload[:conversion_settings] = {model: settings.fetch("model"), reasoning_effort: settings["reasoning_effort"],
    json_mode: settings["json"] == "true", prompt_sha256: settings.fetch("prompt_sha256")}
end
# A single newline-terminated record lets the remote runner read one record
# without depending on the Heroku attachment forwarding an EOF.
File.write(ARGV[2], JSON.generate(payload) + "\n")
puts JSON.generate(members: final.size, replacements: (final - expected).size,
  payload_sha256: Digest::SHA256.file(ARGV[2]).hexdigest, path: ARGV[2])
