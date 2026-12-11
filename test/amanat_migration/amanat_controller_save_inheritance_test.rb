# frozen_string_literal: true
# Tests the controller's actual Save entrypoint, not just the propagation helper.
require 'minitest/autorun'
begin
  require 'i18n'
  require 'active_record'
rescue LoadError => e
  puts "SKIP amanat_controller_save_inheritance_test (#{e.message}); run through the Redmine test bundle"
  exit 0
end
I18n.load_path << File.expand_path('../../config/locales/en.yml', __dir__)
require_relative '../../lib/redmine_amanat_migration/configuration'
require_relative '../../lib/redmine_amanat_migration/field_ids'
require_relative '../../lib/redmine_amanat_migration/run_index'
require_relative '../../lib/redmine_amanat_migration/numbering_inheritance'
require_relative '../../lib/redmine_amanat_migration/issues_controller_patch'

class << Time
  def current = now
end

class User
  def self.current = Struct.new(:id).new(50)
end

class FakeNumberDatabase
  attr_accessor :scenarios, :queries
  def initialize = (@scenarios = {}; @queries = 0)
  def data_source_exists?(name) = name == 'amanat_migration_runs'
  def quote_table_name(name) = name
  def quote(number) = number.to_i
  def select_values(_sql) = (@queries += 1; scenarios.keys)
  def select_value(sql)
    @queries += 1
    scenarios.key?(sql[/new_issue_id=(\d+)/, 1].to_i) ? 1 : nil
  end
  def select_one(sql)
    @queries += 1
    id = sql[/new_issue_id=(\d+)/, 1].to_i
    scenario = scenarios[id]
    scenario ? {'scenario' => scenario} : nil
  end
end

class Issue
  Row = Struct.new(:id, :parent_id, :project_id, :updated_on)
  class << self
    attr_accessor :nodes, :database
    def connection = database
    def where(filters) = Relation.new(filters)
    def transaction
      yield
    rescue ActiveRecord::Rollback
      nil
    end
  end
  class Relation
    def initialize(filters) = @filters = filters
    def order(*) = self
    def lock(*) = self
    def records
      Issue.nodes.select do |row|
        @filters.all? do |name, value|
          got = row.public_send(name)
          value.is_a?(Array) ? value.include?(got) : got == value
        end
      end
    end
    def pluck(name) = records.map { |row| row.public_send(name) }
    def update_all(attrs)
      records.each { |row| attrs.each { |name, value| row.public_send("#{name}=", value) } }
    end
  end
end

class CustomValue
  Row = Struct.new(:id, :customized_type, :customized_id, :custom_field_id, :value)
  class << self
    attr_accessor :rows
    def where(filters) = Relation.new(filters)
    def insert_all!(new_rows)
      new_rows.each do |attrs|
        self.rows << Row.new((rows.map(&:id).max || 0) + 1, attrs.fetch(:customized_type),
                             attrs.fetch(:customized_id), attrs.fetch(:custom_field_id), attrs.fetch(:value))
      end
    end
  end
  class Relation
    def initialize(filters) = @filters = filters
    def order(*) = self
    def lock(*) = self
    def records
      CustomValue.rows.select do |row|
        @filters.all? do |name, value|
          got = row.public_send(name)
          value.is_a?(Array) ? value.include?(got) : got == value
        end
      end
    end
    def pluck(*names) = records.map { |r| names.length == 1 ? r.public_send(names.first) : names.map { |n| r.public_send(n) } }
    def to_a = records
    def update_all(attrs)
      records.each { |r| attrs.each { |name, value| r.public_send("#{name}=", value) } }
    end
  end
end

module RedmineAmanatMigration
  module JournalWriter
    class << self
      attr_accessor :writes
      def snapshot(id) = {issue_id: id}
      def write!(issue_id:, user:, notes:, before:)
        writes << {id: issue_id, user: user.id, notes: notes, before: before}
      end
    end
  end
end

module RedmineAmanatMigration
  class Reversal
    class << self
      attr_accessor :sealed
      def initial_save_safe?(*) = true
      def seal_after_initial_save!(issue:, user:)
        self.sealed ||= []
        sealed << [issue.id, user.id]
        true
      end
    end
  end
end

class FakeIssuesController
  attr_accessor :issue, :save_return, :save_calls, :pending, :reject_after_save
  def initialize(issue)
    @issue = issue
    @save_return = true
    @save_calls = 0
    @pending = {}
  end
  private
  # Stands in for Redmine's own Save: stores the values typed in the edit form.
  def save_issue_with_child_records
    @save_calls += 1
    if save_return
      pending.each do |field_id, value|
        CustomValue.where(customized_type: 'Issue', customized_id: @issue.id, custom_field_id: field_id).update_all(value: value)
        unless CustomValue.rows.any? { |r| r.customized_id == @issue.id && r.custom_field_id == field_id }
          CustomValue.insert_all!([{customized_type: 'Issue', customized_id: @issue.id, custom_field_id: field_id, value: value}])
        end
      end
    end
    if reject_after_save
      @issue.errors.add(:base, 'أدخل رقم الالتزام الصحيح حسب قاعدة العمل')
      throw :abort
    end
    save_return
  end
end
FakeIssuesController.prepend(RedmineAmanatMigration::IssuesControllerPatch)

