# frozen_string_literal: true

require_relative 'test_helper'

class DeadlockRetryTest < Minitest::Test
  R = RedmineMyRules::Services::DeadlockRetry

  unless defined?(::ActiveRecord::Deadlocked)
    module ::ActiveRecord
      class Deadlocked < StandardError; end
      class LockWaitTimeout < StandardError; end
    end
  end

  def setup
    reset_settings!
    @open = false
    open_flag = -> { @open }
    @meta = R.singleton_class
    @orig_open = R.method(:transaction_open?)
    @orig_delay = R.method(:delay)
    @meta.send(:define_method, :transaction_open?) { open_flag.call }
    @meta.send(:define_method, :delay) { |_attempt| 0 }
    @meta.send(:define_method, :sleep) { |_n| nil }
  end

  def teardown
    @meta.send(:define_method, :transaction_open?, @orig_open)
    @meta.send(:define_method, :delay, @orig_delay)
    @meta.send(:remove_method, :sleep)
  end

  def enable!
    Setting.plugin_redmine_amanat_migration = { 'deadlock_retry' => '1' }
  end

  def test_disabled_by_default_and_raises_immediately
    calls = 0
    assert_raises(ActiveRecord::Deadlocked) { R.call(context: 't') { calls += 1; raise ActiveRecord::Deadlocked } }
    assert_equal 1, calls
  end

  def test_retries_then_succeeds
    enable!
    calls = 0
    result = R.call(context: 't') { calls += 1; raise ActiveRecord::Deadlocked if calls < 3; :ok }
    assert_equal :ok, result
    assert_equal 3, calls
  end

  def test_gives_up_after_max_retries
    enable!
    calls = 0
    assert_raises(ActiveRecord::Deadlocked) { R.call(context: 't') { calls += 1; raise ActiveRecord::Deadlocked } }
    assert_equal R::MAX_RETRIES + 1, calls
  end

  def test_never_retries_inside_an_open_transaction
    enable!
    @open = true
    calls = 0
    assert_raises(ActiveRecord::Deadlocked) { R.call(context: 't') { calls += 1; raise ActiveRecord::Deadlocked } }
    assert_equal 1, calls
  end

  def test_other_errors_are_not_retried
    enable!
    calls = 0
    assert_raises(ArgumentError) { R.call(context: 't') { calls += 1; raise ArgumentError } }
    assert_equal 1, calls
  end

  def test_lock_wait_timeout_counts_as_retryable
    assert R.deadlock?(ActiveRecord::LockWaitTimeout.new)
    refute R.deadlock?(RuntimeError.new)
  end
end
