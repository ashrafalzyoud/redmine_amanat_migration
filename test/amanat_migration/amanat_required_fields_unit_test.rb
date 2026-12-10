# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/issue_patch'

class RequiredFieldsUnitTest < Minitest::Test
  class ErrorList < Array
    def add(_type, message) = self << message
  end

  class FakeIssue
    prepend RedmineAmanatMigration::IssuePatch
    attr_accessor :numbers, :report
    attr_reader :errors

    def initialize(report:, values:)
      @report = report
      @numbers = values
      @errors = ErrorList.new
      @amanat_migration_metadata = report
    end

    def custom_field_value(id)
      @numbers[id]
    end

  end

  def issue(values, report = {'required_field_ids' => [502, 503, 504]})
    FakeIssue.new(report: report, values: values)
  end

  def test_three_fields_are_individually_mandatory
    [502, 503, 504].each do |missing_id|
      values = {502 => '12', 503 => '34', 504 => '56'}
      values[missing_id] = '  '
      record = issue(values)
      record.validate_amanat_required_numbers
      assert_equal 1, record.errors.length
    end
  end

  def test_all_three_fields_allow_save
    record = issue({502 => '12', 503 => '34', 504 => '56'})
    record.validate_amanat_required_numbers
    assert_empty record.errors
  end


  def test_case_two_uses_confirmed_ids_not_legacy_report
    stale_report = {'scenario_key' => 'companies_only', 'required_field_ids' => [502, 503, 504]}
    subject = issue({536 => '07', 537 => '  ', 418 => '004',
                     502 => 'different', 503 => 'different', 504 => 'different'}, stale_report)
    subject.validate_amanat_required_numbers
    assert_equal 1, subject.errors.size
    assert_includes subject.errors.first, 'رقم البند الفرعي'
    subject.numbers[537] = '11'
    subject.errors.clear
    subject.validate_amanat_required_numbers
    assert_empty subject.errors
  end

  def test_case_three_four_five_use_confirmed_ids_even_for_old_reports
    %w[open_only closed_only mixed].each do |scenario|
      report = {'scenario_key' => scenario, 'required_field_ids' => [502, 503, 504]}
      subject = issue({536 => '07', 537 => '11', 418 => '004'}, report)
      subject.validate_amanat_required_numbers
      assert_empty subject.errors
      subject.numbers[418] = ''
      subject.validate_amanat_required_numbers
      assert_equal 1, subject.errors.length
    end
  end

  def test_case_one_keeps_original_required_field_ids
    report = {'scenario_key' => 'no_company', 'required_field_ids' => [502, 503, 504]}
    subject = issue({536 => '07', 537 => '11', 418 => '004'}, report)
    subject.validate_amanat_required_numbers
    assert_equal 3, subject.errors.size
  end

  def test_ordinary_issues_have_no_new_validation
    record = issue({}, nil)
    record.validate_amanat_required_numbers
    assert_empty record.errors
  end

  def test_empty_value_does_not_pass
    record = issue({502 => nil, 503 => '', 504 => []})
    record.validate_amanat_required_numbers
    assert_equal 3, record.errors.length
  end
end

