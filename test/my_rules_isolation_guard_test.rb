# frozen_string_literal: true

require_relative 'test_helper'

# Standalone checks for the READ COMMITTED guard. The server is replaced by a
# recording fake; the isolation behaviour itself was measured on a real InnoDB
# server (see docs/CONCURRENCY_TEST_AR.md), which a stub cannot prove.
class IsolationGuardTest < Minitest::Test
  G = RedmineMyRules::Services::IsolationGuard

  class FakeConnection
    attr_reader :sql, :disconnected
    attr_writer :open, :fail_set_back

    def initialize(adapter: 'Mysql2', level: 'REPEATABLE-READ', log_bin: 0, binlog_format: 'ROW', first_level_query_fails: false)
      @adapter = adapter
      @level = level
      @log_bin = log_bin
      @binlog_format = binlog_format
      @first_fails = first_level_query_fails
      @sql = []
      @open = false
      @fail_set_back = false
      @disconnected = false
    end

    def adapter_name; @adapter; end
    def transaction_open?; @open; end

    def select_value(query)
      case query
      when 'SELECT @@transaction_isolation'
        raise 'unknown variable' if @first_fails
        @level
      when 'SELECT @@tx_isolation' then @level
      when 'SELECT @@log_bin' then @log_bin
      when 'SELECT @@binlog_format' then @binlog_format
      end
    end

    def execute(statement)
      @sql << statement
      raise 'boom' if @fail_set_back && statement.end_with?('REPEATABLE READ')
    end

    def disconnect!; @disconnected = true; end
  end

  def setup
    reset_settings!
    @meta = G.singleton_class
    @original_connection = G.method(:connection)
    G.instance_variable_set(:@advised, nil)
  end

  def teardown
    @meta.send(:define_method, :connection, @original_connection)
    G.instance_variable_set(:@advised, nil)
  end

  def use(connection)
    @meta.send(:define_method, :connection) { connection }
    connection
  end

  def enable!
    Setting.plugin_redmine_amanat_migration = { 'budget_read_committed' => '1' }
  end

  SET_RC = 'SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED'
  SET_RR = 'SET SESSION TRANSACTION ISOLATION LEVEL REPEATABLE READ'

  def test_disabled_by_default_runs_the_block_and_touches_nothing
    conn = use(FakeConnection.new)
    assert_equal :ran, G.call(context: 't') { :ran }
    assert_empty conn.sql
  end

  def test_applies_read_committed_and_restores_the_previous_level
    enable!
    conn = use(FakeConnection.new)
    assert_equal :ran, G.call(context: 't') { conn.sql << :inside; :ran }
    assert_equal [SET_RC, :inside, SET_RR], conn.sql
  end

  def test_restores_even_when_the_block_raises
    enable!
    conn = use(FakeConnection.new)
    assert_raises(ArgumentError) { G.call(context: 't') { raise ArgumentError } }
    assert_equal [SET_RC, SET_RR], conn.sql
  end

  def test_already_read_committed_changes_nothing
    enable!
    conn = use(FakeConnection.new(level: 'READ-COMMITTED'))
    assert_equal :ran, G.call(context: 't') { :ran }
    assert_empty conn.sql
  end

  def test_never_changes_the_level_inside_an_open_transaction
    enable!
    conn = use(FakeConnection.new)
    conn.open = true
    assert_equal :ran, G.call(context: 't') { :ran }
    assert_empty conn.sql
  end

  def test_other_adapters_are_left_alone
    enable!
    conn = use(FakeConnection.new(adapter: 'PostgreSQL'))
    assert_equal :ran, G.call(context: 't') { :ran }
    assert_empty conn.sql
  end

  def test_mariadb_adapter_is_treated_as_mysql_family
    enable!
    conn = use(FakeConnection.new(adapter: 'Trilogy-MariaDB'))
    G.call(context: 't') { :ran }
    assert_equal [SET_RC, SET_RR], conn.sql
  end

  def test_statement_binlog_skips_the_change_but_still_runs_the_block
    enable!
    conn = use(FakeConnection.new(log_bin: 1, binlog_format: 'STATEMENT'))
    assert_equal :ran, G.call(context: 't') { :ran }
    assert_empty conn.sql
    assert_match(/binlog_format=STATEMENT/, Rails::LOG.string)
  end

  def test_row_binlog_is_allowed
    enable!
    conn = use(FakeConnection.new(log_bin: 1, binlog_format: 'ROW'))
    G.call(context: 't') { :ran }
    assert_equal [SET_RC, SET_RR], conn.sql
  end

  def test_older_servers_expose_tx_isolation_instead
    enable!
    conn = use(FakeConnection.new(first_level_query_fails: true))
    G.call(context: 't') { :ran }
    assert_equal [SET_RC, SET_RR], conn.sql
  end

  def test_failed_restore_drops_the_connection_instead_of_reusing_it
    enable!
    conn = use(FakeConnection.new)
    conn.fail_set_back = true
    assert_equal :ran, G.call(context: 't') { :ran }
    assert conn.disconnected
  end

  def test_advice_warns_once_under_repeatable_read_and_never_when_enabled
    use(FakeConnection.new)
    G.advise_once
    G.advise_once
    assert_equal 1, Rails::LOG.string.scan('REPEATABLE READ and budget_read_committed is off').size

    G.instance_variable_set(:@advised, nil)
    enable!
    before = Rails::LOG.string.size
    G.advise_once
    assert_equal before, Rails::LOG.string.size, 'no advice once the guard is enabled'
  end

  def test_advice_never_raises_without_a_database
    @meta.send(:define_method, :connection) { raise 'no database' }
    assert_nil G.advise_once
  end
end