class ControllerSaveInheritanceTest < Minitest::Test
  SimpleIssue = Struct.new(:id, :project_id, :errors) do
    def persisted? = true
    def created_on = Time.at(0)
  end
  class IssueErrors
    attr_accessor :messages
    def initialize = @messages = []
    def add(_field, message) = messages << message
    def empty? = messages.empty?
  end
  def setup
    Issue.database = FakeNumberDatabase.new
    RedmineAmanatMigration::RunIndex.invalidate!
    Issue.database.scenarios[110] = 'open_only'
    Issue.nodes = [Issue::Row.new(110, 9, 1), Issue::Row.new(120, 110, 1),
                   Issue::Row.new(121, 110, 1), Issue::Row.new(300, 120, 1),
                   Issue::Row.new(301, 121, 1), Issue::Row.new(40, 9, 1),
                   Issue::Row.new(50, 40, 1)]
    CustomValue.rows = []
    RedmineAmanatMigration::JournalWriter.writes = []
    RedmineAmanatMigration::Reversal.sealed = []
    @issue = SimpleIssue.new(110, 1, IssueErrors.new)
    @controller = FakeIssuesController.new(@issue)
    @controller.pending = {536 => '0008', 537 => '0002', 418 => '0045'}
  end
  def saved(issue_id)
    CustomValue.rows.select { |r| r.customized_id == issue_id }.to_h { |r| [r.custom_field_id, r.value] }
  end
  def press_save
    @controller.send(:save_issue_with_child_records)
  end

  def test_real_controller_save_inherits_to_all_companies_and_payments
    assert_equal true, press_save
    assert_equal 1, @controller.save_calls
    assert_equal [[110, 50]], RedmineAmanatMigration::Reversal.sealed
    [120, 121, 300, 301].each do |child|
      assert_equal({536 => '0008', 537 => '0002', 418 => '0045'}, saved(child))
    end
    assert_equal({}, saved(40))
    assert_equal({}, saved(50))
    assert_equal [120, 121, 300, 301], RedmineAmanatMigration::JournalWriter.writes.map { |w| w[:id] }
    # A later Save that does NOT change the numbers writes nothing.
    assert_equal true, press_save
    assert_equal 4, RedmineAmanatMigration::JournalWriter.writes.size
  end

  def test_manual_fix_on_a_child_survives_an_unrelated_parent_edit
    press_save
    CustomValue.where(customized_type: 'Issue', customized_id: 120, custom_field_id: 536).update_all(value: 'manual')
    press_save
    assert_equal 'manual', saved(120)[536]
    assert_equal 4, RedmineAmanatMigration::JournalWriter.writes.size
  end

  def test_changed_parent_number_reaches_every_child
    press_save
    @controller.pending = {536 => '888'}
    press_save
    [120, 121, 300, 301].each { |child| assert_equal '888', saved(child)[536] }
    assert_equal 8, RedmineAmanatMigration::JournalWriter.writes.size
  end

  def test_one_company_no_payments_case_two
    Issue.database.scenarios[110] = 'companies_only'
    Issue.nodes.reject! { |row| [121, 300, 301].include?(row.id) }
    assert_equal true, press_save
    assert_equal({536 => '0008', 537 => '0002', 418 => '0045'}, saved(120))
    assert_equal [120], RedmineAmanatMigration::JournalWriter.writes.map { |w| w[:id] }
  end

  def test_save_failed_does_not_propagate
    @controller.save_return = false
    assert_equal false, press_save
    assert_equal({}, saved(120))
    assert_empty RedmineAmanatMigration::Reversal.sealed
  end

  def test_workflow_rejection_message_is_preserved_and_prevents_numbering
    @controller.reject_after_save = true
    assert_equal false, press_save
    assert_equal ['أدخل رقم الالتزام الصحيح حسب قاعدة العمل'], @issue.errors.messages
    assert_equal({}, saved(120))
    assert_empty RedmineAmanatMigration::Reversal.sealed
  end

  def test_missing_parent_field_is_validation_error_not_silent_success
    @controller.pending = {536 => '0008', 537 => '0002'}
    assert_equal false, press_save
    assert_equal({}, saved(120))
    assert @issue.errors.messages.any? { |m| m.include?('418') }
  end

  def test_regular_item_is_not_changed
    Issue.database.scenarios.clear
    RedmineAmanatMigration::RunIndex.invalidate!
    assert_equal true, press_save
    assert_equal({}, saved(120))
  end

  def test_ordinary_issue_costs_no_queries_after_the_cache_is_warm
    other = SimpleIssue.new(7777, 1, IssueErrors.new)
    @controller.issue = other
    press_save # warms the id cache (1 query)
    before = Issue.database.queries
    3.times { press_save }
    assert_equal before, Issue.database.queries
    assert_equal 4, @controller.save_calls
  end

  def test_freshly_migrated_item_is_recognised_even_when_cache_is_stale
    RedmineAmanatMigration::RunIndex.ids # cache built without issue 110
    Issue.database.scenarios[111] = 'open_only'
    fresh = Struct.new(:id, :created_on) { def persisted? = true }.new(111, Time.now)
    assert RedmineAmanatMigration::RunIndex.migrated?(fresh)
  end

  def test_all_company_scenarios_are_eligible
    %w[companies_only open_only closed_only mixed].each_with_index do |scenario, index|
      @controller.pending = {536 => "0008", 537 => "0002", 418 => "004#{index}"}
      Issue.database.scenarios[110] = scenario
      CustomValue.rows.reject! { |row| row.customized_id != 110 }
      RedmineAmanatMigration::RunIndex.invalidate!
      RedmineAmanatMigration::JournalWriter.writes = []
      assert_equal true, press_save
      [120, 121, 300, 301].each { |child| assert_equal "004#{index}", saved(child)[418] }
    end
  end
end

