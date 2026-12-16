# frozen_string_literal: true

require_relative 'test_helper'

class CustomValue
  class << self
    attr_accessor :unpaid

    def where(**)
      self
    end

    def pick(_column)
      unpaid
    end
  end
end

class Issue
  class << self
    attr_accessor :records

    def find_by(id:)
      records[id]
    end
  end
end

class DirectPurchaseStatusTest < Minitest::Test
  Company = Struct.new(:id, :status_id, :updated_to) do
    def update(status_id:)
      self.status_id = status_id
      self.updated_to = status_id
      true
    end

    def errors = Struct.new(:full_messages).new([])
  end

  Invoice = Struct.new(:tracker_id, :status_id, :parent_id)

  SOURCE = File.read(File.expand_path('../workflows/direct_purchase/after_save/009_طريقة_احتساب_فاتورة_الشراء_المباشر_after_save.rb', __dir__))

  def run_rule(invoice, unpaid, company_status: 7)
    company = Company.new(5, company_status, nil)
    Issue.records = { 5 => company }
    CustomValue.unpaid = unpaid
    invoice.instance_eval(SOURCE)
    company
  end

  def test_company_is_fully_paid_when_nothing_is_unpaid
    assert_equal 8, run_rule(Invoice.new(162, 33, 5), '0.0').status_id
    assert_equal 8, run_rule(Invoice.new(162, 33, 5), '-1.5').status_id
  end

  def test_company_stays_in_progress_while_amount_is_unpaid
    assert_equal 7, run_rule(Invoice.new(162, 33, 5), '120.5', company_status: 8).status_id
  end

  def test_unchanged_status_is_not_saved_again
    assert_nil run_rule(Invoice.new(162, 33, 5), '10.0').updated_to
  end

  def test_other_trackers_statuses_or_missing_values_do_nothing
    assert_nil run_rule(Invoice.new(160, 33, 5), '0').updated_to
    assert_nil run_rule(Invoice.new(162, 1, 5), '0').updated_to
    assert_nil run_rule(Invoice.new(162, 33, nil), '0').updated_to
    assert_nil run_rule(Invoice.new(162, 33, 5), nil).updated_to
  end
end
