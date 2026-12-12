# frozen_string_literal: true

require_relative 'test_helper'

# Which status moves force the paid total to be rebuilt, and the
# apply-once guarantee of the delta path.
class StatusTransitionsTest < Minitest::Test
  R = RedmineMyRules::Services::TenderFinancialRefresh
  C = RedmineMyRules::Configuration
  Payment = Struct.new(:status_id, :status_id_before_last_save)

  def setup
    reset_settings!
    @paid = C.id(:statuses, :paid)
    @other = @paid + 1000
    @other2 = @paid + 2000
  end

  def involved?(now, before)
    R.paid_status_involved?(Payment.new(now, before))
  end

  def test_entering_paid_rebuilds_the_paid_total
    assert involved?(@paid, @other)
  end

  def test_leaving_paid_to_another_status_rebuilds_it
    assert involved?(@other, @paid)
  end

  def test_cancelling_a_paid_payment_rebuilds_it
    assert involved?(@other2, @paid)
  end

  def test_reopening_from_cancelled_does_not_touch_the_paid_total
    refute involved?(@other, @other2)
  end

  def test_creating_a_payment_directly_as_paid_counts
    assert involved?(@paid, 0)
  end

  def test_creating_a_payment_in_another_status_does_not
    refute involved?(@other, 0)
  end

  def test_a_payment_without_history_is_judged_by_its_current_status
    assert R.paid_status_involved?(Struct.new(:status_id).new(@paid))
    refute R.paid_status_involved?(Struct.new(:status_id).new(@other))
  end

  def test_a_forced_rebuild_always_includes_the_paid_total
    issue = Payment.new(@other, @other2)
    refute R.paid_status_involved?(issue)
    issue.instance_variable_set(:@redmine_my_rules_force_paid, true)
    assert R.paid_status_involved?(issue)
  end
end

class DeltaAppliedOnceTest < Minitest::Test
  D = RedmineMyRules::Services::FinancialDelta
  Rec = Struct.new(:id, :parent_id)

  def test_a_context_already_applied_is_not_applied_again
    issue = Object.new
    context = { position_id: 1, reserve_id: 2, parent_id: 9, applied: true, fields: {}, before: {} }
    issue.instance_variable_set(D::IVAR, context)
    issue.define_singleton_method(:parent_id) { 9 }
    position = Rec.new(1, 2)
    reserve = Rec.new(2, nil)
    assert_equal true, D.apply(issue, position, reserve)
  end

  def test_source_marks_the_context_as_applied_after_writing
    source = File.read(File.expand_path('../lib/redmine_my_rules/services/financial_delta.rb', __dir__))
    assert_match(/context\[:applied\] = true/, source)
    assert_operator source.index('context[:applied] = true'), :>, source.index('write(reserve.id, reserve_updates)')
  end
end
