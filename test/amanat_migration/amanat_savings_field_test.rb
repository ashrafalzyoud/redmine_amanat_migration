# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'

module RedmineAmanatMigration
  FieldForSavingsTest = Struct.new(:id, :name, :multi) do
    def multiple? = !!multi
  end
end

class SavingsFieldTest < Minitest::Test
  class ::IssueCustomField
    class << self
      attr_accessor :test_fields
      def find_by(id:) = test_fields.find { |field| field.id == id }
    end
  end

  def setup
    IssueCustomField.test_fields = [RedmineAmanatMigration::FieldForSavingsTest.new(295, 'حقل مالي مترجم')]
  end

  def test_resolves_administrator_confirmed_id_regardless_of_field_name
    assert_equal 295, RedmineAmanatMigration::Configuration.savings_field_id({})
  end

  def test_ignores_stale_saved_savings_setting_from_previous_version
    assert_equal 295, RedmineAmanatMigration::Configuration.savings_field_id('amanat_savings_field_id' => '883')
    assert_equal 295, RedmineAmanatMigration::Configuration.savings_field_id('amanat_savings_field_id' => '')
  end

  def test_other_field_with_matching_name_cannot_confuse_id_295
    IssueCustomField.test_fields << RedmineAmanatMigration::FieldForSavingsTest.new(881, 'الوفر المالي')
    assert_equal 295, RedmineAmanatMigration::Configuration.savings_field_id({})
  end

  def test_missing_field_295_is_an_explicit_safe_error
    IssueCustomField.test_fields = [RedmineAmanatMigration::FieldForSavingsTest.new(881, 'الوفر المالي')]
    error = assert_raises(RedmineAmanatMigration::ConfigurationError) do
      RedmineAmanatMigration::Configuration.savings_field_id({})
    end
    assert_includes error.message, '295'
  end

  def test_multiple_value_field_295_is_an_explicit_safe_error
    IssueCustomField.test_fields.first.multi = true
    assert_raises(RedmineAmanatMigration::ConfigurationError) do
      RedmineAmanatMigration::Configuration.savings_field_id({})
    end
  end
end

