# frozen_string_literal: true

require_relative 'test_helper'
require 'bigdecimal'
require_relative '../lib/redmine_amanat_migration/project_dashboard'

class ProjectDashboardDecimalTest < Minitest::Test
  def dashboard
    RedmineAmanatMigration::ProjectDashboard.allocate
  end

  def amount(value)
    dashboard.send(:decimal_amount, value)
  end

  def test_amounts_are_exact_decimals_not_floats
    assert_instance_of BigDecimal, amount('1000.1')
    assert_equal BigDecimal('699.9'), amount('1000.1').then { |a| a - amount('300.2') }
    assert_equal BigDecimal('0.3'), amount('0.1') + amount('0.2')
  end

  def test_blank_and_invalid_text_count_as_zero
    [nil, '', '  ', 'abc', 'NaN'].each { |value| assert_equal BigDecimal('0'), amount(value), value.inspect }
  end

  def test_values_round_to_three_places
    assert_equal BigDecimal('1.235'), amount('1.2345')
  end

  def test_fully_paid_uses_the_exact_zero_test
    status = Struct.new(:name).new('مسدد كلي')
    Object.const_set(:Configuration, Class.new { def self.normalize_status_name(v) = v.to_s }) unless RedmineAmanatMigration.const_defined?(:Configuration)
    assert dashboard.send(:fully_paid?, '0.000', status)
    refute dashboard.send(:fully_paid?, '0.001', status)
  rescue NameError
    skip 'Configuration is not available in the stub environment'
  end

  def test_no_float_conversion_is_left_in_the_dashboard_source
    source = File.read(File.expand_path('../lib/redmine_amanat_migration/project_dashboard.rb', __dir__))
    refute_match(/\.to_f\b/, source.gsub(/^\s*#.*$/, ''))
  end
end
