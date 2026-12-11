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

  def test_lock_error_pattern
    assert_match M::LOCK_ERROR, 'Mysql2::Error: Deadlock found when trying to get lock'
    assert_match M::LOCK_ERROR, 'Lock wait timeout exceeded'
    refute_match M::LOCK_ERROR, 'undefined method'
  end

  def test_normalize_sql_truncates
    assert_operator M.normalize_sql('SELECT ' + ('a' * 1000)).length, :<=, 300
  end
end
