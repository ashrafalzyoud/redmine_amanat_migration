require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/planner'
class IssueCustomField
  Field = Struct.new(:id, :name, :field_format) do
    def multiple? = false
  end
  def self.order(*)
    [68, 294, 292, 293, 239, 600].map { |id| Field.new(id, id.to_s, 'float') }
  end
end
class FinancialRulesTest < Minitest::Test
  C = RedmineAmanatMigration::Configuration
  P = RedmineAmanatMigration::Planner
  def build(rules, companies = [])
    settings = {'item_financial_rules' => rules}
    P.new(item: {id: 10, status_id: 1, cf: {68 => '100.1200', 294 => '80', 292 => '20', 293 => '60', 239 => '30', 600 => '17.3400'}},
          companies: companies, closed_ids: [8], options: {item_migrated_status_id: 90, savings_field_id: 295, item_financial_rules: C.financial_rules(settings)})
  end
  def test_json_settings_override_legacy_and_reject_corruption
    legacy = {'no_company' => {'old' => {'68' => 'zero'}}}
    desired = {'no_company' => {'new' => {'68' => 'same'}}}
    assert_equal desired, C.financial_rules({'item_financial_rules' => legacy, 'item_financial_rules_json' => JSON.generate(desired)})
    assert_equal({}, C.financial_rules({'item_financial_rules' => legacy, 'item_financial_rules_json' => '{}'}))
    assert_equal legacy, C.financial_rules({'item_financial_rules' => legacy})
    ['{broken', '[]', 'null'].each do |raw|
      assert_raises(RedmineAmanatMigration::ConfigurationError) { C.financial_rules({'item_financial_rules_json' => raw}) }
    end
  end
  def test_default_upgrade_and_independent_sides
    p = build({})
    assert_equal({status_id: 90, 68 => '0', 293 => '0'}, p.item_old)
    assert_empty p.item_new
    p = build({'no_company' => {'old' => {'68' => 'same', '293' => 'zero'}, 'new' => {'68' => 'field:293', '294' => 'zero', '600' => 'same'}}})
    assert_equal '100.1200', p.item_old[68]
    assert_equal '0', p.item_old[293]
    assert_equal({68 => '60', 294 => '0', 600 => '17.3400'}, p.item_new)
    assert_equal '60', p.item[:cf][293]
  end
  def test_sources_are_pre_mutation_even_for_swaps
    p = build({'no_company' => {'old' => {'68' => 'field:293', '293' => 'field:68'}, 'new' => {'68' => 'field:293'}}})
    assert_equal '60', p.item_old[68]
    assert_equal '100.1200', p.item_old[293]
    assert_equal '60', p.item_new[68]
  end
  def test_rules_are_isolated_by_scenario
    p = build({'mixed' => {'new' => {'68' => 'zero'}}})
    assert_empty p.item_new
  end
  def test_unknown_field_and_expression_and_status_rejected
    ['field:9999', 'sum(293)', 'status_id'].each do |action|
      assert_raises(RedmineAmanatMigration::ConfigurationError) { build({'no_company' => {'new' => {'68' => action}}}) }
    end
    assert_raises(RedmineAmanatMigration::ConfigurationError) { build({'no_company' => {'new' => {'999' => 'zero'}}}) }
    assert_raises(RedmineAmanatMigration::ConfigurationError) { build({'other' => {}}) }
  end
  def test_missing_source_is_not_silently_zeroed
    p = build({'no_company' => {'new' => {'68' => 'field:600'}}})
    p.item[:cf].delete(600)
    assert_raises(RedmineAmanatMigration::Error) { p.item_new }
  end
  def test_closed_mandatory_values_cannot_be_overridden_by_old_admin_rules
    company = {issue: {id: 20, status_id: 2, cf: {293 => '60', 292 => '20'}}, payments: [{id: 30, status_id: 8}]}
    p = build({'closed_only' => {'new' => {'68' => 'same'}}}, [company])
    assert_equal({68 => '60', 294 => '60', 293 => '60', 239 => '0', 292 => '0', 295 => '0'}, p.item_new)
  end
end

