# frozen_string_literal: true

require_relative 'test_helper'

# Standalone checks for the shared annual-allocation calculation used by the
# item (001) and trust (002) scripts. DB access is replaced with small stubs.
class BudgetBalanceTest < Minitest::Test
  B = RedmineMyRules::Services::BudgetBalance
  C = RedmineMyRules::Configuration
  SUM = RedmineMyRules::Services::CustomValueSum

  Row = Struct.new(:custom_field_id, :value)

  unless defined?(::Issue)
    class ::Issue
      def self.connection; @connection ||= Struct.new(:x) { def transaction_open?; true; end }.new; end
      def self.lock; self; end
      def self.find(id); id; end
    end
  end

  unless defined?(::CustomValue)
    class ::CustomValue
      class << self
        attr_accessor :rows
        def where(*); self; end
        def lock; self; end
        def to_a; rows; end
      end
    end
  end

  class FakeIssue
    attr_reader :tracker_id
    def initialize(new_record:, amount:, was: nil, tracker_id:)
      @new_record = new_record
      @amount = amount
      @was = was
      @tracker_id = tracker_id
    end

    def new_record?; @new_record; end
    def custom_field_value(_id); @amount; end
    def custom_value_for(_id); Struct.new(:value_was).new(@was); end
    def project; Struct.new(:x) { def module_enabled?(_n); true; end }.new; end
    def project_id_changed?; false; end
    def tracker_id_changed?; false; end
    def parent_id_changed?; false; end
  end

  class FakePosition
    attr_reader :id
    def initialize(values, type)
      @values = values
      @type = type
      @id = 7
    end

    def custom_field_value(field_id); field_id == 448 ? @type : @values[field_id]; end
  end

  def setup
    reset_settings!
    @observed = C.tender_field_id(:observed)
    @reserve = C.id(:fields, :reserve_amount)
    @tracker = C.tender_tracker_ids(:settlement).first
    @sum_calls = 0
  end

  def with_sum(value)
    meta = SUM.singleton_class
    original = SUM.method(:call)
    calls = ->() { @sum_calls += 1 }
    meta.send(:define_method, :call) { |scope:, field_id:| calls.call; value }
    yield
  ensure
    meta.send(:define_method, :call, original)
  end

  def enable_cache!
    Setting.plugin_redmine_amanat_migration = { 'cached_budget_validation' => '1' }
  end

  def position(budget:)
    FakePosition.new({ @reserve => budget }, @tracker)
  end

  def evaluate(issue, pos)
    B.evaluate(issue: issue, position: pos, observed_field: @observed, fallback_scope: :scope)
  end

  def test_new_item_within_budget_uses_summed_fallback_by_default
    issue = FakeIssue.new(new_record: true, amount: '100', tracker_id: @tracker)
    with_sum(BigDecimal('850')) do
      result = evaluate(issue, position(budget: '1000'))
      assert_equal BigDecimal('950'), result.projected
      assert_equal BigDecimal('50'), result.remainder
      refute result.over
      refute result.cached
    end
    assert_equal 1, @sum_calls
  end

  def test_update_replaces_old_amount_and_detects_overrun
    issue = FakeIssue.new(new_record: false, amount: '300', was: '100', tracker_id: @tracker)
    with_sum(BigDecimal('850')) do
      result = evaluate(issue, position(budget: '1000'))
      assert_equal BigDecimal('1050'), result.projected
      assert result.over
      assert_equal BigDecimal('-50'), result.remainder
      assert_equal BigDecimal('-50'), result.overrun
    end
  end

  def test_missing_position_means_zero_budget
    issue = FakeIssue.new(new_record: true, amount: '5', tracker_id: @tracker)
    with_sum(BigDecimal('0')) do
      result = evaluate(issue, nil)
      assert_equal BigDecimal('0'), result.budget
      assert result.over
    end
  end

  def test_decimal_arithmetic_is_exact
    issue = FakeIssue.new(new_record: true, amount: '0.1', tracker_id: @tracker)
    with_sum(BigDecimal('0.2')) do
      result = evaluate(issue, position(budget: '0.3'))
      assert_equal BigDecimal('0.3'), result.projected
      refute result.over, '0.1 + 0.2 must not exceed a 0.3 allocation'
    end
  end

  def test_cached_balance_skips_the_full_sum
    enable_cache!
    ::CustomValue.rows = [Row.new(456, '400'), Row.new(468, '600'), Row.new(@reserve, '1000')]
    issue = FakeIssue.new(new_record: true, amount: '100', tracker_id: @tracker)
    with_sum(BigDecimal('999999')) do
      result = evaluate(issue, position(budget: '1000'))
      assert result.cached
      assert_equal BigDecimal('500'), result.projected
      assert_equal BigDecimal('500'), result.remainder
    end
    assert_equal 0, @sum_calls, 'the cached path must not re-sum every purchase request'
    assert issue.instance_variable_get(:@redmine_cached_budget_used)
  end

  def test_inconsistent_cached_balance_falls_back_to_the_sum
    enable_cache!
    ::CustomValue.rows = [Row.new(456, '400'), Row.new(468, '500'), Row.new(@reserve, '1000')]
    issue = FakeIssue.new(new_record: true, amount: '100', tracker_id: @tracker)
    with_sum(BigDecimal('400')) do
      result = evaluate(issue, position(budget: '1000'))
      refute result.cached
      assert_equal BigDecimal('500'), result.projected
    end
    assert_equal 1, @sum_calls
  end

  def test_position_lock_is_taken_only_when_enabled
    locked = []
    issue_class = ::Issue
    original = issue_class.method(:find)
    issue_class.singleton_class.send(:define_method, :find) { |id| locked << id; id }
    issue = FakeIssue.new(new_record: true, amount: '1', tracker_id: @tracker)
    with_sum(BigDecimal('0')) { evaluate(issue, position(budget: '10')) }
    assert_empty locked, 'lock must be off by default'
    Setting.plugin_redmine_amanat_migration = { 'budget_position_lock' => '1' }
    with_sum(BigDecimal('0')) { evaluate(issue, position(budget: '10')) }
    assert_equal [7], locked
    with_sum(BigDecimal('0')) { evaluate(issue, nil) }
    assert_equal [7], locked, 'no position means nothing to lock'
  ensure
    issue_class.singleton_class.send(:define_method, :find, original)
  end

  def test_chain_lock_takes_reserve_then_position_and_only_when_enabled
    locked = []
    issue_class = ::Issue
    original = issue_class.method(:find)
    issue_class.singleton_class.send(:define_method, :find) { |id| locked << id; id }
    reserve = Struct.new(:id).new(9)
    refute B.lock_chain(position(budget: '10'), reserve), 'off by default'
    assert_empty locked
    Setting.plugin_redmine_amanat_migration = { 'budget_position_lock' => '1' }
    assert B.lock_chain(position(budget: '10'), reserve)
    assert_equal [9, 7], locked, 'reserve first, then position'
    locked.clear
    assert B.lock_chain(position(budget: '10'), nil)
    assert_equal [7], locked
    refute B.lock_chain(nil, reserve)
  ensure
    issue_class.singleton_class.send(:define_method, :find, original)
  end

  def test_locked_row_replaces_the_copy_loaded_before_the_lock
    # The allocation may be edited while this request waits for the row lock:
    # the check must use the locked row's budget, not the stale in-memory copy.
    Setting.plugin_redmine_amanat_migration = { 'budget_position_lock' => '1' }
    fresh = position(budget: '500')
    issue_class = ::Issue
    original = issue_class.method(:find)
    issue_class.singleton_class.send(:define_method, :find) { |_id| fresh }
    issue = FakeIssue.new(new_record: true, amount: '100', tracker_id: @tracker)
    with_sum(BigDecimal('450')) do
      result = evaluate(issue, position(budget: '1000'))
      assert_equal BigDecimal('500'), result.budget
      assert result.over, '550 exceeds the freshly locked 500 allocation even though the stale copy said 1000'
    end
  ensure
    issue_class.singleton_class.send(:define_method, :find, original)
  end

  def test_plain_never_uses_scientific_notation
    assert_equal '1500000.0', B.plain(BigDecimal('1500000'))
    assert_equal '-50.0', B.plain(BigDecimal('-50'))
    assert_equal '0.0', B.plain(nil)
    refute_match(/e/i, B.plain('12345678.125'))
  end
end
