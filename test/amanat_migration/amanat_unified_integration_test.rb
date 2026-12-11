# frozen_string_literal: true
Encoding.default_external = Encoding::UTF_8
require 'minitest/autorun'
require 'logger'
require 'pathname'
require 'tmpdir'
require 'stringio'
require 'fileutils'

module Rails
  def self.logger = (@logger ||= Logger.new(StringIO.new))
end
class Issue
  class << self
    attr_accessor :store
    def find_by(id:) = (store || {})[id]
  end
end
module RedmineMyRules
  module Configuration
    def self.id(category, name)
      { ['trackers', 'tender_financial_position'] => 184,
        ['trackers', 'tender_annual_reserve'] => 212 }.fetch([category.to_s, name.to_s])
    end
  end
  module Services
    class TenderFinancialRefresh
      RESULT_IVAR = :@refresh_result
      class << self
        attr_accessor :calls, :behaviour
        def call(issue)
          (self.calls ||= []) << issue.name
          raise 'boom' if behaviour.to_h[issue.name] == :raise
          issue.instance_variable_set(RESULT_IVAR, { status: behaviour.to_h.fetch(issue.name, :success), message: 'm' })
          behaviour.to_h.fetch(issue.name, :success)
        end
      end
    end
    class FinancialPositionCalculator
      class << self
        attr_accessor :calls
        def call(issue, rule, persist:)
          self.calls ||= []
          calls << [issue.id, rule, persist]
        end
      end
    end
  end
end

class AmanatFinancialFollowup
  class << self
    attr_accessor :created, :fail_with
    def create!(attrs)
      raise fail_with if fail_with
      (self.created ||= []) << attrs
    end
  end
end

unless Time.respond_to?(:current)
  class << Time
    def current = now
  end
end

ROOT = File.expand_path('../..', __dir__)
require_relative '../../lib/redmine_amanat_migration/post_migration_refresh'

class PostMigrationRefreshTest < Minitest::Test
  Fake = Struct.new(:name, :id, :tracker_id, :parent, :updated_columns) do
    def parent_id = parent&.id
    def update_column(*args)
      self.updated_columns ||= []
      updated_columns << args
    end
  end
  P = RedmineAmanatMigration::PostMigrationRefresh
  T = RedmineMyRules::Services::TenderFinancialRefresh

  def setup
    Issue.store = { 1 => Fake.new(:source), 2 => Fake.new(:new_item), 3 => Fake.new(:old_parent) }
    T.calls = []
    T.behaviour = {}
    RedmineMyRules::Services::FinancialPositionCalculator.calls = []
    AmanatFinancialFollowup.created = []
    AmanatFinancialFollowup.fail_with = nil
  end

  def test_success_refreshes_every_issue_once_in_order
    out = P.call(issue_ids: [1, 2, 2, nil, 'x', -4], operation: 'migration')
    assert_equal :success, out[:status]
    assert_equal %i[source new_item], T.calls
  end

  def test_one_failure_gives_partial_and_the_others_still_refresh
    T.behaviour = { source: :raise }
    out = P.call(issue_ids: [1, 2], operation: 'migration')
    assert_equal :partial, out[:status]
    assert_equal :error, out[:results].first[:status]
    assert_equal :success, out[:results].last[:status]
    assert_equal %i[source new_item], T.calls
  end

  def test_missing_issue_is_reported_not_raised
    Issue.store.delete(2)
    out = P.call(issue_ids: [1, 2], operation: 'reversal')
    assert_equal :partial, out[:status]
    assert_equal :missing, out[:results].last[:status]
  end

  def test_non_success_service_status_is_partial
    T.behaviour = { new_item: :skipped }
    assert_equal :partial, P.call(issue_ids: [1, 2], operation: 'migration')[:status]
  end

  def test_failure_records_a_pending_followup
    T.behaviour = { source: :raise }
    P.call(issue_ids: [1, 2], operation: 'migration')
    assert_equal 1, AmanatFinancialFollowup.created.size
    assert_equal 'pending', AmanatFinancialFollowup.created.first[:state]
  end

  def test_followup_storage_failure_keeps_partial_status
    T.behaviour = { source: :raise }
    AmanatFinancialFollowup.fail_with = RuntimeError.new('table missing')
    out = P.call(issue_ids: [1, 2], operation: 'migration')
    assert_equal :partial, out[:status]
    assert_includes out[:followup_error], 'table missing'
  end

  def test_tender_refresh_keeps_source_issue_in_order
    out = P.call(issue_ids: [1], operation: 'reversal')
    assert_equal :success, out[:status]
    assert_equal %i[source], T.calls
  end

  def test_financial_parent_refresh_recalculates_position_184_and_parent_212
    reserve = Fake.new(:reserve, 3, 212, nil, [])
    position = Fake.new(:position, 4, 184, reserve, [])
    Issue.store[4] = position

    out = P.call(issue_ids: [], financial_position_ids: [4], operation: 'reversal')

    assert_equal :success, out[:status]
    assert_equal [[4, 'حساب الموقف المالي جديد 1', true],
                  [3, 'حساب المخصص السنوي الاجمالي', true]],
                 RedmineMyRules::Services::FinancialPositionCalculator.calls
    assert_equal :updated_on, position.updated_columns.first.first
    assert_equal :updated_on, reserve.updated_columns.first.first
  end
