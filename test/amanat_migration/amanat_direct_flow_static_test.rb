# frozen_string_literal: true
# Static contract checks, not a replacement for running against Redmine staging.
require 'minitest/autorun'
root = File.expand_path('../..', __dir__)
class DirectFlowStaticTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)

  def test_issue_toolbar_posts_without_preview_page
    markup = File.read(File.join(ROOT, 'app/views/hooks/redmine_amanat_migration/_action.html.erb'), encoding: 'UTF-8')
    assert_includes markup, 'form_tag create_issue_amanat_migration_path(issue), method: :post'
    refute_match(/issue_amanat_migration_path\(issue\)(?!,)/, markup)
  end

  def test_controller_executes_and_redirects_to_new_item_edit
    controller = File.read(File.join(ROOT, 'app/controllers/amanat_migrations_controller.rb'), encoding: 'UTF-8')
    method = controller.split('  def create', 2).last.split('  def audit_index', 2).first
    assert_includes method, 'engine.execute!'
    assert_includes method, 'edit_issue_path(result[:new_issue_id])'
    assert_includes method, "params[:acknowledge] == '1'"
    assert_includes method, 'engine.execute!(expected_digest: digest)'
  end

  def test_engine_applies_only_new_amanat_profile_and_clears_manual_numbers
    engine = File.read(File.join(ROOT, 'lib/redmine_amanat_migration/engine.rb'), encoding: 'UTF-8')
    assert_includes engine, 'duplicate_issue!(@source, @source.parent_id,'
    assert_includes engine, 'manual_fields_to_clear'
    assert_includes engine, 'Issue.find(issue_id).subject == @source.subject'
  end
end

