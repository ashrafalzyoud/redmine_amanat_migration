# frozen_string_literal: true

require_relative 'test_helper'

class IssueStatus
  def self.table_name = 'issue_statuses'
end

class IssueTreeTest < Minitest::Test
  Tree = RedmineMyRules::Services::IssueTree

  # Relation double: records the SQL-ish calls and answers exists?.
  class FakeRelation
    attr_reader :calls
    def initialize(open_exists) = (@open_exists = open_exists; @calls = [])
    def joins(arg) = (@calls << [:joins, arg]; self)
    def where(arg) = (@calls << [:where, arg]; self)
    def exists? = @open_exists
  end

  Child = Struct.new(:closed) { def closed? = closed }
  Issue = Struct.new(:descendants)

  def test_true_when_no_open_descendant_exists
    relation = FakeRelation.new(false)
    assert Tree.no_open_descendants?(Issue.new(relation))
    assert_includes relation.calls, [:where, { 'issue_statuses' => { is_closed: false } }]
  end

  def test_false_when_an_open_descendant_exists
    refute Tree.no_open_descendants?(Issue.new(FakeRelation.new(true)))
  end

  def test_array_fallback_matches_the_original_script_expression
    assert Tree.no_open_descendants?(Issue.new([Child.new(true), Child.new(true)]))
    refute Tree.no_open_descendants?(Issue.new([Child.new(true), Child.new(false)]))
    assert Tree.no_open_descendants?(Issue.new([]))
  end

  def test_scripts_no_longer_load_every_descendant
    Dir[File.join(PLUGIN_ROOT, 'workflows', '*.rb')].each do |path|
      refute_match(/descendants\.find/, File.read(path, encoding: 'UTF-8'), File.basename(path))
    end
  end
end
