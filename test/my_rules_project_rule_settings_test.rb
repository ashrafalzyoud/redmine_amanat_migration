# frozen_string_literal: true

require_relative 'test_helper'

class ProjectRuleSettingsTest < Minitest::Test
  P = RedmineMyRules::ProjectRuleSettings

  def setup
    reset_settings!
    P.instance_variable_set(:@legacy_data_migration_checked, nil)
    P.instance_variable_set(:@keys_source, nil)
  end

  def test_selected_keys_fall_back_to_the_default_rules
    assert_equal P::DEFAULT_WORKFLOW_KEYS, P.selected_keys(394)
  end

  def test_replace_data_then_read_and_cache_refresh
    P.replace_data('project_rules' => { '394' => %w[001_x 018_y] })
    assert_equal %w[001_x 018_y], P.selected_keys(394)
    assert P.enabled?(394, '018_y')
    refute P.enabled?(391, '018_y')
    P.replace_data('project_rules' => { '394' => ['001_x'] })
    assert_equal ['001_x'], P.selected_keys(394)
  end

  def test_selection_survives_the_admin_settings_form_replacing_plugin_settings
    P.replace_data('project_rules' => { '413' => ['001_x'] })
    # Redmine's SettingsController#plugin overwrites the whole plugin hash.
    Setting.plugin_redmine_my_rules = { 'tender_company_tracker_id' => '126' }
    assert_equal ['001_x'], P.selected_keys(413)
  end

  def test_legacy_selection_in_plugin_settings_is_migrated
    Setting.plugin_redmine_my_rules = { 'project_rules' => { '391' => ['a'] }, 'tender_company_tracker_id' => '126' }
    assert_equal ['a'], P.selected_keys(391)
    assert_equal({ 'tender_company_tracker_id' => '126' }, Setting.plugin_redmine_my_rules)
  end

end
