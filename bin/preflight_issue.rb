# Read-only staging validation. Run: RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/preflight_issue.rb ISSUE_ID
require 'json'
id = Integer(ARGV.fetch(0))
admin = User.where(admin: true).first
abort('No admin user is available') unless admin
engine = RedmineAmanatMigration::Engine.new(issue_id: id, user: admin).prepare!
puts JSON.pretty_generate(engine.summary)
