# frozen_string_literal: true

require_relative 'test_helper'

class PositionAuditTest < Minitest::Test
  A = RedmineMyRules::Services::PositionAudit

  def test_equal_values_are_not_reported
    assert_empty A.diff({ 456 => '100.000', 458 => '50' }, { 456 => '100', 458 => 50 }, [456, 458])
  end

  def test_a_difference_is_reported_with_both_values
    found = A.diff({ 456 => '100.000' }, { 456 => '120.5' }, [456])
    assert_equal 1, found.size
    assert_equal 456, found.first[:field_id]
    assert_equal BigDecimal('100'), found.first[:stored]
    assert_equal BigDecimal('120.5'), found.first[:expected]
  end

  def test_blank_counts_as_zero
    assert_empty A.diff({}, { 456 => '0.000' }, [456])
    assert_equal 1, A.diff({ 456 => '' }, { 456 => '5' }, [456]).size
  end

  def test_rounding_noise_below_a_thousandth_is_ignored
    assert_empty A.diff({ 456 => '10.0004' }, { 456 => '10.0001' }, [456])
    assert_equal 1, A.diff({ 456 => '10.002' }, { 456 => '10.0' }, [456]).size
  end

  def test_ratio_fields_use_a_wider_tolerance
    assert_empty A.diff({ 461 => '33.33' }, { 461 => '33.3333' }, [461])
    assert_equal 1, A.diff({ 461 => '33.0' }, { 461 => '33.3333' }, [461]).size
  end

  def test_unparsable_text_counts_as_zero
    assert_empty A.diff({ 456 => 'abc' }, { 456 => '0' }, [456])
  end

  def test_fields_the_issue_does_not_expose_are_not_compared
    exposed = Struct.new(:id)
    issue = Struct.new(:available_custom_fields).new([exposed.new(466)])
    assert RedmineMyRules::Services::PositionAudit.exposed_field?(issue, 466)
    refute RedmineMyRules::Services::PositionAudit.exposed_field?(issue, 696)
  end

  def test_the_audited_field_lists_match_what_the_calculator_writes
    source = File.read(File.expand_path('../lib/redmine_my_rules/services/financial_position_calculator.rb', __dir__))
    position_body = source[/def calculate_financial_position.*?\n        end\n/m]
    reserve_body = source[/def calculate_annual_reserve.*?\n        end\n/m]
    A::POSITION_FIELDS.each { |id| assert_match(/(\b#{id} =>|\[#{id}\] =)/, position_body, "position field #{id}") }
    A::RESERVE_FIELDS.each { |id| assert_match(/(\b#{id} =>|\[#{id}\] =)/, reserve_body, "reserve field #{id}") }
  end
end
