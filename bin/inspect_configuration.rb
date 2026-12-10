# frozen_string_literal: true
# Run in Redmine's application: RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_configuration.rb [WORK_ITEM_ID]
module_name = RedmineAmanatMigration::Configuration
cfg = module_name.options
puts '==== Amanat migration -- READ ONLY configuration check ===='
puts "Plugin enabled: #{module_name.on?(cfg)}"
puts "Advanced item filtering: #{module_name.advanced_filter?(cfg)} (false = all direct tender children)"
puts "Tender tracker filter: #{cfg['tender_tracker_id'].to_s.strip.empty? ? '(none; root parent)' : cfg['tender_tracker_id']}"
puts '--- Current Redmine statuses ---'
IssueStatus.order(:id).each { |status| puts "#{status.id} | #{status.name}" }
puts '--- Effective migration statuses ---'
RedmineAmanatMigration::Configuration::DEFAULT_STATUS_NAMES.keys.each do |key|
  begin
    puts "#{key} => #{module_name.status_id_for(key, cfg)}"
  rescue RedmineAmanatMigration::ConfigurationError => error
    puts "#{key} => NEEDS CONFIGURATION: #{error.message}"
  end
end
begin
  puts "closed_payment_status_ids => #{module_name.closed_statuses(cfg).join(', ')}"
  puts "Basic plugin settings => #{module_name.validate!(cfg, required_status_keys: ['item_migrated_status_id'], require_closed_payment_statuses: false)} (case-specific statuses checked at execution)"
rescue RedmineAmanatMigration::ConfigurationError => error
  puts "NEEDS CONFIGURATION: #{error.message}"
end
if ARGV.first
  issue = Issue.find_by(id: Integer(ARGV.first))
  if issue
    puts "--- Target ##{issue.id} ---"
    puts "issue_id=#{issue.id}; tracker=#{issue.tracker_id}; parent_id=#{issue.parent_id || '-'}; parent_parent_id=#{issue.parent&.parent_id || '-'}; status_id=#{issue.status_id}"
    puts "migration_button_eligible=#{module_name.eligible_item?(issue, cfg)}"
  else
    puts 'Issue ID not found'
  end
end
