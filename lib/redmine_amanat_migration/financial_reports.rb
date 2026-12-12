# frozen_string_literal: true
require 'bigdecimal'
require 'csv'
require 'date'

module RedmineAmanatMigration
  # Read-only financial analysis over the rows built by ProjectDashboard
  # (positions: { issue:, tracker:, totals:, overview_values: }). Nothing here
  # writes data. All arithmetic is BigDecimal; inputs may be floats or text.
  module FinancialReports
    TOLERANCE = BigDecimal('0.001')
    HEALTH_CODES = {
      negative_remaining: 'المتبقي سالب (المخصص السنوي أقل من المرصود)',
      negative_savings: 'الوفر سالب (الإحالة أكبر من المرصود)',
      paid_exceeds_referral: 'المسدد أكبر من المحال',
      observed_without_budget: 'مرصود بلا مخصص سنوي',
      stored_remaining_mismatch: 'المتبقي المخزن لا يساوي المخصص - المرصود',
      stored_savings_mismatch: 'الوفر المخزن لا يساوي (مرصود البنود المحالة - مجموع المحال)'
    }.freeze

    UNLINKED_CODES = {
      no_reserve_parent: 'غير مرتبط بمخصص سنوي (212) كأب له',
      no_related_item: 'لا توجد علاقة «مرتبط بـ» تربطه ببند تسديد/أمانات'
    }.freeze

    def self.dec(value)
      return value if value.is_a?(BigDecimal)
      # Dashboard rows carry floats; amounts have three decimals, so rounding
      # removes binary noise such as 0.1 + 0.2 = 0.30000000000000004.
      return BigDecimal(value.to_s).round(3) if value.is_a?(Float) && value.finite?

      text = value.to_s.strip
      text.empty? ? BigDecimal('0') : BigDecimal(text)
    rescue ArgumentError
      BigDecimal('0')
    end

    def self.figures(row)
      totals = row[:totals] || {}
      overview = row[:overview_values] || {}
      {
        budget: dec(overview[:annual_budget]), stored_remaining: dec(overview[:remaining_budget]),
        observed: dec(totals[:observed]), referral: dec(totals[:referral]), paid: dec(totals[:paid]),
        unpaid: dec(totals[:unpaid]), submitted: dec(totals[:submitted]), stored_savings: dec(totals[:savings]),
        referred_observed: row[:referred_observed].nil? ? nil : dec(row[:referred_observed])
      }
    end

    # Savings = observed of the items that have a referral - the total referral.
    # Items with no referral have no savings yet, so their observed value is not
    # part of it. Rows without :referred_observed fall back to the whole observed.
    def self.savings_of(figures)
      ((figures[:referred_observed] || figures[:observed]) - figures[:referral])
    end

    # Sum of the observed field of the position's items that carry a referral
    # value. Database-bound: loads the item values of one position.
    def self.referred_observed(position)
      config = RedmineMyRules::Configuration
      trust = config.tender_tracker_ids(:trust).include?(position.custom_field_value(448).to_i)
      ids = RedmineMyRules::Services::TenderFinancialRefresh.position_item_scope(position, trust).distinct.pluck('issues.id')
      return BigDecimal('0') if ids.empty?

      observed_id = config.tender_field_id(:observed)
      referral_id = config.tender_field_id(:referral)
      values = ::CustomValue.where(customized_type: 'Issue', customized_id: ids, custom_field_id: [observed_id, referral_id])
                            .pluck(:customized_id, :custom_field_id, :value)
                            .each_with_object(Hash.new { |h, k| h[k] = {} }) { |(id, field, value), h| h[id][field] = dec(value) }
      values.sum(BigDecimal('0')) { |_id, v| v.fetch(referral_id, BigDecimal('0')).positive? ? v.fetch(observed_id, BigDecimal('0')) : BigDecimal('0') }
    end

    CANCELED_STATUS = 52
    NOT_SUBMITTED_STATUS = 1
    PARTIAL_PAID_STATUS = 7
    FULLY_PAID_STATUS = 8

    # Pure counts for the statistics screen. items = [[status_id, referral, paid], ...]
    # (referral and paid are decimals). Nothing here touches the database.
    def self.item_stats(items)
      total = items.length
      canceled = items.count { |status, _r, _p| status == CANCELED_STATUS }
      window = total - canceled
      not_submitted = items.count { |status, _r, _p| status == NOT_SUBMITTED_STATUS }
      submitted = window - not_submitted
      referred = items.count { |_s, referral, _p| referral.positive? }
      stats = {
        total: total, canceled: canceled, window: window, not_submitted: not_submitted, submitted: submitted,
        referred: referred, not_referred: submitted - referred,
        supply: items.count { |_s, referral, paid| referral.positive? && !paid.positive? },
        partial: items.count { |status, _r, _p| status == PARTIAL_PAID_STATUS },
        fully_paid: items.count { |status, _r, _p| status == FULLY_PAID_STATUS }
      }
      stats[:plan_percent] = percent_of(submitted, window)
      stats[:referral_percent] = percent_of(referred, window)
      stats[:achievement_percent] = percent_of(stats[:fully_paid], window)
      stats
    end

    def self.percent_of(part, whole)
      whole.to_i.zero? ? BigDecimal('0') : (BigDecimal(part.to_s) / BigDecimal(whole.to_s) * 100).round(1)
    end

    # Database-bound: loads one position's items, their status, referral and paid values.
    def self.position_item_stats(position)
      config = RedmineMyRules::Configuration
      trust = config.tender_tracker_ids(:trust).include?(position.custom_field_value(448).to_i)
      ids = RedmineMyRules::Services::TenderFinancialRefresh.position_item_scope(position, trust).distinct.pluck('issues.id')
      return item_stats([]) if ids.empty?

      referral_id = config.tender_field_id(:referral)
      paid_id = config.tender_field_id(:paid)
      values = ::CustomValue.where(customized_type: 'Issue', customized_id: ids, custom_field_id: [referral_id, paid_id])
                            .pluck(:customized_id, :custom_field_id, :value)
                            .each_with_object(Hash.new { |h, k| h[k] = {} }) { |(id, field, value), h| h[id][field] = dec(value) }
      zero = BigDecimal('0')
      item_stats(::Issue.where(id: ids).pluck(:id, :status_id).map { |id, status| [status, values[id].fetch(referral_id, zero), values[id].fetch(paid_id, zero)] })
    end

    def self.with_item_stats(rows)
      rows.map { |row| row[:issue] ? row.merge(item_stats: position_item_stats(row[:issue])) : row }
    end

    # Rows with :referred_observed added (a read; nothing is written).
    def self.with_referred_observed(rows)
      rows.map { |row| row[:issue] ? row.merge(referred_observed: referred_observed(row[:issue])) : row }
    end

    # Alert thresholds come from the plugin settings. Blank = the default of 0
    # (alert on a negative amount); the percentage alert is off when blank.
    def self.alert_thresholds(options)
      options ||= {}
      percent = options['alert_remaining_percent_below'].to_s.strip
      { remaining_below: dec(options['alert_remaining_below']), savings_below: dec(options['alert_savings_below']),
        remaining_percent_below: percent.empty? ? nil : dec(percent) }
    end

    # Rows below the configured thresholds. Each row is the dashboard row plus
    # :alert_remaining, :alert_savings and :alert_remaining_percent. A position
    # with a zero or negative budget never counts as "low percentage".
    def self.alerts(rows, thresholds)
      result = { remaining: [], savings: [], low_percent: [] }
      rows.each do |row|
        f = figures(row)
        remaining = (f[:budget] - f[:observed]).round(3)
        savings = savings_of(f).round(3)
        percent = f[:budget].positive? ? (remaining / f[:budget] * 100).round(2) : nil
        enriched = row.merge(alert_remaining: remaining, alert_savings: savings, alert_remaining_percent: percent)
        result[:remaining] << enriched if remaining < thresholds[:remaining_below]
        result[:savings] << enriched if savings < thresholds[:savings_below]
        limit = thresholds[:remaining_percent_below]
        result[:low_percent] << enriched if limit && percent && percent < limit && remaining >= thresholds[:remaining_below]
      end
      result
    end

    # Health check: returns only rows with findings, each { row:, codes: [...] }.
    def self.health(rows)
      rows.filter_map do |row|
        f = figures(row)
        codes = []
        remaining = f[:budget] - f[:observed]
        savings = savings_of(f)
        codes << :negative_remaining if remaining.negative?
        codes << :negative_savings if savings.negative?
        codes << :paid_exceeds_referral if f[:paid] > f[:referral]
        codes << :observed_without_budget if f[:budget].zero? && f[:observed].positive?
        codes << :stored_remaining_mismatch if (f[:stored_remaining] - remaining).abs > TOLERANCE
        codes << :stored_savings_mismatch if (f[:stored_savings] - savings).abs > TOLERANCE
        { row: row, codes: codes } unless codes.empty?
      end
    end

    # Positions that are not wired into the tree the rollups rely on. The figures of
    # such a position are never refreshed, so it can look healthy while being stale.
    # related_ids: ids of positions that have a "relates" link to a settlement/trust
    # item; reserve_ids: ids of annual reserves (212). Both are computed by the caller.
    def self.unlinked(rows, related_ids:, reserve_ids:)
      related = related_ids.to_a
      reserves = reserve_ids.to_a
      rows.filter_map do |row|
        issue = row[:issue]
        codes = []
        codes << :no_reserve_parent unless reserves.include?(issue.parent_id)
        codes << :no_related_item unless related.include?(issue.id)
        { row: row, codes: codes } unless codes.empty?
      end
    end

    # Linear projection from the year-to-date commitment (observed) to year end
    # and to the date the allocation runs out. It ignores seasonality, so it is
    # an early warning, not a forecast of what will be paid.
    def self.forecast(rows, today: Date.today, year_start_month: 1)
      month = year_start_month.to_i.clamp(1, 12)
      start_year = today.month >= month ? today.year : today.year - 1
      year_start = Date.new(start_year, month, 1)
      elapsed = (today - year_start).to_i + 1
      days = (year_start.next_year - year_start).to_i
      rows.map do |row|
        f = figures(row)
        daily = (f[:observed] / elapsed)
        projected = (daily * days).round(3)
        exhaustion = (daily.positive? && f[:budget].positive?) ? year_start + (f[:budget] / daily).floor : nil
        status = if f[:observed] > f[:budget] then :over
                 elsif projected > f[:budget] then :will_exceed
                 else :ok
                 end
        pct = f[:budget].zero? ? nil : ((f[:observed] / f[:budget]) * 100).round(1)
        { row: row, budget: f[:budget], observed: f[:observed], projected: projected, daily: daily.round(3),
          exhaustion_date: exhaustion, consumed_pct: pct, status: status,
          year_start: year_start, elapsed_days: elapsed }
      end
    end

    # Year-over-year comparison of annual reserves grouped by budget type.
    # reserves: ProjectDashboard#annual_reserves rows.
    def self.compare_years(reserves)
      reserves.group_by { |reserve| reserve[:budget_type].to_s }.map do |type, list|
        by_year = list.group_by { |reserve| reserve[:fields][:reserve_year].to_s }
        years = by_year.keys.sort_by { |year| [year.to_s[/\d+/].to_i, year] }
        previous = nil
        data = years.map do |year|
          items = by_year[year]
          sum = lambda { |key| items.sum(BigDecimal('0')) { |item| dec(item[:fields][key]) } }
          entry = { year: year, annual_total: sum.call(:annual_total), observed: sum.call(:observed),
                    referral: sum.call(:referral), paid: sum.call(:paid), remaining: sum.call(:remaining) }
          entry[:annual_total_pct] = pct_change(previous && previous[:annual_total], entry[:annual_total])
          entry[:observed_pct] = pct_change(previous && previous[:observed], entry[:observed])
          previous = entry
          entry
        end
        { budget_type: type, years: data }
      end.sort_by { |group| group[:budget_type] }
    end

    def self.pct_change(before, after)
      return nil if before.nil? || before.zero?

      (((after - before) / before) * 100).round(1)
    end

    # What-if allocation for the next period. Nothing is stored. basis is
    # :observed or :budget; growth_percent may be negative.
    def self.plan(rows, growth_percent:, basis: :observed)
      growth = dec(growth_percent)
      factor = BigDecimal('1') + (growth / 100)
      lines = rows.map do |row|
        f = figures(row)
        base = basis.to_sym == :budget ? f[:budget] : f[:observed]
        proposed = (base * factor).round(3)
        { row: row, current_budget: f[:budget], base: base, proposed: proposed, change: (proposed - f[:budget]).round(3) }
      end
      totals = %i[current_budget base proposed change].to_h { |key| [key, lines.sum(BigDecimal('0')) { |l| l[key] }] }
      { lines: lines, totals: totals, growth: growth, basis: basis.to_sym }
    end

    # Year-end closing readiness. Report only: it never closes or edits items.
    def self.closing_report(rows)
      lines = rows.map do |row|
        f = figures(row)
        flags = []
        flags << :unpaid_open if f[:unpaid].positive?
        flags << :negative_remaining if (f[:budget] - f[:observed]).negative?
        flags << :negative_savings if savings_of(f).negative?
        { row: row, budget: f[:budget], observed: f[:observed], referral: f[:referral], paid: f[:paid],
          unpaid: f[:unpaid], submitted: f[:submitted], unspent: (f[:budget] - f[:referral]).round(3),
          outstanding: (f[:referral] - f[:paid]).round(3), flags: flags, ready: flags.empty? }
      end
      totals = %i[budget observed referral paid unpaid submitted unspent outstanding].to_h do |key|
        [key, lines.sum(BigDecimal('0')) { |l| l[key] }]
      end
      { lines: lines, totals: totals, ready_count: lines.count { |l| l[:ready] }, total_count: lines.size }
    end

    FLAG_LABELS = { unpaid_open: 'مبالغ غير مسددة', negative_remaining: 'متبقي سالب', negative_savings: 'وفر سالب' }.freeze

    # Spreadsheet-safe text: cells starting with = + - @ are prefixed.
    def self.csv_text(value)
      text = value.to_s
      text.match?(/\A[=+\-@\t\r]/) ? "'#{text}" : text
    end

    def self.closing_csv(report, label_for:)
      CSV.generate(force_quotes: true) do |csv|
        csv << %w[الموقف المخصص المرصود المحال المسدد غير_المسدد المرفوع غير_المصروف المتبقي_للتسديد جاهز ملاحظات]
        report[:lines].each do |l|
          csv << [csv_text(label_for.call(l[:row])), *%i[budget observed referral paid unpaid submitted unspent outstanding].map { |k| l[k].to_s('F') },
                  l[:ready] ? 'نعم' : 'لا', l[:flags].map { |flag| FLAG_LABELS[flag] }.join('، ')]
        end
      end
    end
  end
end
