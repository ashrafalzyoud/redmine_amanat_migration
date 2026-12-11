# frozen_string_literal: true
require 'json'

# Stored copy of PerformanceMonitor.report so performance can be compared
# before and after a change, and kept as history. Holds no financial data.
class AmanatPerformanceSnapshot < ActiveRecord::Base
  self.table_name = 'amanat_performance_snapshots'
  MAX_KEPT = 200

  validates :label, presence: true, length: { maximum: 100 }

  def self.capture!(label)
    report = RedmineMyRules::Services::PerformanceMonitor.report
    row = create!(label: label.to_s.strip[0, 100].presence || 'snapshot', captured_at: Time.now.utc,
                  payload: JSON.generate(report))
    stale = order(id: :desc).offset(MAX_KEPT).pluck(:id)
    where(id: stale).delete_all if stale.any?
    row
  end

  def data
    @data ||= JSON.parse(payload)
  rescue JSON::ParserError
    { 'rows' => {}, 'scopes' => {}, 'slow' => [], 'memory' => {} }
  end

  def rows
    data['rows'] || {}
  end
end
