# frozen_string_literal: true
class AmanatPerformanceController < ApplicationController
  before_action :require_admin
  Monitor = RedmineMyRules::Services::PerformanceMonitor

  def index
    report = Monitor.report
    @rows = report[:rows].sort_by { |_name, row| -row[:total_ms] }
    @slow = report[:slow]
    @memory = report[:memory]
    @projects = top_scopes(report[:scopes], 'project:')
    @trackers = top_scopes(report[:scopes], 'tracker:')
    @alert_ms = Monitor.alert_ms
    @locks = Monitor.db_lock_snapshot
    @snapshots = table_ready? ? AmanatPerformanceSnapshot.order(id: :desc).limit(30).to_a : []
    baseline = @snapshots.find { |snap| snap.id == params[:baseline_id].to_i }
    @baseline = baseline
    @comparison = baseline ? Monitor.compare_metrics(baseline.rows, report[:rows]) : []
    @memory_comparison = baseline ? Monitor.compare_memory(baseline.data['memory'], report[:memory]) : nil
  end

  def snapshot
    AmanatPerformanceSnapshot.capture!(params[:label])
    flash[:notice] = 'تم حفظ لقطة الأداء.'
    redirect_to amanat_performance_path
  end

  private

  def table_ready?
    AmanatPerformanceSnapshot.table_exists?
  end

  def top_scopes(scopes, prefix)
    scopes.select { |key, _| key.start_with?(prefix) }
          .map { |key, row| [key.delete_prefix(prefix), row] }
          .sort_by { |_id, row| -row[:total_ms] }.first(15)
  end
end
