# frozen_string_literal: true
# Read-only reversal diagnostics.  Example:
# AMANAT_ISSUE_ID=12345 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_reversal.rb
require 'json'

id = ENV['AMANAT_ISSUE_ID'].to_s.strip
run_id = ENV['AMANAT_RUN_ID'].to_s.strip
raise 'Specify AMANAT_ISSUE_ID or AMANAT_RUN_ID' if id.empty? && run_id.empty?
raise 'ID must be numeric' unless (run_id.empty? ? id : run_id).match?(/\A\d+\z/)
conn = Issue.connection
condition = if !run_id.empty?
              "id=#{conn.quote(run_id.to_i)}"
            else
              "(source_issue_id=#{conn.quote(id.to_i)} OR new_issue_id=#{conn.quote(id.to_i)})"
            end
run = conn.select_one("SELECT * FROM #{conn.quote_table_name('amanat_migration_runs')} WHERE #{condition} ORDER BY id DESC LIMIT 1")
abort 'No active migration run found for that ID' unless run
abort 'This migration has no reversible snapshot' if run['reversal_json'].to_s.empty?
payload = JSON.parse(run['reversal_json'])
helper = RedmineAmanatMigration::Reversal.allocate
orig = payload.fetch('original_ids').map(&:to_i)
new_ids = payload.fetch('new_ids').map(&:to_i)
moved = payload.fetch('moved_ids').map(&:to_i)
ids = (orig+new_ids).uniq
now = helper.capture(affected_ids: ids, new_ids: new_ids, extra: payload.fetch('extra'))
was = payload.fetch('after')
changed = {}
normalized_was = helper.normalize_state(was, editable_ids: payload['completed_at'] ? [] : (new_ids + moved))
normalized_now = helper.normalize_state(now, editable_ids: payload['completed_at'] ? [] : (new_ids + moved))
normalized_was.each do |key, expected|
  actual = normalized_now[key]
  next if actual == expected
  changed[key] = if expected.is_a?(Array) && actual.is_a?(Array)
                   before_by_id = expected.to_h { |row| [row.fetch('id'), row] }
                   after_by_id = actual.to_h { |row| [row.fetch('id'), row] }
                   ((before_by_id.keys | after_by_id.keys).select { |entry_id| before_by_id[entry_id] != after_by_id[entry_id] }).first(25)
                 else
                   'DIFFERENT'
                 end
end
known = payload.fetch('journal_ids').map(&:to_i)
post = helper.related('journals','journalized_id',ids).select { |j| j['journalized_type']=='Issue' && !known.include?(j['id'].to_i) }
puts "Migration ##{run['id']} source=##{run['source_issue_id']} new=##{run['new_issue_id']} scenario=#{run['scenario']}"
puts "Completion baseline: #{payload['completed_at'] || 'NOT SEALED (legacy or unfinished)'}"
puts "Stored/current snapshot normalized match: #{changed.empty?}"
puts "Safe first-completion shape: #{helper.safe_initial_completion?(was,now,original_ids:orig,new_ids:new_ids,moved_ids:moved)}" unless payload['completed_at']
puts "Changed sections and record IDs: #{JSON.generate(changed)}"
puts "New Journal IDs since baseline: #{post.map { |j| j['id'] }.inspect}"
post.first(20).each do |j|
  details = helper.related('journal_details','journal_id',[j['id']])
  puts "Journal ##{j['id']} issue ##{j['journalized_id']} user ##{j['user_id']} fields: #{details.map { |d| [d['property'],d['prop_key']] }.inspect}; has_notes=#{!j['notes'].to_s.strip.empty?}"
end
puts 'READ ONLY — no changes were made.'
