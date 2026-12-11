namespace :amanat do
  desc 'Report candidate indexes for financial scopes; add only with APPLY=1 on an approved test database'
  task financial_indexes: :environment do
    connection = ActiveRecord::Base.connection
    candidates = {
      issues: [[:project_id, :tracker_id, :status_id], [:parent_id, :tracker_id, :status_id]],
      custom_values: [[:customized_type, :customized_id, :custom_field_id], [:customized_type, :custom_field_id, :customized_id]]
    }
    candidates.each do |table, sets|
      sets.each_with_index do |columns, index|
        prefix = columns.map(&:to_s)
        covered = connection.indexes(table).any? { |existing| existing.columns.first(prefix.size) == prefix }
        puts "#{table} #{prefix.join(',')} #{covered ? 'covered' : 'candidate'}"
        next if covered || ENV['APPLY'] != '1'
        raise 'Only run APPLY=1 on an explicitly designated test database' unless Rails.env.test?
        connection.add_index(table, columns, name: "idx_amanat_#{table}_#{index}")
      end
    end
  end
end

namespace :amanat do
  desc 'Store a performance snapshot (LABEL=text). Needs the performance monitor enabled and migration 006'
  task performance_snapshot: :environment do
    snap = AmanatPerformanceSnapshot.capture!(ENV['LABEL'].presence || "auto #{Time.now.utc.iso8601}")
    puts "snapshot ##{snap.id} #{snap.label}"
  end
end
