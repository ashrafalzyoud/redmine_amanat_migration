# frozen_string_literal: true

require_relative 'test_helper'
require 'tmpdir'

# Standalone checks for the extended rule performance monitor.
class PerformanceMonitorTest < Minitest::Test
  M = RedmineMyRules::Services::PerformanceMonitor

  def use_directory(dir)
    M.singleton_class.send(:define_method, :directory) { Pathname.new(dir) }
  end

  def setup
    require 'pathname'
    @original_directory ||= M.method(:directory) if M.respond_to?(:directory)
    @tmp = Dir.mktmpdir
    use_directory(@tmp)
    reset_settings!
    Setting.plugin_redmine_amanat_migration = { 'performance_monitor' => '1' }
    M.instance_variable_set(:@rows, {})
    M.instance_variable_set(:@scopes, {})
    M.instance_variable_set(:@slow, [])
    M.instance_variable_set(:@last_flush, Process.clock_gettime(Process::CLOCK_MONOTONIC) + 10_000)
  end

  def teardown
    FileUtils.rm_rf(@tmp)
  end

  def test_records_queries_locks_and_scopes
    M.record('r1', 40, true, queries: 7, sql_ms: 12, scopes: %w[project:1 tracker:5])
    M.record('r1', 60, false, queries: 3, sql_ms: 8, lock_error: true, scopes: %w[project:1])
    report = M.report
    row = report[:rows]['r1']
    assert_equal 2, row[:count]
    assert_equal 1, row[:failures]
    assert_equal 1, row[:lock_errors]
    assert_equal 10, row[:queries]
    assert_equal 7, row[:max_queries]
    assert_equal 60, row[:max_ms]
    assert_equal 2, report[:scopes]['project:1'][:count]
    assert_equal 1, report[:scopes]['tracker:5'][:count]
  end

  def test_slow_query_is_attributed_and_literals_stripped
    M.record('r2', 500, true, slowest: { ms: 450, sql: "SELECT * FROM custom_values WHERE value = 'secret 123' AND id = 42" })
    slow = M.report[:slow]
    assert_equal 1, slow.size
    assert_equal 'r2', slow.first[:rule]
    refute_match(/secret|42/, slow.first[:sql])
  end

  def test_fast_queries_are_not_kept
    M.record('r3', 10, true, slowest: { ms: 5, sql: 'SELECT 1' })
    assert_empty M.report[:slow]
  end

  def test_disabled_monitor_records_nothing
    Setting.plugin_redmine_amanat_migration = { 'performance_monitor' => '0' }
    M.record('r4', 10, true)
    assert_empty M.report[:rows]
    assert_nil M.start
  end

  def test_legacy_flat_files_are_still_read
    File.write(File.join(@tmp, '99999.json'), JSON.generate('old' => { 'count' => 2, 'failures' => 0, 'total_ms' => 30, 'max_ms' => 20 }))
    row = M.report[:rows]['old']
    assert_equal 2, row[:count]
    assert_equal 0, row[:queries]
  end

  def test_compare_reports_percentage_change
    before = { 'a' => { count: 2, total_ms: 100 }, 'gone' => { count: 1, total_ms: 5 } }
    after = { 'a' => { 'count' => 2, 'total_ms' => 50 } }
    result = M.compare(before, after)
    assert_equal [['a', 50.0, 25.0, -50.0]], result
  end

  def test_compare_metrics_covers_time_queries_and_sql_time
    before = { 'a' => { count: 2, total_ms: 100, queries: 40, sql_ms: 60 } }
    after = { 'a' => { 'count' => 2, 'total_ms' => 50, 'queries' => 10, 'sql_ms' => 20 } }
    name, values = M.compare_metrics(before, after).first
    assert_equal 'a', name
    assert_equal [50.0, 25.0, -50.0], values[:time]
    assert_equal [20.0, 5.0, -75.0], values[:queries]
    assert_equal [30.0, 10.0, -66.7], values[:sql_ms]
  end

  def test_compare_metrics_has_no_percentage_without_a_baseline_value
    values = M.compare_metrics({ 'a' => { count: 1, total_ms: 0, queries: 0, sql_ms: 0 } },
                               { 'a' => { count: 1, total_ms: 5, queries: 3, sql_ms: 2 } }).first.last
    assert_nil values[:time][2]
  end

  def test_memory_comparison_uses_the_total_over_workers
    result = M.compare_memory({ '1' => 100_000, '2' => 100_000 }, { '1' => 150_000, '2' => 150_000, '3' => 0 })
    assert_equal 2, result[:before][:workers]
    assert_equal 300_000, result[:after][:total_kb]
    assert_equal 150_000, result[:after][:max_kb]
    assert_equal 50.0, result[:pct]
    assert_nil M.compare_memory(nil, { '1' => 5 })[:pct]
  end

  def test_whole_save_is_recorded_as_one_row_with_every_query_of_the_save
    M.start_save
    token = Thread.current[:amanat_perf_save]
    token[:queries] += 7
    token[:sql_ms] += 12
    M.finish_save(nil, true)
    row = M.report[:rows][M::SAVE_ROW]
    assert_equal 1, row[:count]
    assert_equal 7, row[:queries]
    assert_equal 12, row[:sql_ms]
    assert_nil Thread.current[:amanat_perf_save]
  end

  def test_a_failed_save_counts_as_a_failure
    M.start_save
    M.finish_save(nil, false)
    assert_equal 1, M.report[:rows][M::SAVE_ROW][:failures]
  end

  def test_whole_save_is_off_when_monitoring_is_off
    Setting.plugin_redmine_amanat_migration = { 'performance_monitor' => '0' }
    assert_nil M.start_save
    assert_nil M.finish_save(nil, true)
    assert_empty M.report[:rows]
  end

  def test_lock_error_pattern
    assert_match M::LOCK_ERROR, 'Mysql2::Error: Deadlock found when trying to get lock'
    assert_match M::LOCK_ERROR, 'Lock wait timeout exceeded'
    refute_match M::LOCK_ERROR, 'undefined method'
  end

  def test_normalize_sql_truncates
    assert_operator M.normalize_sql('SELECT ' + ('a' * 1000)).length, :<=, 300
  end
end
