# frozen_string_literal: true
# READ ONLY: bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_amanat_fields.rb ISSUE_ID
# Shows IDs and candidate 'Amanat' dropdown options. No issue mutations.
require 'json'
id = Integer(ARGV.fetch(0))
issue = Issue.find(id)
settings = RedmineAmanatMigration::Configuration.options
labels = RedmineAmanatMigration::ItemTransformation::FIELD_NAMES
budget_id = RedmineAmanatMigration::FieldIds[:budget_class]
puts "=== Issue ##{issue.id}, project ##{issue.project_id}, tracker ##{issue.tracker_id} (#{issue.tracker.name}) ==="
puts '--- Project-enabled trackers (the built-in work type) ---'
issue.project.trackers.order(:name).each { |tracker| puts "Tracker ##{tracker.id}: #{tracker.name}" }
puts 'Selected Amanat tracker setting: ' + settings.fetch('amanat_target_tracker_id', '').to_s
puts '--- Confirmed budget classification field (ID 539) ---'
budget_field = IssueCustomField.find_by(id: budget_id)
if budget_field
  puts "CF ##{budget_field.id} #{budget_field.name}"
  puts "Format: #{budget_field.field_format}"
  puts "Actual selectable options [visible name, stored value]: #{RedmineAmanatMigration::ItemTransformation.budget_options(budget_field).inspect}"
  puts "Saved plugin budget value: #{settings['amanat_budget_value'].inspect}"
else
  puts 'CUSTOM FIELD #539 IS MISSING — do not migrate'
end
labels.each do |role, names|
  normalized = names.map { |name| RedmineAmanatMigration::Configuration.normalize_status_name(name) }
  found = IssueCustomField.all.select { |field| normalized.include?(RedmineAmanatMigration::Configuration.normalize_status_name(field.name)) }
  puts "#{role} => #{found.empty? ? 'NOT FOUND BY NAME' : ''}"
  found.each do |field|
    puts "  CF ##{field.id} #{field.name}"
    if role == :budget
      puts "  Options: #{RedmineAmanatMigration::ItemTransformation.budget_options(field).inspect}"
    end
  end
end
puts '--- Preview new Amanat item classification ---'
begin
  profile = RedmineAmanatMigration::ItemTransformation.resolve(issue, settings)
  puts JSON.pretty_generate(profile)
rescue RedmineAmanatMigration::ConfigurationError => e
  puts "NEEDS ONE-TIME CONFIGURATION: #{e.message}"
end
puts 'READ ONLY: no issue or custom value was modified.'
