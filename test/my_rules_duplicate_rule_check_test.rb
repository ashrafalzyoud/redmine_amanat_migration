# frozen_string_literal: true

require_relative 'test_helper'

class DuplicateRuleCheckTest < Minitest::Test
  C = RedmineMyRules::Services::DuplicateRuleCheck

  class FakeCustomWorkflow
    class << self
      attr_accessor :rows, :columns, :explode

      def column_names; columns; end
      def where(active:); Scope.new(rows.select { |r| r[:active] == active }); end
      def all; Scope.new(rows); end
    end

    class Scope
      def initialize(rows); @rows = rows; end
      def pluck(col); @rows.map { |r| r[col] }; end
    end
  end

  def setup
    @had = Object.const_defined?('CustomWorkflow')
    Object.send(:remove_const, 'CustomWorkflow') if @had
    C.instance_variable_set(:@warned, nil)
    FakeCustomWorkflow.explode = false
  end

  def teardown
    Object.send(:remove_const, 'CustomWorkflow') if Object.const_defined?('CustomWorkflow')
  end

  def install(rows, columns: %w[id name active])
    FakeCustomWorkflow.rows = rows
    FakeCustomWorkflow.columns = columns
    Object.const_set('CustomWorkflow', FakeCustomWorkflow)
  end

  def a_real_rule_name
    RedmineMyRules::WorkflowRunner::MANIFEST.first.fetch('name')
  end

  def test_not_installed_is_reported_without_error
    assert_equal({ status: :not_installed }, C.call)
  end

  def test_active_workflow_with_the_same_name_is_an_overlap
    install([{ name: "  #{a_real_rule_name}  ", active: true }, { name: 'unrelated', active: true }])
    result = C.call
    assert_equal :overlap, result[:status]
    assert_equal [a_real_rule_name], result[:overlaps]
    assert_equal 2, result[:active_custom_workflows]
  end

  def test_inactive_copy_is_not_a_conflict
    install([{ name: a_real_rule_name, active: false }])
    assert_equal :ok, C.call[:status]
  end

  def test_model_without_a_name_column_is_ignored
    install([{ name: a_real_rule_name, active: true }], columns: %w[id title])
    assert_equal :not_installed, C.call[:status]
  end

  def test_database_errors_become_unknown_not_exceptions
    install([])
    original = FakeCustomWorkflow.method(:where)
    FakeCustomWorkflow.singleton_class.send(:define_method, :where) { |**| raise 'db down' }
    assert_equal :unknown, C.call[:status]
  ensure
    FakeCustomWorkflow.singleton_class.send(:define_method, :where, original)
  end

  def test_boot_warning_logged_once_for_overlap_only
    install([{ name: a_real_rule_name, active: true }])
    2.times { C.warn_once }
    assert_equal 1, Rails::LOG.string.scan('will run twice per save').size
  end
end
