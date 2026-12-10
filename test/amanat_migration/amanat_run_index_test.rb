# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/run_index'

class RunIndexTest < Minitest::Test
  class Db
    attr_accessor :ids, :queries, :table
    def initialize = (@ids = [10]; @queries = 0; @table = true)
    def data_source_exists?(_n) = @table
    def quote_table_name(n) = n
    def quote(v) = v.to_i
    def select_values(_s) = (@queries += 1; @ids)
    def select_value(s) = (@queries += 1; @ids.include?(s[/new_issue_id=(\d+)/, 1].to_i) ? 1 : nil)
  end
  Row = Struct.new(:id, :created_on) { def persisted? = true }

  def setup
    @db = Db.new
    Object.const_set(:Issue, Class.new) unless Object.const_defined?(:Issue)
    Issue.define_singleton_method(:connection) { RunIndexTest.db }
    self.class.db = @db
    RedmineAmanatMigration::RunIndex.invalidate!
  end
  class << self; attr_accessor :db; end

  def idx = RedmineAmanatMigration::RunIndex

  def test_old_unrelated_issue_costs_nothing_after_warmup
    old = Row.new(5, Time.now - 86_400)
    refute idx.migrated?(old)
    q = @db.queries
    100.times { refute idx.migrated?(Row.new(5, Time.now - 86_400)) }
    assert_equal q, @db.queries
  end

  def test_known_migrated_issue_is_found_from_cache
    assert idx.migrated?(Row.new(10, Time.now - 86_400))
    q = @db.queries
    assert idx.migrated?(Row.new(10, Time.now - 86_400))
    assert_equal q, @db.queries
  end

  def test_recent_issue_missing_from_cache_falls_back_to_database
    idx.ids
    @db.ids = [10, 11]
    assert idx.migrated?(Row.new(11, Time.now))
    refute idx.migrated?(Row.new(11, Time.now - 86_400)) # old + not cached: trusted cache, no DB
  end

  def test_invalidate_reloads
    idx.ids
    @db.ids = [10, 12]
    idx.invalidate!
    assert idx.migrated?(Row.new(12, Time.now - 86_400))
  end

  def test_missing_table_and_unsaved_issue
    @db.table = false
    refute idx.migrated?(Row.new(10, Time.now))
    refute idx.migrated?(nil)
  end
end

