# frozen_string_literal: true
# Read-only production diagnosis, invoke from the Redmine root:
# AMANAT_ISSUE_ID=12345 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_save_inheritance.rb

handler = RedmineAmanatMigration::IssuesControllerPatch
active_owner = IssuesController.instance_method(:save_issue_with_child_records).owner
puts "Amanat plugin version: #{Redmine::Plugin.find(:redmine_amanat_migration).version}"
puts "Actual IssuesController Save owner: #{active_owner}"
controller_loaded = IssuesController.ancestors.include?(handler)
model_loaded = Issue.ancestors.include?(RedmineAmanatMigration::IssuePatch)
puts "Our Save patch loaded: #{controller_loaded}"
puts "Our Issue patch loaded: #{model_loaded}"
puts "NumberingInheritance available: #{defined?(RedmineAmanatMigration::NumberingInheritance) ? 'yes' : 'no'}"
unless controller_loaded && model_loaded
  abort 'FAILED: Amanat save patches are not loaded. Stop: do NOT test migration numbering yet.'
end
if active_owner != handler
  warn 'WARNING: another module handles the Save method first. It must call super to reach our patch.'
end

item_id = Integer(ENV.fetch('AMANAT_ISSUE_ID'))
item = Issue.find(item_id)
db = Issue.connection
run = db.select_one("SELECT scenario, source_issue_id FROM #{db.quote_table_name('amanat_migration_runs')} " \
                     "WHERE new_issue_id=#{db.quote(item.id)} LIMIT 1")
abort "Issue ##{item_id} is not a new item in amanat_migration_runs" unless run
puts "New item ##{item_id}: #{run.inspect}"
fields = RedmineAmanatMigration::FieldIds.numbers
read_fields = lambda do |id|
  fields.to_h do |field_id|
    [field_id, CustomValue.where(customized_type: 'Issue', customized_id: id,
                                 custom_field_id: field_id).pluck(:value)]
  end
end
companies = Issue.where(parent_id: item_id).order(:id).pluck(:id)
payments = Issue.where(parent_id: companies).order(:id).pluck(:id)
puts "Numbering on parent: #{read_fields.call(item_id).inspect}"
puts "Companies #{companies.length} / payments #{payments.length} under NEW item"
(companies + payments).each do |child_id|
  puts "  Child ##{child_id}: #{read_fields.call(child_id).inspect}"
end
puts 'Read-only diagnosis completed: NO records updated.'
