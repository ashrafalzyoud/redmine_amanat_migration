# frozen_string_literal: true
# AMANAT_ISSUE_ID=123 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/preflight_case_five.rb
# Read-only: displays the exact source company and payment IDs and predicted values.
issue_id = Integer(ENV.fetch('AMANAT_ISSUE_ID'))
admin = User.where(admin: true, status: 1).order(:id).first
abort 'No active Redmine administrator found for read-only preflight' unless admin
# For projects with several Amanat trackers, set AMANAT_TARGET_TRACKER_ID to
# the ID the user intends to select in the UI (read-only, not persisted).
run_options = RedmineAmanatMigration::Configuration.options.dup
chosen_tracker = ENV['AMANAT_TARGET_TRACKER_ID'].to_s.strip
run_options['selected_amanat_tracker_id'] = chosen_tracker unless chosen_tracker.empty?
engine = RedmineAmanatMigration::Engine.new(issue_id: issue_id, user: admin, options: run_options).prepare!
report = engine.summary
puts "CURRENT issue ##{issue_id}, tender ##{report[:parent_issue_id]}"
puts "SCENARIO: #{report[:scenario_key]}"
abort 'Not mixed (case five). No changes made.' unless report[:scenario_key] == 'mixed'
puts "EXCLUDED (closed/settled) IDs: #{report[:excluded_mixed_company_ids].inspect}"
puts "OLD ITEM: #{report[:old_item_changes].inspect}"
puts "NEW ITEM: #{report[:new_item_changes].inspect}"
report[:originals].each do |co|
  puts "COMPANY ##{co[:company_id]}: OLD #{co[:old_fields_after].inspect} / NEW #{co[:new_fields_after].inspect}"
  puts "  MOVED OPEN PAYMENTS: #{co[:open_payment_ids].inspect}"
  puts "  STAYING CLOSED PAYMENTS: #{co[:closed_payment_ids].inspect}"
end
puts 'READ ONLY — no migration/reversal and no database writes.'
