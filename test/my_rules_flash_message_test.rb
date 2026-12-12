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

class PositionSaveRefreshTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh
  Project = Struct.new(:modules) { def module_enabled?(name) = modules.include?(name) }
  Item = Struct.new(:tracker_id, :project)

  def setup; reset_settings!; end

  def position(modules)
    Item.new(RedmineMyRules::Configuration.id(:trackers, :tender_financial_position), Project.new(modules))
  end

  def test_position_save_triggers_in_tenders_advances_and_direct_purchase_only
    %w[tenders advances direct_purchase].each { |m| assert R.position_refresh_trigger?(position([m])), m }
    refute R.position_refresh_trigger?(position(%w[procurement shared_rules]))
    refute R.position_refresh_trigger?(position([]))
  end

  def test_other_trackers_do_not_trigger_the_position_refresh
    other = Item.new(1, Project.new(%w[tenders]))
    refute R.position_refresh_trigger?(other)
    refute R.position_refresh_trigger?(nil)
  end
end

class AtomicRefreshChainTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh

  module Rollbackable; end
  class RollbackError < StandardError; end

  # Minimal Issue with a savepoint-style transaction that records a rollback.
  class FakeIssueClass
    class << self
      attr_accessor :rolled_back

      def transaction(requires_new: false)
        yield
      rescue RollbackError
        self.rolled_back = true
        nil
      end
    end
  end

  def setup
    FakeIssueClass.rolled_back = false
    @had_issue = Object.const_defined?(:Issue)
    @old_issue = Object.const_get(:Issue) if @had_issue
    Object.send(:remove_const, :Issue) if @had_issue
    Object.const_set(:Issue, FakeIssueClass)
    @had_ar = defined?(::ActiveRecord::Rollback)
    Object.const_set(:ActiveRecord, Module.new) unless defined?(::ActiveRecord)
    ::ActiveRecord.const_set(:Rollback, RollbackError) unless @had_ar
  end

  def teardown
    Object.send(:remove_const, :Issue)
    Object.const_set(:Issue, @old_issue) if @had_issue
    ::ActiveRecord.send(:remove_const, :Rollback) unless @had_ar
  end

  def test_an_error_result_rolls_the_whole_chain_back_and_says_so
    issue = Object.new
    R.singleton_class.send(:alias_method, :orig_run_chain, :run_chain)
    R.define_singleton_method(:run_chain) do |i|
      i.instance_variable_set(R::RESULT_IVAR, { status: :error, message: 'توقف', details: {} })
      :error
    end
    assert_equal :error, R.call(issue)
    assert FakeIssueClass.rolled_back
    result = issue.instance_variable_get(R::RESULT_IVAR)
    assert result[:rolled_back]
    assert_includes result[:message], 'أعد حفظ البند'
  ensure
    R.singleton_class.send(:alias_method, :run_chain, :orig_run_chain)
    R.singleton_class.send(:remove_method, :orig_run_chain)
  end

  def test_a_successful_chain_is_not_rolled_back
    issue = Object.new
    R.singleton_class.send(:alias_method, :orig_run_chain, :run_chain)
    R.define_singleton_method(:run_chain) { |_i| :success }
    assert_equal :success, R.call(issue)
    refute FakeIssueClass.rolled_back
  ensure
    R.singleton_class.send(:alias_method, :run_chain, :orig_run_chain)
    R.singleton_class.send(:remove_method, :orig_run_chain)
  end
end
