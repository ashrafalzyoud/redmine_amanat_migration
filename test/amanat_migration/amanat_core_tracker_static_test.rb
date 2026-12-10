# frozen_string_literal: true
require 'minitest/autorun'

class CoreTrackerStaticTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_profile_uses_core_tracker_not_custom_field
    code = File.read(File.join(ROOT, 'lib/redmine_amanat_migration/item_transformation.rb'))
    assert_includes code, 'Configuration.amanat_tracker_for(issue, config)'
    refute_includes code, "field_id(config, 'amanat_work_type_field_id'"
    assert_includes code, 'tracker_id: target_tracker_id'
  end

  def test_new_copy_overrides_tracker_without_editing_old_one
    engine = File.read(File.join(ROOT, 'lib/redmine_amanat_migration/engine.rb'))
    assert_includes engine, "attrs['tracker_id'] = amanat_item.fetch(:tracker_id)"
    assert_includes engine, 'duplicate_issue!(@source, @source.parent_id,'
  end

  def test_admin_has_a_core_tracker_selector_without_custom_field_selector
    settings = File.read(File.join(ROOT, 'app/views/settings/_redmine_amanat_migration.html.erb'))
    assert_includes settings, "picker.call('amanat_target_tracker_id', trackers"
    refute_includes settings, "picker.call('amanat_work_type_field_id'"
    refute_includes settings, "'settings[amanat_work_type_mode]'"
  end
end

