# Read-only scan of potential purchase-request/link tables. Does not modify any data.
# RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_issue_links.rb
conn = ActiveRecord::Base.connection
conn.data_sources.sort.each do |table|
  next unless table.match?(/purchase|procure|order|request|requisition|issue_link/i)
  columns = conn.columns(table).map(&:name)
  puts "#{table}: #{columns.join(', ')}"
end
puts 'Note: not all purchase-request associations include those words. Inspect the plugin schema with your developer.'
