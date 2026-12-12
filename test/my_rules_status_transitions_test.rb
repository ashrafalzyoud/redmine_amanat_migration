# frozen_string_literal: true

require_relative 'test_helper'

# Which status moves force the paid total to be rebuilt, and the
# apply-once guarantee of the delta path.
class StatusTransitionsTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh
  C = RedmineMyRules::Configuration
  Payment = Struct.new(:status_id, :status_id_before_last_save)

  def setup
    reset_settings!
    @paid = C.id(:statuses, :paid)
    @other = @paid + 1000
    @other2 = @paid + 2000
  end

  def involved?(now, before)
    R.paid_status_involved?(Payment.new(now, before))
  end

  def test_entering_paid_rebuilds_the_paid_total
    assert involved?(@paid, @other)
  end

  def test_leaving_paid_to_another_status_rebuilds_it
    assert involved?(@other, @paid)
  end

  def test_cancelling_a_paid_payment_rebuilds_it
    assert involved?(@other2, @paid)
  end

  def test_reopening_from_cancelled_does_not_touch_the_paid_total
    refute involved?(@other, @other2)
  end

  def test_creating_a_payment_directly_as_paid_counts
    assert involved?(@paid, 0)
  end

  def test_creating_a_payment_in_another_status_does_not
    refute involved?(@other, 0)
  end

  def test_a_payment_without_history_is_judged_by_its_current_status
    assert R.paid_status_involved?(Struct.new(:status_id).new(@paid))
    refute R.paid_status_involved?(Struct.new(:status_id).new(@other))
  end

  def test_a_forced_rebuild_always_includes_the_paid_total
    issue = Payment.new(@other, @other2)
    refute R.paid_status_involved?(issue)
    issue.instance_variable_set(:@redmine_my_rules_force_paid, true)
    assert R.paid_status_involved?(issue)
  end
end

class DeltaAppliedOnceTest < Minitest::Test
  D = RedmineMyRules::Services::FinancialDelta
  Rec = Struct.new(:id, :parent_id)

  def test_a_context_already_applied_is_not_applied_again
    issue = Object.new
    context = { position_id: 1, reserve_id: 2, parent_id: 9, applied: true, fields: {}, before: {} }
    issue.instance_variable_set(D::IVAR, context)
    issue.define_singleton_method(:parent_id) { 9 }
    position = Rec.new(1, 2)
    reserve = Rec.new(2, nil)
    assert_equal true, D.apply(issue, position, reserve)
  end

  def test_source_marks_the_context_as_applied_after_writing
    source = File.read(File.expand_path('../lib/redmine_my_rules/services/financial_delta.rb', __dir__))
    assert_match(/context\[:applied\] = true/, source)
    assert_operator source.index('context[:applied] = true'), :>, source.index('write(reserve.id, reserve_updates)')
  end
end

# The delta is only a shortcut for an unchanged item. Creating an item or
# changing its status, tracker, parent, project, completion or budget key must
# fall back to the authoritative rebuild (capture returns nil).
class DeltaFallsBackTest < Minitest::Test
  D = RedmineMyRules::Services::FinancialDelta

  class FakeConnection
    def transaction_open? = true
  end

  class FakeIssueClass
    def self.connection = FakeConnection.new
  end

  class FakeProject
    def module_enabled?(_name) = true
    def id = 1
  end

  class FakeIssue
    attr_accessor :persisted, :changed
    def initialize(persisted: true, changed: [])
      @persisted = persisted
      @changed = changed
    end

    def persisted? = @persisted
    def project = FakeProject.new
    def tracker_id = 128
    def parent_id = 5
    %w[project_id tracker_id parent_id status_id done_ratio].each do |key|
      define_method("#{key}_changed?") { @changed.include?(key) }
    end
  end

  def setup
    reset_settings!
    @had_issue = Object.const_defined?(:Issue)
    @old = Object.const_get(:Issue) if @had_issue
    Object.send(:remove_const, :Issue) if @had_issue
    Object.const_set(:Issue, FakeIssueClass)
    Setting.plugin_redmine_amanat_migration = { 'financial_delta_updates' => '1' }
  end

  def teardown
    Object.send(:remove_const, :Issue)
    Object.const_set(:Issue, @old) if @had_issue
  end

  def test_disabled_option_never_captures
    Setting.plugin_redmine_amanat_migration = { 'financial_delta_updates' => '0' }
    assert_nil D.capture(FakeIssue.new)
  end

  def test_a_new_issue_is_rebuilt_not_applied_as_a_delta
    assert_nil D.capture(FakeIssue.new(persisted: false))
  end

  %w[status_id tracker_id parent_id project_id done_ratio].each do |key|
    define_method("test_a_change_of_#{key}_is_rebuilt_not_applied_as_a_delta") do
      assert_nil D.capture(FakeIssue.new(changed: [key]))
    end
  end

  def test_apply_refuses_when_the_save_changed_the_status
    issue = FakeIssue.new
    issue.define_singleton_method(:saved_change_to_status_id?) { true }
    %w[project_id tracker_id parent_id done_ratio].each { |key| issue.define_singleton_method("saved_change_to_#{key}?") { false } }
    issue.instance_variable_set(D::IVAR, { position_id: 1, reserve_id: 2, parent_id: 5, fields: {}, before: {} })
    position = Struct.new(:id, :parent_id).new(1, 2)
    reserve = Struct.new(:id, :parent_id).new(2, nil)
    assert_equal false, D.apply(issue, position, reserve)
  end
end
