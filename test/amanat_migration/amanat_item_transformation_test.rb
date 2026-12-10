# frozen_string_literal: true
require_relative '../support/rules_stub'
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/planner'
require_relative '../../lib/redmine_amanat_migration/item_transformation'

module RedmineAmanatMigration
  Field = Struct.new(:id, :name, :possible_values, :field_format, :enumeration_options) do
    def possible_values_options
      field_format == 'enumeration' ? (enumeration_options || []) : possible_values
    end
  end
  MockTracker = Struct.new(:id, :name)

  class ::IssueCustomField
    class << self
      attr_accessor :mock_fields
      def all = mock_fields
      def exists?(id) = mock_fields.any? { |f| f.id == id }
      def find(id) = mock_fields.find { |f| f.id == id } || raise('field not found')
      def find_by(id:) = mock_fields.find { |f| f.id == id }
    end
  end
  FakeProject = Struct.new(:trackers)
  FakeIssue = Struct.new(:project, :tracker_id, :tracker, :subject) do
    def custom_field_value(_id) = ''
  end

  class ItemTransformationTest < Minitest::Test
    def setup
      IssueCustomField.mock_fields = [
        Field.new(539, 'تصنيف بند الموازنة', ['موازنة عادية', 'أمانات', 'مخصص']),
        Field.new(203, 'رقم القرار', []),
        Field.new(204, 'رقم البند العام', []),
        Field.new(205, 'رقم البند الفرعي', []),
        Field.new(206, 'رقم الالتزام', [])
      ]
      @trackers = [MockTracker.new(12, 'بند تسديد'), MockTracker.new(400, 'أمانات 2026')]
      @issue = FakeIssue.new(FakeProject.new(@trackers), 12, @trackers.first, 'صيانة الطرق - القطاع 1')
    end

    def test_resolves_builtin_tracker_without_a_work_type_custom_field
      result = ItemTransformation.resolve(@issue, {})
      assert_equal @issue.subject, result[:subject]
      assert_equal 400, result[:tracker_id]
      assert_equal({539 => 'أمانات'}, result[:custom_values])
      assert_equal [203, 204, 205, 206], result[:manual_fields_to_clear]
      assert_equal [204, 205, 206], result[:required_field_ids]
    end

    def test_selected_budget_numbers_override_the_initial_clear_during_verification
      transformation = {
        manual_fields_to_clear: [203, 204, 205, 206],
        custom_values: {539 => '87', 204 => '2025', 205 => '80', 206 => 'C-17'}
      }
      expected = ItemTransformation.expected_custom_values(transformation)

      assert_equal '', expected[203]
      assert_equal '2025', expected[204]
      assert_equal '80', expected[205]
      assert_equal 'C-17', expected[206]
    end

    def test_old_saved_custom_field_mode_is_ignored
      config = {'amanat_work_type_mode' => 'custom_field',
                'amanat_work_type_field_id' => '987',
                'amanat_work_type_value' => 'عطاء'}
      result = ItemTransformation.resolve(@issue, config)
      assert_equal @issue.subject, result[:subject]
      assert_equal 400, result[:tracker_id]
      assert_equal({539 => 'أمانات'}, result[:custom_values])
    end

    def test_legacy_global_selection_does_not_override_unique_project_amanat
      result = ItemTransformation.resolve(@issue, {'amanat_target_tracker_id' => '999'})
      assert_equal 400, result[:tracker_id]
      assert_equal({539 => 'أمانات'}, result[:custom_values])
    end

    def test_ambiguous_amanat_trackers_requires_explicit_selection
      @trackers << MockTracker.new(401, 'أمانات 2027')
      error = assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {}) }
      assert_includes error.message, 'أكثر من نوع أمانات'
    end

    def test_user_chosen_tracker_used_for_new_item_when_multiple
      @trackers << MockTracker.new(401, 'أمانات 2027')
      profile = ItemTransformation.resolve(@issue, {'selected_amanat_tracker_id' => '401'})
      assert_equal 401, profile[:tracker_id]
      assert_equal @issue.subject, profile[:subject]
      assert_equal({539 => 'أمانات'}, profile[:custom_values])
    end

    def test_missing_tracker_requires_admin_selection
      @trackers.pop
      error = assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {}) }
      assert_includes error.message, 'لم أجد Tracker'
    end

    def test_no_project_amanat_tracker_ignores_stale_global_setting
      @trackers.pop
      error = assert_raises(ConfigurationError) do
        ItemTransformation.resolve(@issue, {'amanat_target_tracker_id' => '999'})
      end
      assert_includes error.message, 'مشروع البند'
    end

    def test_does_not_change_old_tracker
      ItemTransformation.resolve(@issue, {})
      assert_equal 12, @issue.tracker_id
    end

    def test_existing_amanat_item_is_excluded_from_button
      amanat_issue = FakeIssue.new(FakeProject.new(@trackers), 400, @trackers.last, 'بند الأمانات')
      assert Configuration.existing_amanat_item?(amanat_issue, {})
      refute Configuration.existing_amanat_item?(@issue, {})
    end

    def test_explicit_target_id_blocks_button_even_for_unusual_name
      custom = MockTracker.new(9, 'دورة الأمانات')
      issue = FakeIssue.new(FakeProject.new([custom]), 9, custom, 'البند نفسه')
      assert Configuration.existing_amanat_item?(issue, {'amanat_target_tracker_id' => '9'})
    end

    def test_invalid_budget_option_is_not_accepted
      assert_raises(ConfigurationError) do
        ItemTransformation.resolve(@issue, {'amanat_budget_value' => 'غير موجود'})
      end
    end

    def test_legacy_budget_id_cannot_override_confirmed_field_539
      result = ItemTransformation.resolve(@issue, {'amanat_budget_field_id' => '68'})
      assert_equal({539 => 'أمانات'}, result[:custom_values])
    end

    def test_renamed_field_539_is_still_selected_by_confirmed_id
      IssueCustomField.mock_fields.first.name = 'Budget Classification'
      result = ItemTransformation.resolve(@issue, {})
      assert_equal({539 => 'أمانات'}, result[:custom_values])
    end

    def test_preserve_original_subject_even_if_legacy_setting_is_present
      source = '  إعادة تأهيل المدارس / 2026  '
      @issue.subject = source
      result = ItemTransformation.resolve(@issue, {'amanat_new_subject' => 'أمانات إجبارية'})
      assert_equal source, result[:subject]
    end

    def test_empty_original_subject_rejected
      @issue.subject = ''
      assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {}) }
    end

    def test_missing_budget_field_539_blocks_execution
      IssueCustomField.mock_fields.shift
      error = assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {}) }
      assert_includes error.message, '539 غير موجود'
    end

    def test_ambiguous_amanat_budget_values_require_explicit_selection
      IssueCustomField.mock_fields.first.possible_values = ['أمانات 2026', 'أمانات 2027']
      error = assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {}) }
      assert_includes error.message, 'مطابقات تلقائية'
    end

    def test_budget_value_selected_must_be_real_option
      IssueCustomField.mock_fields.first.possible_values = ['بنود جارية', 'أمانات سنوية']
      result = ItemTransformation.resolve(@issue, {'amanat_budget_value' => 'أمانات سنوية'})
      assert_equal({539 => 'أمانات سنوية'}, result[:custom_values])
    end

    def test_unconfigured_list_blocks_instead_of_guessing
      IssueCustomField.mock_fields.first.possible_values = []
      error = assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {'amanat_budget_value' => 'أمانات'}) }
      assert_includes error.message, 'لا يعرض خيارات فعالة'
    end

    def test_enumeration_key_value_uses_real_option_id_not_label
      f = IssueCustomField.mock_fields.first
      f.field_format = 'enumeration'
      f.possible_values = [] # Key/value list does not use this attribute.
      f.enumeration_options = [['موازنة عادية', '42'], ['أمانات', '87'], ['مشروع', '90']]
      profile = ItemTransformation.resolve(@issue, {})
      assert_equal({539 => '87'}, profile[:custom_values])
      assert_equal [['موازنة عادية', '42'], ['أمانات', '87'], ['مشروع', '90']], ItemTransformation.budget_options(f)
    end

    def test_enumeration_selected_option_id_is_preserved
      f = IssueCustomField.mock_fields.first
      f.field_format = 'enumeration'
      f.enumeration_options = [['عادي', '10'], ['أمانات', '81'], ['أمانات عقود', '82']]
      assert_equal({539 => '82'}, ItemTransformation.resolve(@issue, {'amanat_budget_value' => '82'})[:custom_values])
    end

    def test_enumeration_legacy_saved_label_is_upgraded_to_id
      f = IssueCustomField.mock_fields.first
      f.field_format = 'enumeration'
      f.enumeration_options = [['عادي', '20'], ['أمانات', '81']]
      assert_equal({539 => '81'}, ItemTransformation.resolve(@issue, {'amanat_budget_value' => 'أمانات'})[:custom_values])
      assert_equal ['أمانات', '81'], ItemTransformation.matching_budget_option(ItemTransformation.budget_options(f), 'أمانات')
    end

    def test_enumeration_inactive_or_removed_id_is_rejected
      f = IssueCustomField.mock_fields.first
      f.field_format = 'enumeration'
      f.enumeration_options = [['عادي', '20'], ['أمانات', '81']]
      assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {'amanat_budget_value' => '999'}) }
    end

    def test_ambiguous_enumeration_labels_require_a_real_id
      f = IssueCustomField.mock_fields.first
      f.field_format = 'enumeration'
      f.enumeration_options = [['أمانات', '81'], ['أمانات', '82']]
      assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {'amanat_budget_value' => 'أمانات'}) }
      assert_equal({539 => '82'}, ItemTransformation.resolve(@issue, {'amanat_budget_value' => '82'})[:custom_values])
    end

    def test_unconfigured_enumeration_blocks_execution
      f = IssueCustomField.mock_fields.first
      f.field_format = 'enumeration'
      f.enumeration_options = []
      assert_raises(ConfigurationError) { ItemTransformation.resolve(@issue, {'amanat_budget_value' => 'أمانات'}) }
    end

    def test_rejects_duplicate_manual_field_mappings
      assert_raises(ConfigurationError) do
        ItemTransformation.resolve(@issue, {'amanat_decision_field_id' => '204'})
      end
    end
  end
end

