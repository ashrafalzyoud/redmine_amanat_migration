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
      def pluck(*cols); cols.size == 1 ? @rows.map { |r| r[cols.first] } : @rows.map { |r| cols.map { |c| r[c] } }; end
    end
  end

  def setup
    @had = Object.const_defined?('CustomWorkflow')
    Object.send(:remove_const, 'CustomWorkflow') if @had
    C.instance_variable_set(:@warned, nil)
    FakeCustomWorkflow.explode = false
    reset_settings!
    C.reset_cache!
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

  def test_field_overlap_finds_old_scripts_that_write_financial_fields_under_other_names
    install([{ name: 'old tender sum', active: true, script: "issue.custom_field_values = { '68' => '5' }" },
             { name: 'unrelated', active: true, script: 'issue.subject = "x"' },
             { name: 'big number', active: true, script: 'x = 1680' },
             { name: 'inactive', active: false, script: 'custom_field_value(68)' }],
            columns: %w[id name active script])
    result = C.field_overlaps
    assert_equal ['old tender sum'], result.map { |row| row[:name] }
    assert_equal [68], result.first[:fields]
  end

  def test_field_overlap_skips_rules_already_reported_by_name_and_missing_plugin
    assert_equal [], C.field_overlaps
    install([{ name: a_real_rule_name, active: true, script: 'custom_field_value(68)' }], columns: %w[id name active script])
    assert_equal [], C.field_overlaps
  end

  def test_field_overlap_needs_the_script_column
    install([{ name: 'x', active: true }])
    assert_equal [], C.field_overlaps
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

class DuplicateRuleSkipPolicyTest < DuplicateRuleCheckTest
  # Reuse the fake CustomWorkflow helpers, not the parent's tests.
  DuplicateRuleCheckTest.instance_methods(false).grep(/\Atest_/).each { |name| undef_method(name) }

  def setup
    super
    reset_settings!
    C.reset_cache!
  end

  def teardown
    C.reset_cache!
    super
  end

  def policy!(value)
    Setting.plugin_redmine_amanat_migration = { 'duplicate_rule_policy' => value }
    RedmineMyRules::Configuration.send(:memo)
  end

  def test_default_policy_never_skips
    install([{ name: a_real_rule_name, active: true }])
    refute C.skip?(a_real_rule_name)
    assert_equal 'warn', C.policy
  end

  def test_skip_policy_skips_only_rules_active_in_custom_workflows
    policy!('skip_my_rules')
    install([{ name: " #{a_real_rule_name} ", active: true }, { name: 'other', active: false }])
    assert C.skip?(a_real_rule_name)
    refute C.skip?('a rule custom workflows does not have')
  end

  def test_inactive_custom_workflow_does_not_cause_a_skip
    policy!('skip_my_rules')
    install([{ name: a_real_rule_name, active: false }])
    refute C.skip?(a_real_rule_name)
  end

  def test_skip_policy_without_the_plugin_installed_skips_nothing
    policy!('skip_my_rules')
    refute C.skip?(a_real_rule_name)
  end

  def test_database_errors_never_skip_a_rule
    policy!('skip_my_rules')
    install([])
    original = FakeCustomWorkflow.method(:where)
    FakeCustomWorkflow.singleton_class.send(:define_method, :where) { |**| raise 'db down' }
    refute C.skip?(a_real_rule_name)
  ensure
    FakeCustomWorkflow.singleton_class.send(:define_method, :where, original) if original
  end

  def test_v2_suffix_counts_as_the_same_rule
    policy!('skip_my_rules')
    install([{ name: "#{a_real_rule_name} v2", active: true }])
    assert C.skip?(a_real_rule_name)
  end

  def test_alias_and_watcher_names_map_to_my_rules
    policy!('skip_my_rules')
    install([{ name: 'مسدد عطاء جديد', active: true }, { name: 'watcher fixed v2', active: true }])
    assert C.skip?('طريقة احتساب مسدد العطاءات')
    assert C.skip?('الحالة والمحال اليه النهائي')
    assert C.skip?('الحالة والمحال إليه النهائي للمشتريات')
    refute C.skip?('طريقة مرفوع تسديد عطاءات')
  end

  def test_project_scoped_workflow_skips_only_its_projects
    policy!('skip_my_rules')
    install([{ name: a_real_rule_name, active: true }])
    C.reset_cache!
    index = { C.normalize(a_real_rule_name) => { all: false, ids: Set.new([5]) } }
    C.stub(:scope_index, index) do
      assert C.skip?(a_real_rule_name, 5)
      refute C.skip?(a_real_rule_name, 6)
      assert C.skip?(a_real_rule_name)
    end
  end

  def test_workflow_for_all_projects_skips_every_project
    policy!('skip_my_rules')
    index = { C.normalize(a_real_rule_name) => { all: true, ids: Set.new } }
    C.stub(:scope_index, index) { assert C.skip?(a_real_rule_name, 99) }
  end
end
