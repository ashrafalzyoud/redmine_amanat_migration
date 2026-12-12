# frozen_string_literal: true

require_relative 'test_helper'

class RuleSimulatorTest < Minitest::Test
  S = RedmineMyRules::Services::RuleSimulator
  Runner = RedmineMyRules::WorkflowRunner
  RESULT_IVAR = RedmineMyRules::Services::TenderFinancialRefresh::RESULT_IVAR

  Field = Struct.new(:id)
  Value = Struct.new(:custom_field, :value)

  class FakeIssue
    attr_reader :errors, :saved
    attr_accessor :values

    def initialize(values)
      @values = values.map { |id, v| Value.new(Field.new(id), v) }
      @errors = Struct.new(:list) { def empty? = list.empty?; def full_messages = list }.new([])
      @saved = false
    end

    def custom_field_values = @values
    def custom_field_values=(changes)
      changes.each { |id, v| @values.find { |cv| cv.custom_field.id == id.to_i }.value = v }
    end

    def save
      @saved = true
      @values.find { |cv| cv.custom_field.id == 454 }.value = '999'
      instance_variable_set(RESULT_IVAR, { status: :success, message: 'تم التحديث', details: { reserve_id: 7 } })
      true
    end
  end

  class FakeIssueClass
    class << self
      attr_accessor :issue, :rolled_back

      def transaction
        yield
      rescue ActiveRecord::Rollback
        self.rolled_back = true
      end

      def find(_id) = issue
    end
  end

  def setup
    reset_settings!
    @had_issue = Object.const_defined?(:Issue)
    Object.const_set(:Issue, FakeIssueClass) unless @had_issue
    unless Object.const_defined?(:ActiveRecord)
      Object.const_set(:ActiveRecord, Module.new)
      ActiveRecord.const_set(:Rollback, Class.new(StandardError))
      @fake_ar = true
    end
    FakeIssueClass.issue = FakeIssue.new(454 => '100', 456 => '0')
    FakeIssueClass.rolled_back = false
    @calls = []
    @orig_call = Runner.method(:call)
    calls = @calls
    Runner.define_singleton_method(:call) { |object, event, only: nil| calls << [event, only]; true }
  end

  def teardown
    Runner.define_singleton_method(:call, @orig_call)
    Object.send(:remove_const, :Issue) unless @had_issue
    Object.send(:remove_const, :ActiveRecord) if @fake_ar
  end

  def test_before_save_runs_only_the_before_rules_and_rolls_back
    outcome = S.call(issue_id: 1)
    assert_equal [['before_save', nil]], @calls
    assert outcome.ok
    assert FakeIssueClass.rolled_back
    refute FakeIssueClass.issue.saved
  end

  def test_after_save_event_runs_the_after_rules
    S.call(issue_id: 1, event: 'after_save')
    assert_equal [['after_save', nil]], @calls
  end

  def test_a_single_rule_can_be_selected
    S.call(issue_id: 1, event: 'before_save', only_rule: '001_25dcbc16')
    assert_equal [['before_save', '001_25dcbc16']], @calls
  end

  def test_full_save_saves_inside_the_transaction_and_reports_the_financial_result
    outcome = S.call(issue_id: 1, event: 'full_save')
    assert FakeIssueClass.issue.saved
    assert FakeIssueClass.rolled_back, 'a full save must still be rolled back'
    assert_equal [], @calls, 'full_save goes through issue.save, not the runner directly'
    assert_equal 'تم التحديث', outcome.message
    assert_equal({ reserve_id: 7 }, outcome.details)
    assert_equal [{ field_id: 454, before: '100', after: '999' }], outcome.changes
  end

  def test_tried_values_are_applied_before_the_run
    outcome = S.call(issue_id: 1, changes: { 456 => '5' })
    assert_equal '5', FakeIssueClass.issue.values.find { |cv| cv.custom_field.id == 456 }.value
    assert_equal [], outcome.changes.reject { |c| c[:field_id] == 456 } # only what the rules change is diffed after the tried value
  end

  def test_unknown_events_are_rejected
    assert_raises(ArgumentError) { S.call(issue_id: 1, event: 'after_destroy') }
  end

  def test_runner_only_filter_matches_by_key_or_name
    source = File.read(File.expand_path('../lib/redmine_my_rules/workflow_runner.rb', __dir__))
    assert_includes source, "next if only && ![workflow.fetch('key'), workflow.fetch('name')].include?(only.to_s)"
  end
end
