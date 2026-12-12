# frozen_string_literal: true

require 'bigdecimal'

module RedmineAmanatMigration
  # Read-only table for one financial position (184): one block per item with
  # two lines. Line 1 is what the item stores; line 2 is the actual value
  # rebuilt from its companies and payments. Equal lines need no update.
  class PositionSummary
    ROLES = %i[observed referral paid unpaid submitted].freeze
    POSITION_FIELDS = { observed: 456, referral: 458, paid: 459, unpaid: 460, submitted: 488 }.freeze
    TOLERANCE = BigDecimal('0.001')
    MAX_ITEMS = 500

    # `tender_family` is true whenever the project has a financial family whose
    # actual values can be rebuilt (tenders, advances or direct purchase);
    # `family` names it.
    Result = Struct.new(:position, :rows, :totals, :position_values, :differences, :truncated, :tender_family, :annual_budget, :family, keyword_init: true)

    def self.decimal(value)
      text = value.to_s.strip
      text.empty? ? BigDecimal('0') : BigDecimal(text)
    rescue ArgumentError
      BigDecimal('0')
    end

    # Roles whose two values differ by more than the tolerance.
    def self.differing_roles(stored, actual)
      ROLES.select { |role| (decimal(stored[role]) - decimal(actual[role])).abs >= TOLERANCE }
    end

    # The unpaid rule of the workflow «الغير مسدد والمسدد تعبئة الحقول»:
    # nothing referred and nothing paid -> the whole observed value is unpaid;
    # otherwise referral - paid.
    def self.unpaid_for(observed, referral, paid)
      referral.zero? && paid.zero? ? observed : referral - paid
    end

    # Actual values of an item from its branches. `companies` is a list of
    # { referral:, payments: [{ paid:, submitted:, paid_status: }] }.
    def self.actual_from_branches(observed, companies)
      referral = companies.sum(BigDecimal('0')) { |c| decimal(c[:referral]) }
      payments = companies.flat_map { |c| c[:payments] }
      paid = payments.select { |p| p[:paid_status] }.sum(BigDecimal('0')) { |p| decimal(p[:paid]) }
      submitted = payments.sum(BigDecimal('0')) { |p| decimal(p[:submitted]) }
      { observed: decimal(observed), referral: referral, paid: paid,
        unpaid: unpaid_for(decimal(observed), referral, paid), submitted: submitted }
    end

    def self.sum_rows(rows, key)
      ROLES.to_h { |role| [role, rows.sum(BigDecimal('0')) { |row| decimal(row[key][role]) }] }
    end

    # What a position needs, from a finished summary: the actual totals of its
    # items (tender projects), the items whose two lines differ, and whether the
    # position's own written values differ from what its items give.
    Status = Struct.new(:actual_totals, :differing_items, :position_differs, :needs_update, :blocked_reason, keyword_init: true) do
      def blocked? = !blocked_reason.nil?
      def updatable? = needs_update && !blocked?
    end

    def self.status_for(result)
      differing = result.rows.select { |row| row[:actual] && row[:differing].any? }
      actual_totals = nil
      if result.tender_family && result.rows.any?
        actual_totals = sum_rows(result.rows.map { |row| { actual: row[:actual] || row[:stored] } }, :actual)
      end
      reference = actual_totals || result.totals
      position_differs = differing_roles(result.position_values, reference).any?
      Status.new(actual_totals: actual_totals, differing_items: differing, position_differs: position_differs,
                 needs_update: differing.any? || position_differs, blocked_reason: blocked_reason(result, reference))
    end

    # An update that would push the position's observed total past its annual
    # allocation is never applied automatically: the numbers need a human look
    # (usually one item with a mistyped value). Returns nil when it is fine.
    def self.blocked_reason(result, reference)
      annual = result.annual_budget
      return nil unless annual && annual.positive?

      observed = decimal(reference[:observed])
      return nil unless observed > annual + TOLERANCE

      biggest = result.rows.max_by { |row| decimal(row[:stored][:observed]) }
      detail = biggest ? " أكبر بند ##{biggest[:issue].id} مرصوده #{decimal(biggest[:stored][:observed]).round(3).to_s('F')}." : ''
      "المرصود الفعلي #{observed.round(3).to_s('F')} أكبر من المخصص السنوي #{annual.round(3).to_s('F')}.#{detail} صحّح الرقم في البند أولاً."
    end

    # Rebuilds every differing item bottom-up, then refreshes the position and
    # its reserve. Stops at the first failure (each item is all-or-nothing).
    # { ok:, items:, failed_item_id:, message: }
    def self.refresh!(result, status = status_for(result))
      return { ok: false, items: 0, failed_item_id: nil, blocked: true, message: status.blocked_reason } if status.blocked?

      rebuilt = 0
      status.differing_items.each do |row|
        outcome = RedmineMyRules::Services::ItemRebuild.call(row[:issue])
        unless outcome[:ok]
          return { ok: false, items: rebuilt, failed_item_id: row[:issue].id, message: outcome[:message] }
        end

        rebuilt += 1
      end
      position = result.position
      refresh = RedmineMyRules::Services::TenderFinancialRefresh.call(position)
      return { ok: true, items: rebuilt } if %i[success partial_success].include?(refresh)

      detail = position.instance_variable_get(RedmineMyRules::Services::TenderFinancialRefresh::RESULT_IVAR)
      { ok: false, items: rebuilt, failed_item_id: nil, message: detail.is_a?(Hash) ? detail[:message] : refresh.to_s }
    end

    def initialize(project:, user:, position:)
      @project = project
      @user = user
      @position = position
    end

    def call
      config = RedmineMyRules::Configuration
      trust = config.tender_tracker_ids(:trust).include?(@position.custom_field_value(448).to_i)
      scope = RedmineMyRules::Services::TenderFinancialRefresh.position_item_scope(@position, trust).visible(@user)
      items = scope.distinct.order('issues.id').limit(MAX_ITEMS + 1).to_a
      truncated = items.size > MAX_ITEMS
      items = items.first(MAX_ITEMS)
      family = RedmineMyRules::Services::ItemRebuild.family_for(@project)
      stored_fields = ROLES.to_h { |role| [role, config.tender_field_id(role)] }
      values = custom_values(items.map(&:id), stored_fields.values)
      tree = case family
             when 'tenders' then branches(items, stored_fields)
             when 'advances' then advance_branches(items, stored_fields)
             when 'direct_purchase' then payment_branches(items, stored_fields)
             else {}
             end

      rows = items.map do |item|
        row_values = values.fetch(item.id, {})
        stored = ROLES.to_h { |role| [role, self.class.decimal(row_values[stored_fields[role]])] }
        children = tree.fetch(item.id, [])
        actual = case family
                 when 'tenders' then self.class.actual_from_branches(stored[:observed], children)
                 when 'advances', 'direct_purchase'
                   RedmineMyRules::Services::ItemRebuild.family_values(family, observed: stored[:observed],
                                                                       stored_referral: stored[:referral], branches: children)
                 end
        { issue: item, stored: stored, actual: actual,
          differing: actual ? self.class.differing_roles(stored, actual) : [],
          companies: family == 'direct_purchase' ? [] : children,
          payments: family == 'direct_purchase' ? children : [] }
      end

      totals = self.class.sum_rows(rows, :stored)
      position_values = ROLES.to_h { |role| [role, self.class.decimal(@position.custom_field_value(POSITION_FIELDS[role]))] }
      Result.new(position: @position, rows: rows, totals: totals, position_values: position_values,
                 differences: self.class.differing_roles(totals, position_values),
                 truncated: truncated, tender_family: !family.nil?, family: family,
                 annual_budget: self.class.decimal(@position.custom_field_value(454)))
    end

    private

    def custom_values(issue_ids, field_ids)
      return {} if issue_ids.empty?

      ::CustomValue.where(customized_type: 'Issue', customized_id: issue_ids, custom_field_id: field_ids)
                   .pluck(:customized_id, :custom_field_id, :value)
                   .each_with_object(Hash.new { |h, k| h[k] = {} }) { |(id, field, value), h| h[id][field] = value }
    end

    # Advances: { item_id => [{ issue: advance, referral:, payments: [receipts] }] }.
    # Every child counts, as in the save-time rollup, whatever its tracker.
    def advance_branches(items, fields)
      return {} if items.empty?

      advances = ::Issue.visible(@user).where(parent_id: items.map(&:id)).order(:id).to_a
      receipts = ::Issue.visible(@user).where(parent_id: advances.map(&:id)).includes(:status).order(:id).to_a
      advance_values = custom_values(advances.map(&:id), [fields[:referral]])
      receipt_values = custom_values(receipts.map(&:id), [fields[:paid], fields[:submitted]])
      paid_status = RedmineMyRules::Configuration.id(:statuses, :paid)
      receipts_by_advance = receipts.group_by(&:parent_id)
      advances.group_by(&:parent_id).transform_values do |list|
        list.map do |advance|
          { issue: advance, referral: advance_values.dig(advance.id, fields[:referral]),
            payments: receipts_by_advance.fetch(advance.id, []).map { |receipt| payment_entry(receipt, receipt_values, fields, paid_status) } }
        end
      end
    end

    # Direct purchase: { item_id => [{ issue: payment, paid:, submitted:, paid_status: }] }.
    def payment_branches(items, fields)
      return {} if items.empty?

      payments = ::Issue.visible(@user).where(parent_id: items.map(&:id)).includes(:status).order(:id).to_a
      payment_values = custom_values(payments.map(&:id), [fields[:paid], fields[:submitted]])
      paid_status = RedmineMyRules::Configuration.id(:statuses, :paid)
      payments.group_by(&:parent_id).transform_values do |list|
        list.map { |payment| payment_entry(payment, payment_values, fields, paid_status) }
      end
    end

    def payment_entry(payment, values, fields, paid_status)
      { issue: payment, paid: values.dig(payment.id, fields[:paid]), submitted: values.dig(payment.id, fields[:submitted]),
        paid_status: payment.status_id.to_i == paid_status }
    end

    # { item_id => [{ issue:, referral:, payments: [{ issue:, paid:, submitted:, paid_status: }] }] }
    def branches(items, fields)
      config = RedmineMyRules::Configuration
      return {} if items.empty?

      companies = ::Issue.visible(@user).where(parent_id: items.map(&:id), tracker_id: config.tender_tracker_id(:company)).order(:id).to_a
      payments = ::Issue.visible(@user).where(parent_id: companies.map(&:id), tracker_id: config.tender_tracker_id(:payment))
                        .includes(:status).order(:id).to_a
      company_values = custom_values(companies.map(&:id), [fields[:referral]])
      payment_values = custom_values(payments.map(&:id), [fields[:paid], fields[:submitted]])
      paid_status = config.id(:statuses, :paid)
      payments_by_company = payments.group_by(&:parent_id)
      companies.group_by(&:parent_id).transform_values do |list|
        list.map do |company|
          { issue: company, referral: company_values.dig(company.id, fields[:referral]),
            payments: payments_by_company.fetch(company.id, []).map do |payment|
              { issue: payment, paid: payment_values.dig(payment.id, fields[:paid]),
                submitted: payment_values.dig(payment.id, fields[:submitted]),
                paid_status: payment.status_id.to_i == paid_status }
            end }
        end
      end
    end
  end
end
