# frozen_string_literal: true

require_relative 'test_helper'

# Guards the Float -> BigDecimal migration of the workflow scripts.
class WorkflowDecimalTest < Minitest::Test
  FM = RedmineMyRules::Services::FinancialMath
  WORKFLOWS = File.join(PLUGIN_ROOT, 'workflows')

  def scripts
    Dir[File.join(WORKFLOWS, '**', '*.rb')].sort
  end

  def test_no_workflow_script_converts_money_through_float
    offenders = scripts.select { |path| File.read(path, encoding: 'utf-8').match?(/\.to_f\b/) }
    assert_empty offenders.map { |p| p.sub("#{WORKFLOWS}/", '') },
                 'use FinancialMath.money/text instead of .to_f (Float drifts: 0.1 + 0.2 != 0.3)'
  end

  def test_money_is_exact_and_tolerates_blank_and_junk
    assert_equal BigDecimal('0.3'), FM.money('0.1') + FM.money('0.2')
    assert_equal BigDecimal('0'), FM.money(nil)
    assert_equal BigDecimal('0'), FM.money('')
    assert_equal BigDecimal('0'), FM.money('abc')
    assert_equal BigDecimal('1234567.891'), FM.money('1234567.8912')
    assert_equal BigDecimal('250.125'), FM.money(BigDecimal('250.125'))
  end

  def test_text_is_plain_decimal_never_scientific
    assert_equal '1500.0', FM.text('1500')
    assert_equal '0.1', FM.text('0.1')
    assert_equal '-50.5', FM.text('-50.5')
    assert_equal '99999999.999', FM.text('99999999.999')
    assert_equal '0.0', FM.text(nil)
    refute_match(/e/i, FM.text(BigDecimal('1500000000')))
    # What a bare BigDecimal would have written into a custom field:
    assert_match(/e/i, BigDecimal('1500').to_s, 'documents why text() is required for writes and messages')
  end

  def test_scripts_never_interpolate_or_write_raw_money_variables
    # `#{@x}` / `#{@x.to_s}` on a BigDecimal prints "0.15e4". Every interpolation of
    # an @variable in a script that uses FinancialMath must go through FM.text.
    scripts.each do |path|
      source = File.read(path, encoding: 'utf-8')
      next unless source.include?('FinancialMath')

      bare = source.scan(/#\{\s*(@\w+)(?:\.to_s)?\s*\}/)
      assert_empty bare, "#{path.sub("#{WORKFLOWS}/", '')} interpolates #{bare.flatten.uniq} without FinancialMath.text"
      assert_empty source.scan(/#@\w+/), "#{File.basename(path)} uses #@var shorthand interpolation"
    end
  end
end
