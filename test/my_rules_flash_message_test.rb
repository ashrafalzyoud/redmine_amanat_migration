# frozen_string_literal: true

require_relative 'test_helper'
require 'erb'

class FlashMessageTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh
  Item = Struct.new(:id, :subject, :tracker_id)

  def setup; reset_settings!; end

  def test_links_point_to_the_issue_and_escape_the_subject
    html = R.send(:issue_link, 275_872, '<script>alert(1)</script> "x"')
    assert_includes html, 'href="/issues/275872"'
    assert_includes html, '>#275872</a>'
    refute_includes html, '<script>'
    assert_includes html, '&lt;script&gt;'
  end

  def test_short_message_lists_the_chain_with_links_and_no_amounts
    settlement = Item.new(275_160, 'بند', 9)
    position = Item.new(275_159, 'موقف', 184)
    reserve = Item.new(79_474, 'مخصص', 212)
    # Issue is not defined in the stub environment; add it only for this test.
    issue_stub = Class.new { def self.where(*) = Struct.new(:x) { def pick(*) = 'عطاء' }.new(1) }
    Object.const_set(:Issue, issue_stub)
    msg = R.send(:short_success_message, settlement, settlement, 275_872, position, reserve)
    %w[275160 275872 275159 79474].each { |id| assert_includes msg, "/issues/#{id}\"" }
    assert_match(/\Aتم التحديث: /, msg)
    refute_match(/المرصود|الإحالة=|قيم موقف/, msg)
    assert_operator msg.scan('←').size, :==, 3
  ensure
    Object.send(:remove_const, :Issue) if Object.const_defined?(:Issue)
  end
end
