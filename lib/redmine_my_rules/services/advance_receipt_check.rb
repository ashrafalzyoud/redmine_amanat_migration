# frozen_string_literal: true

require 'bigdecimal'

module RedmineMyRules
  module Services
    # Pure BigDecimal check for the advance receipt (وصل مقبوضات) amount against
    # the parent's referral balance. Readers are lambdas so the parent is only
    # read when the receipt amount actually changed, as before.
    module AdvanceReceiptCheck
      Result = Struct.new(:status, :balance, :remainder)

      module_function

      def evaluate(old_amount:, amount:, balance_reader:, paid_reader:)
        old = FinancialMath.decimal_or_zero(old_amount).round(3)
        new_amount = FinancialMath.decimal_or_zero(amount).round(3)
        return Result.new(:unchanged) if old == new_amount

        balance = FinancialMath.decimal_or_zero(balance_reader.call).round(3)
        paid = FinancialMath.decimal_or_zero(paid_reader.call).round(3)
        return Result.new(:exceeds, balance) if (paid + new_amount) - balance > 0

        Result.new(:ok, balance, balance - new_amount)
      end
    end
  end
end
