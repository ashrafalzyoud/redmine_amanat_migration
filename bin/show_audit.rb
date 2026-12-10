# Read-only audit report: RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/show_audit.rb ORIGINAL_ISSUE_ID
id = Integer(ARGV.fetch(0))
conn = ActiveRecord::Base.connection
quoted = conn.quote(id)
report = conn.select_value("SELECT report_json FROM amanat_migration_runs WHERE source_issue_id=#{quoted}")
abort('No migration found') if report.nil?
puts report
