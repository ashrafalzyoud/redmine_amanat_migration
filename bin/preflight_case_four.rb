# frozen_string_literal: true
# RAILS_ENV=production AMANAT_ISSUE_ID=123 bundle exec rails runner ...
# Read-only preview: no save/copy/journal mutations, no changing the selected Issue.
issue_id = Integer(ENV.fetch('AMANAT_ISSUE_ID'))
admin = User.where(admin: true, status: 1).order(:id).first
abort 'No active Redmine admin found for read-only preflight' unless admin
# For projects with several Amanat trackers, set AMANAT_TARGET_TRACKER_ID to
# the ID the user intends to select in the UI (read-only, not persisted).
run_options = RedmineAmanatMigration::Configuration.options.dup
chosen_tracker = ENV['AMANAT_TARGET_TRACKER_ID'].to_s.strip
run_options['selected_amanat_tracker_id'] = chosen_tracker unless chosen_tracker.empty?
engine = RedmineAmanatMigration::Engine.new(issue_id: issue_id, user: admin, options: run_options).prepare!
report = engine.summary
puts "TARGET issue ##{issue_id}  parent_tender=##{report[:parent_issue_id]}"
puts "SCENARIO #{report[:scenario_key]}"
abort 'NOT case four. Stop: no migration was performed.' unless report[:scenario_key] == 'closed_only'
puts "INCLUDED company IDs: #{report[:originals].map { |co| co[:company_id] }.inspect}"
puts "EXCLUDED finished company IDs: #{report[:excluded_closed_company_ids].inspect}"
puts "FINANCIAL CHANGES (old item): #{report[:old_item_changes].inspect}"
puts "FINANCIAL CHANGES (new item): #{report[:new_item_changes].inspect}"
report[:originals].each do |co|
  puts "COMPANY ##{co[:company_id]} old=#{co[:old_fields_after].inspect} new=#{co[:new_fields_after].inspect}"
  puts "  CLOSED PAYMENTS (unchanged): #{co[:closed_payment_ids].inspect}"
end
puts 'READ-ONLY: no Issue, attachment or journal was updated.'
