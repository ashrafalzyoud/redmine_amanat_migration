# frozen_string_literal: true
# AMANAT_ISSUE_ID=123 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_amanat_target.rb
# Read only, to confirm the contextual destination before clicking migration.
id = Integer(ENV.fetch('AMANAT_ISSUE_ID'))
issue = Issue.find(id)
settings = RedmineAmanatMigration::Configuration.options
candidates = RedmineAmanatMigration::Configuration.amanat_tracker_candidates(issue)
puts "Current issue ##{issue.id}: #{issue.subject}"
puts "Tender: #{issue.parent&.subject}"
puts "Project: #{issue.project.name}"
puts "Amanat tracker candidates in THIS project: #{candidates.map { |t| "##{t.id}:#{t.name}" }.join(' | ')}"
if candidates.size > 1 && ENV['AMANAT_TARGET_TRACKER_ID'].to_s.strip.empty?
  puts 'MANUAL SELECTION REQUIRED: user will select one of the displayed trackers before migration.'
end
begin
  chosen = ENV['AMANAT_TARGET_TRACKER_ID'].to_s.strip
  run_settings = settings.merge(chosen.empty? ? {} : {'selected_amanat_tracker_id' => chosen})
  target = RedmineAmanatMigration::Configuration.amanat_tracker_for(issue, run_settings)
  puts "#{chosen.empty? ? 'AUTO-SELECTED' : 'VALID USER CHOICE'} destination tracker: ##{target.id} — #{target.name}"
rescue RedmineAmanatMigration::Error => e
  puts "SAFE STOP (no selection or invalid choice): #{e.message}"
end
puts 'READ ONLY: no issue or plugin settings were changed.'
