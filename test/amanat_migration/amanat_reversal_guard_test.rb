# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/reversal'
class ReversalGuardTest < Minitest::Test
  def setup
    @guard = RedmineAmanatMigration::Reversal.allocate
    @state = {
      'issues' => [{'id'=>11,'parent_id'=>10,'lft'=>1,'rgt'=>2,'root_id'=>1,'updated_on'=>'x','lock_version'=>0,'status_id'=>3}],
      'custom_values' => [{'id'=>30,'customized_id'=>11,'custom_field_id'=>536,'value'=>'1'},
                          {'id'=>31,'customized_id'=>11,'custom_field_id'=>294,'value'=>'80'}],
      'attachments_new'=>[],'attachments_original'=>[],
      'watchers_new'=>[],'watchers_original'=>[],
      'relations_new'=>[],'relations_original'=>[],
      'extra_new'=>{},'extra_original'=>{}
    }
  end
  def test_numbering_and_tree_changes_on_clones_can_be_ignored
    changed = Marshal.load(Marshal.dump(@state))
    changed['issues'].first['lft'] = 400
    changed['issues'].first['lock_version'] = 2
    changed['custom_values'].first['value']='1450'
    assert_equal @guard.normalize_state(@state, editable_ids:[11]), @guard.normalize_state(changed, editable_ids:[11])
  end
  def test_financial_changes_and_new_attachments_are_detected
    changed = Marshal.load(Marshal.dump(@state))
    changed['custom_values'].last['value']='999'
    refute_equal @guard.normalize_state(@state, editable_ids:[11]), @guard.normalize_state(changed, editable_ids:[11])
    changed = Marshal.load(Marshal.dump(@state))
    changed['attachments_new'] << {'id'=>51}
    refute_equal @guard.normalize_state(@state, editable_ids:[11]), @guard.normalize_state(changed, editable_ids:[11])
  end
end

