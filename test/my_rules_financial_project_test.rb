# frozen_string_literal: true

require 'erb'
require 'minitest/mock'
require_relative 'test_helper'

def Time.current = now unless Time.respond_to?(:current)

class FinancialProjectTest < Minitest::Test
  Configuration = RedmineMyRules::Configuration
  Rules = RedmineMyRules::ProjectRuleSettings
  Runner = RedmineMyRules::WorkflowRunner
  Refresh = RedmineMyRules::Services::TenderFinancialRefresh
  Calculator = RedmineMyRules::Services::FinancialPositionCalculator
  Rollups = RedmineMyRules::Rules::Rollups::FinancialRollups

  Project = Struct.new(:id, :modules) do
    def module_enabled?(name) = modules.include?(name)
  end

  Item = Struct.new(:id, :project, :tracker_id, :parent, :status_id, :priority_id) do
    def project_id = project.id
    def parent_id = parent&.id
    def subject = 'بند'
    def custom_field_value(_field_id) = nil
    def persisted? = true
    def update_column(*); end
    def reload = self
  end

  def setup
    reset_settings!
    @annual_rule = Runner::MANIFEST.find { |rule| rule.fetch('key') == '001_25dcbc16' }
    @settlement_tracker = Configuration.tender_tracker_ids(:settlement).first
  end

  def test_shared_annual_rule_runs_with_each_procurement_module
    %w[tenders advances direct_purchase shared_rules].each do |module_name|
      item = Item.new(1, Project.new(2, [module_name]), @settlement_tracker)
      assert Runner.enabled_for_workflow_name?(@annual_rule.fetch('name'), item), module_name
    end
  end

  def test_projects_without_procurement_modules_require_explicit_annual_rule_selection
    item = Item.new(1, Project.new(2, []), @settlement_tracker)
    refute Runner.enabled_for_workflow_name?(@annual_rule.fetch('name'), item)
    Rules.save(item.project_id, [@annual_rule.fetch('key')])
    assert Runner.enabled_for_workflow_name?(@annual_rule.fetch('name'), item)
    assert Refresh.refresh_trigger?(item)
  end

  def test_explicitly_disabled_rule_stays_disabled_in_a_procurement_project
    item = Item.new(1, Project.new(2, ['advances']), @settlement_tracker)
    Rules.save(item.project_id, [])
    refute Runner.enabled_for_workflow_name?(@annual_rule.fetch('name'), item)
    assert_equal :rule_disabled, Refresh.diagnose(item)[:status]
  end

  def test_diagnosis_links_settlement_in_advance_and_direct_purchase_projects
    %w[advances direct_purchase].each do |module_name|
      project = Project.new(2, [module_name])
      item = Item.new(10, project, @settlement_tracker)
      reserve = Item.new(12, project, 212)
      position = Item.new(11, project, 184, reserve)
      with_financial_records(item, position, reserve) do
        Refresh.stub(:related_issue_link_exists?, true) do
          assert_equal :linked, Refresh.diagnose(item)[:status]
        end
      end
    end
  end

  def test_advance_and_direct_purchase_saves_refresh_enclosing_position_and_reserve
    [
      [%w[advances], :advance_receipt, :advance_work_item],
      [%w[direct_purchase], :direct_purchase, nil],
      [%w[direct_purchase tenders], :direct_purchase, nil]
    ].each do |modules, tracker_key, intermediate_key|
      project = Project.new(2, modules)
      settlement = Item.new(10, project, @settlement_tracker)
      reserve = Item.new(12, project, 212)
      position = Item.new(11, project, 184, reserve)
      parent = intermediate_key ? Item.new(13, project, Configuration.id(:trackers, intermediate_key), settlement) : settlement
      issue = Item.new(14, project, Configuration.id(:trackers, tracker_key), parent, 33, 2)
      enable_family_rules(issue)
      refreshed_ids = []
      with_financial_records(settlement, position, reserve) do
        Rollups.stub(:refresh_tender_observed_for_issue, ->(*) { flunk 'Tender rollup must not run' }) do
          Calculator.stub(:call, ->(record, _rule, persist:) { refreshed_ids << record.id if persist }) do
            status = Refresh.call(issue)
            assert_equal :success, status, issue.instance_variable_get(Refresh::RESULT_IVAR)&.fetch(:message)
          end
        end
      end
      assert_equal [position.id, reserve.id], refreshed_ids
    end
  end

  def test_non_tender_child_cannot_refresh_another_project
    issue = Item.new(1, Project.new(2, ['direct_purchase']), Configuration.id(:trackers, :direct_purchase),
                     Item.new(10, Project.new(3, ['direct_purchase']), @settlement_tracker))
    assert_equal :settlement_item_missing, Refresh.call(issue)
  end

  def test_non_tender_child_gets_a_family_old_branch_rebuild_not_the_tender_one
    project = Project.new(2, ['direct_purchase'])
    issue = Item.new(1, project, Configuration.id(:trackers, :direct_purchase),
                     Item.new(10, project, @settlement_tracker))
    Setting.plugin_redmine_amanat_migration = { 'tender_company_tracker_id' => issue.tracker_id }
    Refresh.stub(:financial_position_for, nil) do
      context = Refresh.previous_membership(issue)
      assert_equal :family, context[:kind]
      assert_equal 'direct_purchase', context[:family]
      assert_equal 10, context[:item]
      refute context.key?(:tender), 'the tender-only aggregation must not apply'
    end
  end

  def test_configured_tender_payment_can_use_the_direct_purchase_tracker
    project = Project.new(2, ['tenders'])
    settlement = Item.new(10, project, @settlement_tracker)
    company = Item.new(11, project, Configuration.tender_tracker_id(:company), settlement)
    issue = Item.new(12, project, Configuration.id(:trackers, :direct_purchase), company, 33, 2)
    Setting.plugin_redmine_amanat_migration = { 'tender_payment_tracker_id' => issue.tracker_id }
    assert Refresh.refresh_trigger?(issue)
    assert_equal settlement, Refresh.send(:settlement_item_for, issue)
    assert_includes Refresh.send(:required_rollup_workflows, issue), 'طريقة احتساب مسدد العطاءات'
  end

  private

  def enable_family_rules(issue)
    applicable = Rollups.applicable_family_workflows(issue)
    workflows = Runner::MANIFEST.select { |rule| applicable.include?(rule.fetch('name')) }
    paths = workflows.flat_map { |rule| rule.fetch('events').values }
    enabled = paths.to_h { |path| [Runner.settings_path(path), '1'] }
    Setting.plugin_redmine_amanat_migration = { 'workflow_script_enabled' => enabled }
    Rules.save(issue.project_id, [@annual_rule.fetch('key')] + workflows.map { |rule| rule.fetch('key') })
  end

  def with_financial_records(settlement, position, reserve)
    position_lookup = ->(item, _trust) { assert_equal settlement.id, item.id; position }
    Refresh.stub(:matching_position, position_lookup) do
      Refresh.stub(:matching_reserve, reserve) do
        Refresh.stub(:financial_snapshot, {}) do
          Refresh.stub(:source_financial_snapshot, {}) do
            Refresh.stub(:verify_summary_snapshot!, true) do
              Refresh.stub(:ensure_related_issue_link, :exists) { yield }
            end
          end
        end
      end
    end
  end
end
