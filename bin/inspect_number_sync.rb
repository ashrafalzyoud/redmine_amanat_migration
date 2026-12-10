# frozen_string_literal: true
# Read-only diagnostics. Usage from Redmine root:
#   AMANAT_ISSUE_ID=12345 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_number_sync.rb
item_id = Integer(ENV.fetch('AMANAT_ISSUE_ID'))
issue = Issue.find(item_id)
metadata = issue.send(:amanat_migration_metadata)
abort "Issue ##{item_id} is not a recorded Amanat NEW item" unless metadata
fields = RedmineAmanatMigration::FieldIds.numbers
company_ids = Issue.where(parent_id: item_id).order(:id).pluck(:id)
payment_ids = Issue.where(parent_id: company_ids).order(:id).pluck(:id)

def amanat_read_numbering(issue_id, fields)
  fields.to_h do |field_id|
    [field_id, CustomValue.where(customized_type: 'Issue', customized_id: issue_id,
                                 custom_field_id: field_id).pluck(:value)]
  end
end

expected = amanat_read_numbering(item_id, fields)
puts "Amanat new issue ##{item_id} | scenario=#{metadata.fetch('scenario_key')} | #{company_ids.length} companies, #{payment_ids.length} child payments"
puts "Numbering source: #{expected.inspect}"
puts "Actual save hook method installed: #{RedmineAmanatMigration::Hooks.instance_methods.include?(:controller_issues_edit_after_save)}"
problems = []
(company_ids + payment_ids).each do |child_id|
  actual = amanat_read_numbering(child_id, fields)
  good = actual == expected
  puts "Issue ##{child_id}: #{good ? 'OK' : 'DIFFERENT'} #{actual.inspect}"
  problems << child_id unless good
end
abort "Numbering mismatch for issues: #{problems.join(', ')}" unless problems.empty?
puts 'All new-company and new-payment numbering values match the parent item.'
