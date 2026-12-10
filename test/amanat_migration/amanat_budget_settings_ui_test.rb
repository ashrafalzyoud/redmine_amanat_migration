# frozen_string_literal: true
require 'minitest/autorun'

class BudgetSettingsUiTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_budget_field_id_is_confirmed_539
    code = File.read(File.join(ROOT, 'lib/redmine_amanat_migration/item_transformation.rb'), encoding: 'UTF-8')
    refute_includes code, 'BUDGET_FIELD_ID'
    assert_includes code, 'FieldIds[:budget_class]'
    ids = File.read(File.join(ROOT, 'lib/redmine_amanat_migration/field_ids.rb'), encoding: 'UTF-8')
    assert_includes ids, 'budget_class: 539'
    refute_includes code, "field_id(config, 'amanat_budget_field_id'"
  end

  def test_settings_get_budget_options_from_redmine_field_not_hardcoded_array
    erb = File.read(File.join(ROOT, 'app/views/settings/_redmine_amanat_migration.html.erb'), encoding: 'UTF-8')
    assert_includes erb, 'IssueCustomField.find_by(id: budget_field_id)'
    assert_includes erb, 'ItemTransformation.budget_options(budget_field)'
    assert_includes erb, 'budget_selected_key'
    assert_includes erb, 'budget_values, budget_selected_key'
    assert_includes erb, "settings[amanat_budget_value]"
    assert_includes erb, "settings[amanat_budget_field_id]"
    refute_includes erb, "text_field_tag 'settings[amanat_budget_value]'"
    assert_includes erb, 'amanat-readonly-value'
    refute_includes erb, "text_field_tag 'settings[amanat_new_subject]'"
  end

  def test_settings_cards_group_related_fields_and_are_mobile_responsive
    erb = File.read(File.join(ROOT, 'app/views/settings/_redmine_amanat_migration.html.erb'), encoding: 'UTF-8')
    css = File.read(File.join(ROOT, 'assets/stylesheets/amanat_migration.css'), encoding: 'UTF-8')
    assert_operator erb.scan('class="amanat-admin-card"').size, :>=, 4
    assert_includes erb, 'class="amanat-admin-details"'
    assert_includes css, '.amanat-settings-grid'
    assert_includes css, '@media(max-width:800px)'
  end
end

