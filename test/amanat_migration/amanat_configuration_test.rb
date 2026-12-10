# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/configuration'

# Standalone fakes. Full Redmine and database integration still require staging.
Status = Struct.new(:id, :name)
class Tracker
  def self.exists?(_id) = true
end
class IssueCustomField
  def self.exists?(_id) = true
end
class IssueStatus
  class << self
    attr_accessor :records
    def exists?(id) = records.any? { |record| record.id == id }
    def order(_value) = records
  end
end

class FakeAmanatConnection
  attr_accessor :has_table, :existing_run
  def initialize
    @has_table = false
    @existing_run = nil
  end
  def data_source_exists?(_name) = has_table
  def quote_table_name(table) = %Q{"#{table}"}
  def quote(value) = value.to_i.to_s
  def select_value(sql)
    raise 'unexpected query' unless sql.include?('source_issue_id=')
    existing_run
  end
end
class Issue
  class << self
    attr_accessor :test_connection
    def connection = test_connection
  end
end

module RedmineAmanatMigration
  class ConfigurationTest < Minitest::Test
    Node = Struct.new(:id, :tracker_id, :parent, :status_id, :type_value, keyword_init: true) do
      def parent_id = parent&.id
      def custom_field_value(_field_id) = type_value
    end

    def setup
      Issue.test_connection = FakeAmanatConnection.new
      IssueStatus.records = [
        Status.new(90, 'مرحل أمانات'), Status.new(91, 'مرحل امانات شركة'),
        Status.new(92, 'تسديد كلي للشركة'), Status.new(8, 'سددت المعاملة')
      ]
    end

    def settings
      { 'enabled' => '1', 'item_tracker_id' => '999', # deliberately stale from v0.9.1
        'company_tracker_id' => '', 'payment_tracker_id' => '',
        'tender_tracker_id' => '', 'item_migrated_status_id' => '',
        'company_migrated_status_id' => '', 'company_fully_paid_status_id' => '',
        'closed_payment_status_ids' => '', 'max_tree_nodes' => '10000' }
    end

    def hierarchy(item_tracker: 10, tender_tracker: 10, company_tracker: 10, payment_tracker: 10)
      tender = Node.new(id: 1, tracker_id: tender_tracker, status_id: 1, type_value: 'عطاء')
      item = Node.new(id: 2, tracker_id: item_tracker, parent: tender, status_id: 2, type_value: 'بند تسديد')
      company = Node.new(id: 3, tracker_id: company_tracker, parent: item, status_id: 3)
      payment = Node.new(id: 4, tracker_id: payment_tracker, parent: company, status_id: 4)
      [tender, item, company, payment]
    end

    def test_only_direct_tender_children_are_eligible
      tender, item, company, payment = hierarchy
      refute Configuration.eligible_item?(tender, settings)
      assert Configuration.eligible_item?(item, settings)
      refute Configuration.eligible_item?(company, settings)
      refute Configuration.eligible_item?(payment, settings)
    end

    def test_every_work_item_is_eligible_even_with_legacy_tracker_selected
      tender, item, company, payment = hierarchy(item_tracker: 10, tender_tracker: 20, company_tracker: 30, payment_tracker: 40)
      another_item = Node.new(id: 5, tracker_id: 50, parent: tender, status_id: 3)
      assert Configuration.eligible_item?(item, settings)
      assert Configuration.eligible_item?(another_item, settings)
      refute Configuration.eligible_item?(company, settings)
      refute Configuration.eligible_item?(payment, settings)
    end

    def test_tender_tracker_filter
      tender, item, = hierarchy(tender_tracker: 20)
      assert Configuration.eligible_item?(item, settings.merge('tender_tracker_id' => '20'))
      refute Configuration.eligible_item?(item, settings.merge('tender_tracker_id' => '10'))
    end

    def test_nested_tender_needs_explicit_opt_in
      root = Node.new(id: 1, tracker_id: 90, status_id: 1)
      tender = Node.new(id: 2, tracker_id: 20, parent: root, status_id: 1)
      item = Node.new(id: 3, tracker_id: 10, parent: tender, status_id: 2)
      cfg = settings.merge('tender_tracker_id' => '20')
      refute Configuration.eligible_item?(item, cfg)
      assert Configuration.eligible_item?(item, cfg.merge('allow_nested_tenders' => '1'))
    end

    def test_advanced_filter_only_when_opted_in
      _tender, item, company, = hierarchy
      cfg = settings.merge('item_tracker_id' => '900', 'item_kind_custom_field_id' => '51', 'item_kind_value' => 'بند تسديد')
      assert Configuration.eligible_item?(item, cfg)
      refute Configuration.eligible_item?(item, cfg.merge('advanced_item_filters' => '1'))
      cfg['item_tracker_id'] = '10'
      assert Configuration.eligible_item?(item, cfg.merge('advanced_item_filters' => '1'))
      item.type_value = 'عطاء'
      refute Configuration.eligible_item?(item, cfg.merge('advanced_item_filters' => '1'))
      refute Configuration.eligible_item?(company, cfg)
    end

    def test_hidden_when_disabled_or_already_migrated_via_status
      _tender, item, = hierarchy
      refute Configuration.eligible_item?(item, settings.merge('enabled' => '0'))
      item.status_id = 90
      refute Configuration.eligible_item?(item, settings)
    end

    def test_hide_an_amanat_tracker_even_without_audit_row
      _, item, = hierarchy
      item.tracker_id = 400
      config = settings.merge('amanat_target_tracker_id' => '400')
      refute Configuration.eligible_item?(item, config)
    end

    def test_hidden_if_run_already_in_audit_even_when_status_is_not_migrated
      _tender, item, = hierarchy
      Issue.test_connection.has_table = true
      Issue.test_connection.existing_run = 1
      refute Configuration.eligible_item?(item, settings)
      Issue.test_connection.existing_run = nil
      assert Configuration.eligible_item?(item, settings)
    end

    def test_all_three_statuses_autodetect_by_arabic_name_without_ids
      assert_equal 90, Configuration.status_id_for('item_migrated_status_id', settings)
      assert_equal 91, Configuration.status_id_for('company_migrated_status_id', settings)
      assert_equal 92, Configuration.status_id_for('company_fully_paid_status_id', settings)
      assert_equal [8], Configuration.closed_statuses(settings)
      assert Configuration.validate!(settings)
    end

    def test_explicit_status_selection_wins_over_name_match
      IssueStatus.records << Status.new(200, 'اسم مخصص آخر')
      assert_equal 200, Configuration.status_id_for('item_migrated_status_id', settings.merge('item_migrated_status_id' => '200'))
    end

    def test_missing_status_gives_explanatory_message_instead_of_id_error
      IssueStatus.records.reject! { |s| s.id == 90 }
      issue = hierarchy[1]
      assert Configuration.eligible_item?(issue, settings) # button visible for setup help
      error = assert_raises(ConfigurationError) { Configuration.validate!(settings) }
      assert_includes error.message, 'مرحل أمانات'
      refute_includes error.message, 'item_migrated_status_id غير محدد'
    end

    def test_ambiguous_status_requires_admin_choice
      IssueStatus.records << Status.new(190, 'مرحّل امانات')
      error = assert_raises(ConfigurationError) { Configuration.validate!(settings) }
      assert_includes error.message, 'عدة حالات'
    end

    def test_closed_status_must_be_unambiguous
      IssueStatus.records.reject! { |s| s.id == 8 }
      assert_raises(ConfigurationError) { Configuration.validate!(settings) }
      cfg = settings.merge('closed_payment_status_ids' => '9')
      assert_equal [9], Configuration.closed_statuses(cfg)
    end

    def test_company_and_payment_trackers_remain_optional
      _, _, company, payment = hierarchy
      assert Configuration.child_matches_role?(company, 'company_tracker_id', settings)
      assert Configuration.child_matches_role?(payment, 'payment_tracker_id', settings)
      refute Configuration.child_matches_role?(company, 'company_tracker_id', settings.merge('company_tracker_id' => '20'))
    end
  end
end

