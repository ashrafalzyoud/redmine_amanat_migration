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

class PositionAuditRunTest < Minitest::Test
  A = RedmineMyRules::Services::PositionAudit

  FakeIssue = Struct.new(:id, :project_id)

  class FakeRelation
    def initialize(rows) = @rows = rows
    def order(*) = self
    def find_each(&block) = @rows.each(&block)
  end

  def setup
    reset_settings!
    @had_issue = Object.const_defined?(:Issue)
    @old = Object.const_get(:Issue) if @had_issue
    Object.send(:remove_const, :Issue) if @had_issue
    rows = { 184 => [FakeIssue.new(1, 7), FakeIssue.new(2, 7)], 212 => [FakeIssue.new(3, 7)] }
    tracker_rows = rows
    issue = Class.new do
      define_singleton_method(:where) do |project_id:, tracker_id:|
        FakeRelation.new(tracker_rows.fetch(tracker_id, []))
      end
    end
    Object.const_set(:Issue, issue)
    @orig = A.method(:audit_issue)
    A.define_singleton_method(:audit_issue) do |i, kind|
      i.id == 2 ? [{ field_id: 459, stored: BigDecimal('5'), expected: BigDecimal('4') }] : []
    end
  end

  def teardown
    A.define_singleton_method(:audit_issue, @orig)
    Object.send(:remove_const, :Issue)
    Object.const_set(:Issue, @old) if @had_issue
  end

  def test_collects_only_the_differences_and_tags_them
    report = A.run(project_ids: [7], limit: 0)
    assert_equal 3, report[:checked]
    assert_equal 1, report[:rows].size
    row = report[:rows].first
    assert_equal [:position, 2, 7, 459], [row[:kind], row[:issue_id], row[:project_id], row[:field_id]]
  end

  def test_the_limit_stops_the_sweep
    report = A.run(project_ids: [7], limit: 2)
    assert_equal 2, report[:checked]
  end
end

# The cross-project reconcile page: admin only, scan caps, and its update
# button goes through the guarded per-project bulk refresh.
class ReconcilePageWiringTest < Minitest::Test
  ROOT = File.expand_path('..', __dir__)

  def read(path) = File.read(File.join(ROOT, path), encoding: 'UTF-8')

  def test_route_and_admin_guard
    assert_match(%r{admin/amanat_migration/reconcile.*amanat_position_audit#reconcile.*amanat_reconcile}, read('config/routes.rb'))
    assert_match(/before_action :require_admin/, read('app/controllers/amanat_position_audit_controller.rb'))
  end

  def test_scan_is_capped
    source = read('app/controllers/amanat_position_audit_controller.rb')
    assert_match(/MAX_RECONCILE_PROJECTS = \d+/, source)
    assert_match(/MAX_RECONCILE_POSITIONS = \d+/, source)
  end

  def test_update_goes_through_the_guarded_bulk_refresh_and_returns_to_the_page
    view = read('app/views/amanat_position_audit/reconcile.html.erb')
    assert_match(/refresh_project_amanat_position_summaries_path/, view)
    assert_match(/return_to: 'reconcile'/, view)
    assert_match(/updatable\?/, view)
    assert_match(/amanat_reconcile_path/, read('app/controllers/amanat_position_summary_controller.rb'))
  end
end