end

class UnifiedPluginStaticTest < Minitest::Test
  def read(path) = File.read(File.join(ROOT, path), encoding: 'UTF-8')

  def test_reversal_resolves_financial_position_from_relation_or_my_rules_matcher
    code = read('lib/redmine_amanat_migration/reversal.rb')
    assert_includes code, 'financial_position_ids_for_reversal('
    assert_includes code, "Issue.where(id: linked_ids, tracker_id: position_tracker_id).pluck(:id)"
    assert_includes code, 'TenderFinancialRefresh.financial_position_for(issue)'
    assert_includes code, "financial_position_ids: result['financial_position_ids']"
    refute_includes code, 'former_parent_id'
    assert_includes read('lib/redmine_amanat_migration/post_migration_refresh.rb'), 'FinancialPositionCalculator'
    assert_includes read('lib/redmine_my_rules/services/tender_financial_refresh.rb'), 'def self.financial_position_for(issue)'
  end

  def test_init_refuses_to_boot_next_to_the_old_rules_plugin
    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p(File.join(dir, 'plugins', 'redmine_my_rules'))
      Rails.define_singleton_method(:root) { Pathname.new(dir) }
      error = assert_raises(RuntimeError) { load File.join(ROOT, 'init.rb') }
      assert_includes error.message, 'Remove plugins/redmine_my_rules'
    end
  end

  def test_dashboard_ids_come_from_the_shared_registry_with_unchanged_values
    require_relative '../../lib/redmine_amanat_migration/project_dashboard'
    d = RedmineAmanatMigration::ProjectDashboard
    assert_equal({ observed: 456, referral: 458, paid: 459, unpaid: 460, savings: 465, submitted: 488 }, d::SUMMARY_FIELDS)
    assert_equal 454, d::OVERVIEW_FIELDS[:annual_budget]
    assert_equal 16, d::ANNUAL_RESERVE_FIELDS.size
    assert_equal 566, d::ANNUAL_RESERVE_FIELDS[:annual_total]
    assert_equal [212, 448, 541, 719, '1434', 126, 128],
                 [d::ANNUAL_RESERVE_TRACKER_ID, d::TYPE_FIELD_ID, d::BUDGET_KEY_FIELD_ID,
                  d::BUDGET_WORK_ITEM_CLASS_FIELD_ID, d::BUDGET_WORK_ITEM_CLASS_VALUE,
                  d::COMPANY_TRACKER_ID, d::PAYMENT_TRACKER_ID]
    code = read('lib/redmine_amanat_migration/project_dashboard.rb').lines.reject { |l| l.strip.start_with?('#') }.join
    refute_match(/\b(456|719|1434|566)\b/, code)
  end

  def test_position_calculator_has_no_hardcoded_position_reserve_trackers_or_annual_total_field
    code = read('lib/redmine_my_rules/services/financial_position_calculator.rb')
    refute_match(/tracker_id: (184|212)\b/, code)
    refute_match(/custom_field_id: 566\b/, code)
  end

  def test_planner_mixed_unpaid_follows_the_referral_minus_paid_rule
    code = read('lib/redmine_amanat_migration/planner.rb')
    refute_match(/FIELDS\[:unpaid\] => fmt\(raised_total\)\s*,\s*savings_field_id/, code)
  end
end
