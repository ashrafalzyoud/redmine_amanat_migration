# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/field_ids'
require_relative '../../lib/redmine_amanat_migration/planner'

class FieldIdsTest < Minitest::Test
  F = RedmineAmanatMigration::FieldIds

  def test_defaults_equal_original_installation_ids
    all = F.all({})
    assert_equal({budget: 68, award: 294, paid: 292, unpaid: 293, raised: 239}, F.financial)
    assert_equal [536, 537, 418], F.numbers
    assert_equal 539, all[:budget_class]
    assert_equal 295, all[:savings]
  end

  def test_planner_fields_follow_the_settings
    assert_equal 68, RedmineAmanatMigration::Planner::FIELDS[:budget]
    assert_equal [68, 294, 292, 293, 239], RedmineAmanatMigration::Planner::FIELDS.values
    F.all('tender_observed_field_id' => '700')
    Object.const_set(:Setting, Class.new { def self.plugin_redmine_amanat_migration = {'tender_observed_field_id' => '700'} })
    assert_equal 700, RedmineAmanatMigration::Planner::FIELDS[:budget]
    assert_equal 700, RedmineAmanatMigration::Planner::FIELDS.fetch(:budget)
  ensure
    Object.send(:remove_const, :Setting) if Object.const_defined?(:Setting)
    F.all({})
  end

  def test_tender_financial_field_settings_are_the_single_source_of_truth
    settings = {
      'tender_observed_field_id' => '701', 'tender_referral_field_id' => '702',
      'tender_paid_field_id' => '703', 'tender_unpaid_field_id' => '704',
      'tender_submitted_field_id' => '705', 'tender_savings_field_id' => '706',
      'field_id_budget' => '801'
    }
    all = F.all(settings)
    assert_equal({budget: 701, award: 702, paid: 703, unpaid: 704, raised: 705}, all.slice(*F::FINANCIAL))
    assert_equal 706, all[:savings]
  ensure
    F.all({})
  end

  def test_overrides_apply_and_bad_values_fall_back_to_defaults
    all = F.all('tender_savings_field_id' => '901', 'tender_referral_field_id' => 'abc',
                'tender_paid_field_id' => '0', 'tender_submitted_field_id' => ' 12 ')
    assert_equal 901, all[:savings]
    assert_equal 294, all[:award]
    assert_equal 292, all[:paid]
    assert_equal 12, all[:raised]
  end

  def test_settings_change_is_picked_up_immediately
    assert_equal 295, F.all({})[:savings]
    assert_equal 5, F.all('tender_savings_field_id' => '5')[:savings]
    assert_equal 295, F.all({})[:savings]
  end

  def test_validate_rejects_duplicates_and_missing_fields
    Object.const_set(:IssueCustomField, Class.new { def self.where(id:) = Struct.new(:ids) { def pluck(*) = ids - [239] }.new(id) })
    err = assert_raises(RedmineAmanatMigration::ConfigurationError) { F.validate!({}) }
    assert_includes err.message, 'raised=#239'
    err = assert_raises(RedmineAmanatMigration::ConfigurationError) { F.validate!('tender_referral_field_id' => '68') }
    assert_includes err.message, 'مكررة'
  ensure
    Object.send(:remove_const, :IssueCustomField)
  end
end

