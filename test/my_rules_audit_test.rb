# frozen_string_literal: true

require_relative 'test_helper'

class AuditTest < Minitest::Test
  F = RedmineMyRules::Rules::Rollups::FinancialRollups
  Parent = Struct.new(:id)
  RULE = { workflow: 'w' }.freeze

  def audit(updates, stored) = F.send(:audit_findings, Parent.new(9), RULE, 0, updates, stored)

  def test_matching_values_produce_no_findings
    assert_empty audit({ 1 => 699.9000000000001 }, { 1 => '699.9' })
    assert_empty audit({ 1 => 10.0 }, { 1 => '10.000' })
  end

  def test_missing_stored_value_is_fine_only_when_expected_is_zero
    assert_empty audit({ 1 => 0.0 }, {})
    refute_empty audit({ 1 => 5.0 }, {})
  end

  def test_mismatch_reports_parent_field_and_both_values
    finding = audit({ 1 => 100.0 }, { 1 => '90' }).first
    assert_equal 9, finding[:parent_id]
    assert_equal 1, finding[:field_id]
    assert_equal '100.0', finding[:expected]
    assert_equal '90', finding[:stored]
    assert_equal 1, finding[:level]
  end
end

class AuditScopeTest < Minitest::Test
  F = RedmineMyRules::Rules::Rollups::FinancialRollups

  def setup; reset_settings!; end

  def test_audit_trackers_follow_configured_tender_trackers
    assert_equal [126], F.audit_trackers('طريقة احتساب احالة العطاء')
    Setting.plugin_redmine_my_rules = { 'tender_company_tracker_id' => '777' }
    assert_equal [777], F.audit_trackers('طريقة احتساب احالة العطاء')
  end

  def test_unknown_workflow_has_no_trackers
    assert_empty F.audit_trackers('لا توجد')
  end

  def test_rake_file_defines_both_audit_task_names
    rake = File.read(File.join(PLUGIN_ROOT, 'lib/tasks/redmine_my_rules.rake'), encoding: 'UTF-8')
    assert_match(/task audit_totals:/, rake)
    assert_match(/task audit_tender_rollups: :audit_totals/, rake)
  end
end
