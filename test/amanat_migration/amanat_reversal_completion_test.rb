# frozen_string_literal: true
require 'minitest/autorun'
require_relative '../../lib/redmine_amanat_migration/reversal'

class ReversalCompletionTest < Minitest::Test
  def setup
    @guard = RedmineAmanatMigration::Reversal.allocate
    @baseline = {
      'issues' => [
        {'id'=>1,'parent_id'=>50,'project_id'=>5,'status_id'=>90,'root_id'=>50,'lft'=>1,'rgt'=>4,'updated_on'=>'before'},
        {'id'=>2,'parent_id'=>4,'project_id'=>5,'status_id'=>8,'root_id'=>50,'lft'=>4,'rgt'=>5,'updated_on'=>'before'},
        {'id'=>3,'parent_id'=>50,'project_id'=>5,'status_id'=>7,'root_id'=>50,'lft'=>5,'rgt'=>6,'updated_on'=>'before'},
        {'id'=>4,'parent_id'=>3,'project_id'=>5,'status_id'=>7,'root_id'=>50,'lft'=>6,'rgt'=>7,'updated_on'=>'before'}
      ],
      'custom_values' => [
        {'id'=>101,'customized_id'=>1,'custom_field_id'=>294,'value'=>'0'},
        {'id'=>102,'customized_id'=>2,'custom_field_id'=>536,'value'=>''},
        {'id'=>103,'customized_id'=>2,'custom_field_id'=>293,'value'=>'40'},
        {'id'=>104,'customized_id'=>3,'custom_field_id'=>536,'value'=>''},
        {'id'=>105,'customized_id'=>3,'custom_field_id'=>294,'value'=>'40'},
        {'id'=>106,'customized_id'=>4,'custom_field_id'=>536,'value'=>''}
      ],
      'attachments_new'=> [{'id'=>7,'container_id'=>3}], 'attachments_original'=>[],
      'watchers_new'=>[], 'watchers_original'=>[], 'relations_new'=>[], 'relations_original'=>[],
      'extra_new'=>{}, 'extra_original'=>{}
    }
  end

  def edit
    Marshal.load(Marshal.dump(@baseline))
  end

  def safe?(candidate)
    @guard.safe_initial_completion?(@baseline, candidate, original_ids:[1,2], new_ids:[3,4], moved_ids:[2])
  end

  def test_legitimate_first_save_numbering_and_new_issue_custom_field
    next_state = edit
    next_state['custom_values'].find { |x| x['id']==102 }['value']='0003' # moved payment
    next_state['custom_values'].find { |x| x['id']==104 }['value']='0003' # new item
    next_state['custom_values'].find { |x| x['id']==105 }['value']='41'   # user form for new item
    next_state['custom_values'] << {'id'=>107,'customized_id'=>4,'custom_field_id'=>537,'value'=>'0002'}
    next_state['issues'][2]['updated_on']='later'
    assert safe?(next_state)
    # Once sealed, even future numbering edits must be visible as changes.
    refute_equal @guard.normalize_state(@baseline), @guard.normalize_state(next_state)
  end

  def test_old_item_financial_change_is_never_silently_accepted
    candidate=edit
    candidate['custom_values'][0]['value']='999'
    refute safe?(candidate)
  end

  def test_moved_payment_financial_change_is_never_silently_accepted
    candidate=edit
    candidate['custom_values'].find { |x| x['id']==103 }['value']='999'
    refute safe?(candidate)
  end

  def test_changes_to_files_and_links_block_seal
    %w[attachments_new attachments_original watchers_new relations_new].each do |name|
      candidate=edit
      candidate[name] << {'id'=>1000}
      refute safe?(candidate), name
    end
    candidate=edit
    candidate['extra_new']['purchase_links:issue_id'] = [{'id'=>1}]
    refute safe?(candidate)
  end

  def test_clone_reparent_blocks_seal
    candidate=edit
    candidate['issues'][3]['parent_id'] = 999
    refute safe?(candidate)
  end

  def test_reference_journals_are_append_only_static_contract
    code = File.read(File.expand_path('../../lib/redmine_amanat_migration/reversal.rb', __dir__), encoding: 'UTF-8')
    refute_match(/remove_rows!\('journals'/, code)
    refute_match(/remove_where!\('journal_details'/, code)
    assert_includes code, 'JournalWriter.write!'
    assert_includes code, 'تم التراجع عن ترحيل الأمانات'
    assert_includes code, "payload['completed_at']"
    assert_includes code, 'legacy_existing_ids'
  end
end

