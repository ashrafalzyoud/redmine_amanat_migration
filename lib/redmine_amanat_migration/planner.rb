# frozen_string_literal: true
# Framework-independent business matrix; all amounts are strings in the DB.
require 'bigdecimal'
require_relative 'field_ids'
module RedmineAmanatMigration
  class Planner
    # Hash-like view over the configurable financial field IDs (see FieldIds).
    # Defaults are the IDs confirmed for the original installation.
    module FinancialFields
      module_function
      def [](name) = FieldIds.financial[name]
      def fetch(name, *default, &block) = FieldIds.financial.fetch(name, *default, &block)
      def values = FieldIds.financial_ids
    end
    FIELDS = FinancialFields
    CASES = {
      no_company: 'الحالة 1: بند بلا شركات',
      companies_only: 'الحالة 2: شركات بلا دفعات',
      open_only: 'الحالة 3: دفعات مفتوحة فقط',
      closed_only: 'الحالة 4: دفعات مغلقة فقط',
      mixed: 'الحالة 5: دفعات مفتوحة ومغلقة'
    }.freeze

    attr_reader :item, :companies, :closed_ids, :options, :scenario

    # Each item/company/payment is {id:, status_id:, cf: {68 => '...', ...}}.
    # A company structure is {issue: {...}, payments: [{...}, ...]}.
    def initialize(item:, companies:, closed_ids:, options:, scenario: nil, canceled_ids: [])
      @item = item
      @companies = companies
      @closed_ids = closed_ids.map(&:to_i)
      @canceled_ids = canceled_ids.map(&:to_i)
      @options = options
      statuses = companies.flat_map { |c| c.fetch(:payments).map { |p| @closed_ids.include?(p.fetch(:status_id).to_i) } }
      @scenario = scenario || if companies.empty?
                    :no_company
                  elsif statuses.empty?
                    :companies_only
                  elsif statuses.all?
                    :closed_only
                  elsif statuses.none?
                    :open_only
                  else
                    :mixed
                  end
    end

    # Case 4 only: a finished company is not cloned and never contributes to
    # either item's financial totals. A company with closed payments and zero
    # remaining debt is fully settled even if the workflow status lags behind.
    # Companies with NO payments must remain eligible for case 4, as requested.
    def case_four_eligible?(company)
      return true unless scenario == :closed_only
      source = company.fetch(:issue)
      return false if excluded_company_status_ids.include?(source.fetch(:status_id).to_i)
      return false if source[:redmine_closed] == true
      return false if company.fetch(:payments).any? && amount(source, :unpaid) <= 0
      true
    end

    def case_four_companies
      return companies unless scenario == :closed_only
      companies.select { |company| case_four_eligible?(company) }
    end

    def case_four_paid_total
      case_four_companies.sum { |company| amount(company.fetch(:issue), :paid) }
    end

    def case_four_remaining_total
      case_four_companies.sum do |company|
        if company.fetch(:payments).empty?
          amount(company.fetch(:issue), :award)
        else
          amount(company.fetch(:issue), :unpaid)
        end
      end
    end

    def self.amount(record, field)
      field_id = FIELDS.fetch(field)
      values = record.fetch(:cf, {})
      raise Error, "الحقل المالي ##{field_id} غير موجود في Issue ##{record[:id]}" unless values.key?(field_id)
      raw = values.fetch(field_id)
      raise Error, "القيمة الرقمية فارغة في Issue ##{record[:id]} للحقل #{field_id}" if raw.to_s.strip.empty?
      value = BigDecimal(raw.to_s.strip)
      raise Error, "القيمة الرقمية غير محدودة في Issue ##{record[:id]} للحقل #{field_id}" unless value.finite?
      value
    rescue ArgumentError
      raise Error, "القيمة الرقمية غير صالحة في Issue ##{record[:id]} للحقل #{FIELDS.fetch(field)}"
    end

    def amount(record, field)
      self.class.amount(record, field)
    end

    def fmt(number)
      text = BigDecimal(number.to_s).to_s('F')
      text.include?('.') ? text.sub(/0+\z/, '').sub(/\.\z/, '') : text
    end

    def item_old
      fields = { status_id: options.fetch(:item_migrated_status_id) }
      if scenario == :companies_only
        # Case 2 only: clear the original item's reserved amount and award,
        # along with the already agreed unpaid amount and savings.
        return fields.merge(FIELDS[:budget] => '0', FIELDS[:award] => '0',
                            FIELDS[:unpaid] => '0', savings_field_id => '0')
      end
      if scenario == :no_company
        fields[FIELDS[:budget]] = '0'
        fields[FIELDS[:unpaid]] = '0'
      end
      # Case 3 only: the migrated original retains its status change, but all
      # four agreed remaining financial fields are forced to literal zero.
      # Apply other configured rules first so no rule can undo these zeros.
      if scenario == :open_only
        return apply_item_rules(fields, :old).merge(
          FIELDS[:budget] => '0', FIELDS[:award] => '0',
          FIELDS[:unpaid] => '0', FIELDS[:raised] => '0', savings_field_id => '0'
        )
      end
      if scenario == :mixed
        paid = fmt(amount(item, :paid))
        return {status_id: options.fetch(:item_migrated_status_id),
                FIELDS[:budget] => paid, FIELDS[:award] => paid,
                FIELDS[:raised] => paid, FIELDS[:unpaid] => '0',
                savings_field_id => '0'}
      end
      if scenario == :closed_only
        # Case 4: the old item retains the amount already paid by participating
        # companies. The skipped/closed companies are excluded from this sum.
        paid = fmt(case_four_paid_total)
        return apply_item_rules(fields, :old).merge(
          FIELDS[:budget] => paid, FIELDS[:award] => paid,
          FIELDS[:raised] => paid, FIELDS[:unpaid] => '0',
          savings_field_id => '0'
        )
      end
      apply_item_rules(fields, :old)
    end

    def item_new
      if scenario == :companies_only
        # The NEW item receives the original award as its reserved budget.
        # Do not touch any additional field in this scenario.
        return { FIELDS[:budget] => fmt(amount(item, :award)),
                 FIELDS[:unpaid] => '0', savings_field_id => '0' }
      end
      fields = case scenario
      when :closed_only
        v = fmt(case_four_remaining_total)
        { FIELDS[:award] => v, FIELDS[:budget] => v, FIELDS[:unpaid] => v,
          FIELDS[:raised] => '0', FIELDS[:paid] => '0' }
      when :mixed
        award_total = companies.sum { |company| mixed_company_award(company) }
        raised_total = companies.sum do |company|
          company.fetch(:payments).reject { |p| closed?(p) }.sum { |p| amount(p, :raised) }
        end
        { FIELDS[:budget] => fmt(award_total), FIELDS[:award] => fmt(award_total),
          FIELDS[:raised] => fmt(raised_total), FIELDS[:paid] => '0',
          FIELDS[:unpaid] => fmt(raised_total) }
      else
        {}
      end
      fields = apply_item_rules(fields, :new)
      if scenario == :closed_only
        # Case 4 only: preserve the PRE-migration unpaid amount for both
        # the award and budget, and force the requested zeros even if an
        # old admin financial rule would otherwise override these values.
        remaining = fmt(case_four_remaining_total)
        return fields.merge(FIELDS[:award] => remaining,
                            FIELDS[:budget] => remaining, FIELDS[:unpaid] => remaining,
                            FIELDS[:raised] => '0', FIELDS[:paid] => '0',
                            savings_field_id => '0')
      end
      if scenario == :mixed
        award_total = companies.sum { |company| mixed_company_award(company) }
        raised_total = companies.sum { |company| company.fetch(:payments).reject { |p| closed?(p) }.sum { |p| amount(p, :raised) } }
        return fields.merge(FIELDS[:budget] => fmt(award_total), FIELDS[:award] => fmt(award_total),
                            FIELDS[:raised] => fmt(raised_total), FIELDS[:paid] => '0',
                            FIELDS[:unpaid] => fmt(award_total), savings_field_id => '0')
      end
      if scenario == :open_only
        # Case 3 only: the reserved budget must equal the NEW item's award.
        # The new award is copied from the original unless an existing admin
        # financial rule explicitly sets it to another value.
        award_on_new_item = fields.fetch(FIELDS[:award]) { fmt(amount(item, :award)) }
        return fields.merge(FIELDS[:budget] => award_on_new_item,
                            savings_field_id => '0')
      end
      fields
    end

    def apply_item_rules(fields, side)
      rules = options.fetch(:item_financial_rules, {}).fetch(scenario.to_s, {}).fetch(side.to_s, {})
      rules.each do |target, action|
        next if action.to_s.empty? || action == "default"
        field_id = Integer(target)
        if action == "zero"
          fields[field_id] = "0"
        else
          source_id = action == "same" ? field_id : Integer(action.delete_prefix("field:"))
          source = item.fetch(:cf)
          raise Error, "حقل المصدر المالي ##{source_id} غير موجود في البند ##{item[:id]}" unless source.key?(source_id)
          fields[field_id] = source.fetch(source_id).to_s
        end
      end
      fields
    end

    def savings_field_id
      id = options[:savings_field_id].to_i
      raise Error, 'لم يتم تحديد حقل الوفر المالي للحالة الثانية' unless id.positive? && !FIELDS.values.include?(id)
      id
    end

    def closed?(payment)
      closed_ids.include?(payment.fetch(:status_id).to_i)
    end

    def paid_closed?(payment)
      closed?(payment) && !@canceled_ids.include?(payment.fetch(:status_id).to_i)
    end

    # Case 5: totals come from the ORIGINAL company and its ORIGINAL payments.
    # Closed payments are not moved or rewritten. Fully settled companies are
    # excluded by Engine before the migration is executed.
    def mixed_company_award(company)
      source = company.fetch(:issue)
      payments = company.fetch(:payments)
      return amount(source, :award) if payments.empty?
      open = payments.reject { |p| closed?(p) }
      return amount(source, :unpaid) if open.empty? # Closed-only, residual balance
      return amount(source, :unpaid) if open.length == payments.length # Open-only
      original_award = amount(source, :award)
      paid_closed = payments.select { |p| paid_closed?(p) }.sum { |p| amount(p, :paid) }
      result = original_award - paid_closed
      raise Error, "إحالة شركة ##{source[:id]} بعد خصم الدفعات المغلقة سالبة" if result < 0
      result
    end

    def mixed_payment_award(company)
      source = company.fetch(:issue)
      paid_closed = company.fetch(:payments).select { |p| paid_closed?(p) }.sum { |p| amount(p, :paid) }
      residual = amount(source, :award) - paid_closed
      raise Error, "إحالة دفعة شركة ##{source[:id]} بعد الخصم سالبة" if residual < 0
      residual
    end

    def mixed_company_eligible?(company)
      return true unless scenario == :mixed
      source = company.fetch(:issue)
      return false if excluded_company_status_ids.include?(source.fetch(:status_id).to_i)
      return false if source[:redmine_closed] == true
      payments = company.fetch(:payments)
      return false if payments.any? && payments.all? { |p| closed?(p) } && amount(source, :unpaid) <= 0
      true
    end

    def excluded_company_status_ids
      configured = Array(options[:company_excluded_status_ids]).map(&:to_i)
      paid = options[:company_fully_paid_status_id].to_i
      (configured + [paid.positive? ? paid : nil].compact).uniq
    end

    def company_new(company)
      source = company.fetch(:issue)
      return {} if scenario == :no_company || scenario == :companies_only || scenario == :open_only
      if scenario == :closed_only
        raise Error, "شركة مغلقة لا يجوز ترحيلها ##{source[:id]}" unless case_four_eligible?(company)
        transferred = company.fetch(:payments).empty? ? amount(source, :award) : amount(source, :unpaid)
        return { FIELDS[:award] => fmt(transferred), FIELDS[:unpaid] => fmt(transferred),
                 FIELDS[:raised] => '0', FIELDS[:paid] => '0' }
      end
      if scenario == :mixed
        payments = company.fetch(:payments)
        return {} if payments.empty? # Company with no payments is an exact clone
        open = payments.reject { |p| closed?(p) }
        award = fmt(mixed_company_award(company))
        return { FIELDS[:award] => award, FIELDS[:unpaid] => award,
                 FIELDS[:raised] => fmt(open.sum { |p| amount(p, :raised) }),
                 FIELDS[:paid] => '0' }
      end
      open = company.fetch(:payments).reject { |p| closed?(p) }
      { FIELDS[:award] => fmt(amount(source, :unpaid)), FIELDS[:raised] => fmt(open.sum { |p| amount(p, :raised) }) }
    end

    def company_old(company)
      source = company.fetch(:issue)
      return { status_id: options.fetch(:company_migrated_status_id), FIELDS[:unpaid] => '0',
               FIELDS[:award] => '0' } if scenario == :companies_only
      return { status_id: options.fetch(:company_migrated_status_id), FIELDS[:award] => '0', FIELDS[:raised] => '0', FIELDS[:unpaid] => '0' } if scenario == :open_only
      paid = fmt(amount(source, :paid))
      if scenario == :closed_only
        raise Error, "شركة مغلقة لا يجوز تعديلها ##{source[:id]}" unless case_four_eligible?(company)
        if company.fetch(:payments).empty?
          # Company without payments inside a case-four item: case-two style
          # clearing applies only to this company, without changing cases 1-3.
          return { status_id: options.fetch(:company_migrated_status_id),
                   FIELDS[:raised] => '0', FIELDS[:paid] => '0',
                   FIELDS[:award] => '0', FIELDS[:unpaid] => '0', savings_field_id => '0' }
        end
        # Company with closed payments and residual unpaid: preserve its paid
        # amount; transfer only the residual to its NEW company.
        return { status_id: options.fetch(:company_migrated_status_id),
                 FIELDS[:unpaid] => '0', FIELDS[:award] => paid,
                 FIELDS[:raised] => paid, savings_field_id => '0' }
      end
      if scenario == :mixed
        payments = company.fetch(:payments)
        if payments.empty? || payments.all? { |p| !closed?(p) }
          return {status_id: options.fetch(:company_migrated_status_id),
                  FIELDS[:raised] => '0', FIELDS[:paid] => '0',
                  FIELDS[:award] => '0', FIELDS[:unpaid] => '0'}
        end
        return {status_id: options.fetch(:company_migrated_status_id),
                FIELDS[:raised] => paid, FIELDS[:award] => paid,
                FIELDS[:unpaid] => '0'}
      end
      { status_id: options.fetch(:company_migrated_status_id), FIELDS[:raised] => paid, FIELDS[:award] => paid, FIELDS[:unpaid] => paid }
    end

    # Only the given CF changes. Status, other CFs, files, project stay intact.
    def payment_update(company, payment)
      # Case 4: closed payments remain under the OLD company unchanged.
      return {} if scenario == :closed_only
      if scenario == :mixed
        return {} if closed?(payment) # Absolutely no changes to closed payments
        remaining_award = fmt(mixed_payment_award(company))
        { FIELDS[:award] => remaining_award, FIELDS[:paid] => '0',
          FIELDS[:unpaid] => remaining_award }
      else
        # Open payments move as the same issue to the new company. Preserve
        # their existing workflow status in scenarios without financial rewrites.
        {}
      end
    end

    def move?(payment)
      !closed?(payment)
    end

    def totals
      ps = companies.flat_map { |c| c.fetch(:payments) }
      { companies: companies.length, payments: ps.length,
        open_payments: ps.count { |p| move?(p) }, closed_payments: ps.count { |p| closed?(p) } }
    end
  end
end
