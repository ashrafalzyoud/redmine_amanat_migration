# frozen_string_literal: true

module RedmineMyRules
  module Services
    # Replaces the old financial position scripts with grouped database queries.
    class FinancialPositionCalculator
      # حالات إلغاء العطاء: 22 إلغاء، 88 إلغاء وتحويل للجان خاصة
      TENDER_CANCELLED_STATUS_IDS = [22, 88].freeze

      HANDLERS = [
        'حساب موقف مالي عطاءات',
        'حساب المخصص السنوي الاجمالي',
        'موقف مالي إدارة إجمالي',
        'موقف مالي عطاءات إجمالي',
        'موقف مالي مواد',
        'حساب الموقف المالي جديد 1',
        'خلاصة طلب شراء لللادارة فقط'
      ].freeze

      class << self
        def handles?(name)
          HANDLERS.include?(name)
        end

        def call(issue, name, persist: false)
          case name
          when 'حساب موقف مالي عطاءات' then calculate_tender_position(issue)
          when 'حساب المخصص السنوي الاجمالي' then calculate_annual_reserve(issue, persist: persist)
          when 'موقف مالي إدارة إجمالي' then calculate_department_position(issue)
          when 'موقف مالي عطاءات إجمالي' then calculate_tender_totals(issue)
          when 'موقف مالي مواد' then calculate_material_position(issue)
          when 'حساب الموقف المالي جديد 1' then calculate_financial_position(issue, persist: persist)
          when 'خلاصة طلب شراء لللادارة فقط' then calculate_admin_purchase_summary(issue)
          end
        end

        private

        def aggregate(scope, field_ids)
          return {} if field_ids.empty?

          CustomValue.where(customized_type: 'Issue', customized_id: scope.reselect('issues.id'), custom_field_id: field_ids)
                     .group(:custom_field_id)
                     .sum(Arel.sql("CAST(NULLIF(value, '') AS DECIMAL(20,3))"))
        end

        def issue_count(scope)
          Issue.where(id: scope.reselect('issues.id')).count
        end

        def matching_custom_fields(scope, filters)
          fields = filters.keys
          matching_scope = scope.joins(:custom_values).where(custom_values: { custom_field_id: fields })
          conditions = fields.map do |field_id|
            "SUM(CASE WHEN custom_values.custom_field_id = ? AND custom_values.value = ? THEN 1 ELSE 0 END) > 0"
          end
          binds = filters.flat_map { |field_id, value| [field_id, value.to_s] }
          matching_scope.group('issues.id').having(conditions.join(' AND '), *binds)
        end

        def count_with_custom_value(scope, field_id, value)
          issue_count(scope.joins(:custom_values).where(custom_values: { custom_field_id: field_id, value: value.to_s }))
        end

        def set_fields(issue, fields)
          issue.custom_field_values = fields
        end

        def persist_fields(issue, fields)
          CustomValue.transaction do
            fields.each do |field_id, value|
              custom_value = CustomValue.find_or_initialize_by(customized_type: 'Issue', customized_id: issue.id,
                                                                custom_field_id: field_id)
              next if !custom_value.new_record? && FinancialMath.same_numeric_value?(custom_value.value, value)

              custom_value.value = value.is_a?(BigDecimal) ? value.to_s('F') : value.to_s
              custom_value.save!(validate: false)
            end
          end
          stored = CustomValue.where(customized_type: 'Issue', customized_id: issue.id,
                                     custom_field_id: fields.keys).pluck(:custom_field_id, :value).to_h
          mismatches = fields.each_with_object({}) do |(field_id, expected), result|
            actual = stored[field_id]
            result[field_id] = { expected: expected, actual: actual } unless FinancialMath.same_numeric_value?(actual, expected)
          end
          return true if mismatches.empty?

          raise "Financial position write verification failed for issue ##{issue.id}: #{mismatches.inspect}"
        end

        def percent(numerator, denominator)
          FinancialMath.decimal(denominator).zero? ? 0 : FinancialMath.decimal(numerator) / FinancialMath.decimal(denominator) * 100
        end

        def trust_tracker?(tracker_id)
          Configuration.tender_tracker_ids(:trust).include?(tracker_id.to_i)
        end

        def calculate_tender_position(issue)
          return unless issue.project && issue.tracker_id == 199

          selected_tracker_ids = (Configuration.tender_tracker_ids(:item) + Configuration.tender_tracker_ids(:trust)).uniq
          requested_tracker_id = issue.custom_field_value(531).to_i
          tracker_ids = requested_tracker_id == 1 ? selected_tracker_ids - [235] : selected_tracker_ids & [requested_tracker_id]

          scope = Issue.where(project_id: issue.project_id, tracker_id: tracker_ids)
          observed_field = Configuration.tender_field_id(:observed)
          referral_field = Configuration.tender_field_id(:referral)
          paid_field = Configuration.tender_field_id(:paid)
          unpaid_field = Configuration.tender_field_id(:unpaid)
          submitted_field = Configuration.tender_field_id(:submitted)
          savings_field = Configuration.tender_field_id(:savings)
          sums = aggregate(scope, [observed_field, referral_field, paid_field, unpaid_field, submitted_field, savings_field])
          count = issue_count(scope)
          # 529 / 608: items that have a referral value, and the sum of their observed (68).
          referred_ids = CustomValue.where(customized_type: 'Issue', custom_field_id: referral_field,
                                           customized_id: scope.reselect('issues.id'))
                                    .where(Arel.sql("CAST(NULLIF(value, '') AS DECIMAL(20,3)) > 0"))
                                    .select(:customized_id)
          paid_scope = scope.where(id: referred_ids)
          paid_count = issue_count(paid_scope)
          paid_value = FinancialMath.decimal(aggregate(paid_scope, [observed_field])[observed_field])
          observed = FinancialMath.decimal(sums[observed_field])
          referral = FinancialMath.decimal(sums[referral_field])
          paid = FinancialMath.decimal(sums[paid_field])

          set_fields(issue, {
            466 => count,
            529 => paid_count,
            456 => observed,
            458 => referral,
            459 => paid,
            460 => referral - paid,
            461 => percent(paid, referral),
            468 => FinancialMath.decimal(issue.custom_field_value(454)) - observed,
            465 => FinancialMath.decimal(sums[savings_field]),
            488 => FinancialMath.decimal(sums[submitted_field]),
            586 => issue_count(scope.where(status_id: TENDER_CANCELLED_STATUS_IDS)),
            588 => count - issue_count(scope.where(status_id: TENDER_CANCELLED_STATUS_IDS)) - paid_count,
            608 => paid_value
          })
        end

        def calculate_annual_reserve(issue, persist: false)
          return unless issue.project && issue.tracker_id == 212

          type = issue.custom_field_value(448).to_i
          field_id = trust_tracker?(type) ? 564 : 563
          value = issue.custom_field_value(field_id).to_i
          scope = Issue.joins(:custom_values).where(tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position), custom_values: { custom_field_id: field_id, value: value })
          sums = aggregate(scope, [466, 456, 458, 459, 460, 468, 465, 488, 454, 696, 608])
          count = issue_count(scope)
          referral = FinancialMath.decimal(sums[458])
          paid = FinancialMath.decimal(sums[459])

          fields = {
            466 => sums[466].to_i,
            456 => FinancialMath.decimal(sums[456]).round(3),
            458 => referral.round(3),
            459 => paid.round(3),
            460 => FinancialMath.decimal(sums[460]).round(3),
            461 => percent(paid, referral),
            468 => FinancialMath.decimal(sums[468]).round(3),
            465 => FinancialMath.decimal(sums[465]).round(3),
            488 => FinancialMath.decimal(sums[488]).round(3),
            567 => FinancialMath.decimal(sums[454]).round(3),
            608 => FinancialMath.decimal(sums[608]).round(3),
            696 => count.zero? ? 0 : FinancialMath.decimal(sums[696]).round(3) / count
          }
          set_fields(issue, fields)
          persist_fields(issue, fields) if persist
        end

        def calculate_department_position(issue)
          return unless issue.project && issue.tracker_id == 227

          value = issue.custom_field_value(539).to_i
          filter = if (698..702).cover?(value)
                     [539, value]
                   elsif value == 1364
                     [710, 1]
                   end
          scope = Issue.where(project_id: issue.project_id, tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position))
          count_scope = Issue.where(project_id: issue.project_id)
          if filter
            scope = scope.joins(:custom_values).where(custom_values: { custom_field_id: filter[0], value: filter[1].to_s })
            count_scope = count_scope.joins(:custom_values).where(custom_values: { custom_field_id: filter[0], value: filter[1].to_s })
          end

          sums = aggregate(scope, [466, 586, 529, 456, 454, 458, 459, 460, 465, 488, 706, 707, 708, 709, 608])
          count = sums[466].to_i
          summary_fields = {
            466 => count,
            584 => issue_count(count_scope.where(tracker_id: 126)),
            585 => issue_count(count_scope.where(tracker_id: 128)),
            586 => sums[586].to_i,
            587 => sums[529].to_i,
            588 => count - sums[529].to_i - sums[586].to_i,
            456 => FinancialMath.decimal(sums[456]),
            454 => FinancialMath.decimal(sums[454]),
            458 => FinancialMath.decimal(sums[458]),
            459 => FinancialMath.decimal(sums[459]),
            460 => FinancialMath.decimal(sums[460]),
            461 => percent(sums[459], sums[458]),
            468 => (FinancialMath.decimal(sums[454]) - FinancialMath.decimal(sums[456])).round(3),
            465 => FinancialMath.decimal(sums[465]),
            488 => FinancialMath.decimal(sums[488]),
            706 => sums[706].to_i,
            707 => sums[707].to_i,
            708 => sums[708].to_i,
            709 => sums[709].to_i,
            608 => FinancialMath.decimal(sums[608])
          }
          set_fields(issue, summary_fields)
        end

        def calculate_tender_totals(issue)
          return unless issue.project && issue.tracker_id == 228

          value = issue.custom_field_value(590).to_i
          scope = Issue.joins(:custom_values).where(tracker_id: 199, custom_values: { custom_field_id: 590, value: value.to_s })
          submitted_field = Configuration.tender_field_id(:submitted)
          sums = aggregate(scope, [466, 529, 586, 587, 588, 456, 458, 459, 460, 465, submitted_field, 608])
          set_fields(issue, {
            466 => sums[466].to_i,
            529 => sums[529].to_i,
            586 => sums[586].to_i,
            587 => sums[587].to_i,
            588 => sums[588].to_i,
            456 => FinancialMath.decimal(sums[456]),
            458 => FinancialMath.decimal(sums[458]),
            459 => FinancialMath.decimal(sums[459]),
            460 => FinancialMath.decimal(sums[460]),
            461 => percent(sums[459], sums[458]),
            468 => FinancialMath.decimal(issue.custom_field_value(454)) - FinancialMath.decimal(sums[456]),
            465 => FinancialMath.decimal(sums[465]),
            488 => FinancialMath.decimal(sums[submitted_field]),
            608 => FinancialMath.decimal(sums[608]),
            708 => sums[466].to_i - sums[586].to_i
          })
        end

        def calculate_material_position(issue)
          return unless issue.project && issue.tracker_id == 229

          value = issue.custom_field_value(591).to_i
          value2 = issue.custom_field_value(592).to_i
          tracker_ids = (Configuration.tender_tracker_ids(:item) + Configuration.tender_tracker_ids(:trust)).uniq

          observed_field = Configuration.tender_field_id(:observed)
          referral_field = Configuration.tender_field_id(:referral)
          paid_field = Configuration.tender_field_id(:paid)
          unpaid_field = Configuration.tender_field_id(:unpaid)
          submitted_field = Configuration.tender_field_id(:submitted)
          scope = Issue.joins(:custom_values).where(tracker_id: tracker_ids,
                                                    custom_values: { custom_field_id: 591, value: value.to_s })
          second_scope = Issue.joins(:custom_values).where(tracker_id: tracker_ids,
                                                           custom_values: { custom_field_id: 592, value: value2.to_s })
          sums = aggregate(scope, [observed_field, referral_field, paid_field, unpaid_field, submitted_field])
          observed = FinancialMath.decimal(sums[observed_field])
          referral = FinancialMath.decimal(sums[referral_field])
          paid = FinancialMath.decimal(sums[paid_field])
          count = issue_count(scope)

          set_fields(issue, {
            466 => count,
            529 => issue_count(second_scope),
            456 => observed,
            458 => referral,
            459 => paid,
            460 => FinancialMath.decimal(sums[unpaid_field]),
            461 => percent(paid, referral),
            468 => FinancialMath.decimal(issue.custom_field_value(454)) - observed,
            465 => observed - referral,
            488 => FinancialMath.decimal(sums[submitted_field]),
            586 => issue_count(scope.where(status_id: TENDER_CANCELLED_STATUS_IDS)),
            588 => count - issue_count(second_scope) - issue_count(scope.where(status_id: TENDER_CANCELLED_STATUS_IDS))
          })
        end

        def calculate_financial_position(issue, persist: false)
          return unless issue.project && issue.tracker_id == 184

          new_value = FinancialMath.decimal(issue.custom_field_value(454))
          old_value = FinancialMath.decimal(issue.custom_value_for(454).try(&:value_was))
          type = issue.custom_field_value(448).to_i
          ratio = issue.custom_field_value(469).to_i
          field_id = trust_tracker?(type) ? 564 : 563
          bucket_value = issue.custom_field_value(field_id).to_i
          bucket_scope = Issue.joins(:custom_values).where(tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position),
                                                           custom_values: { custom_field_id: field_id, value: bucket_value.to_s })
          annual_budget_scope = Issue.joins(:custom_values).where(tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_annual_reserve),
                                                                 custom_values: { custom_field_id: field_id, value: bucket_value.to_s })
          total_budget = CustomValue.where(customized_type: 'Issue', custom_field_id: RedmineMyRules::Configuration.id(:fields, :annual_reserve_total),
                                           customized_id: annual_budget_scope.reselect('issues.id')).pick(:value)
          total_budget = FinancialMath.decimal(total_budget).round(3)

          unless persist
            current_total = FinancialMath.decimal(aggregate(bucket_scope, [454])[454]).round(3)
            current_total += issue.new_record? ? new_value : (new_value - old_value)
            issue.errors.add(:base, 'يرجى ادخال المخصص السنوي') if new_value.zero?
            if total_budget.zero?
              issue.errors.add(:base, "يرجى ادخال المخصص السنوي الاجمالي #{total_budget}")
            elsif current_total > total_budget
              issue.errors.add(:base, "قيمة المخصص السنوي #{new_value}")
              issue.errors.add(:base, "مجموع المخصص السنوي لطلبات الشراء #{current_total}")
              issue.errors.add(:base, "المخصص السنوي الاجمالي #{total_budget}")
              issue.errors.add(:base, "تجاوز المخصص السنوي الاجمالي #{(total_budget - current_total).round(3)}")
            end
          end

          issue_scope = if trust_tracker?(type)
                          Issue.joins(:custom_values).where(project_id: issue.project_id, tracker_id: type,
                                                           custom_values: { custom_field_id: 541,
                                                                            value: issue.custom_field_value(541).to_i.to_s })
                        else
                          Issue.where(project_id: issue.project_id, tracker_id: type)
                        end
          observed_field = Configuration.tender_field_id(:observed)
          paid_field = Configuration.tender_field_id(:paid)
          unpaid_field = Configuration.tender_field_id(:unpaid)
          referral_field = Configuration.tender_field_id(:referral)
          savings_field = Configuration.tender_field_id(:savings)
          submitted_field = Configuration.tender_field_id(:submitted)
          source_field_ids = [observed_field, paid_field, unpaid_field, referral_field, savings_field, submitted_field]
          summaries = aggregate(issue_scope, source_field_ids)
          issue_total = issue_count(issue_scope)
          referred_ids = CustomValue.where(customized_type: 'Issue', custom_field_id: referral_field,
                                           customized_id: issue_scope.reselect('issues.id'))
                                    .where(Arel.sql("CAST(NULLIF(value, '') AS DECIMAL(20,3)) > 0"))
                                    .select(:customized_id)
          referred_observed = FinancialMath.decimal(aggregate(issue_scope.where(id: referred_ids), [observed_field])[observed_field])
          submitted_count = CustomValue.where(customized_type: 'Issue', custom_field_id: referral_field,
                                              customized_id: issue_scope.reselect('issues.id'))
                                       .where(Arel.sql("CAST(NULLIF(value, '') AS DECIMAL(20,3)) > 0"))
                                       .distinct.count(:customized_id)
          submitted_count1 = issue_count(issue_scope.where(status_id: 1))
          submitted_count2 = issue_count(issue_scope.where(status_id: 52))
          field_updates = {
            466 => issue_total,
            456 => FinancialMath.decimal(summaries[observed_field]),
            458 => FinancialMath.decimal(summaries[referral_field]),
            459 => FinancialMath.decimal(summaries[paid_field]),
            460 => FinancialMath.decimal(summaries[unpaid_field]),
            # Savings = observed of the referred items - total referral.
            465 => (referred_observed - FinancialMath.decimal(summaries[referral_field])).round(3),
            488 => FinancialMath.decimal(summaries[submitted_field]),
            529 => submitted_count,
            608 => referred_observed,
            706 => submitted_count1,
            586 => submitted_count2,
            707 => issue_total - submitted_count2,
            708 => issue_total - submitted_count2 - submitted_count1,
            709 => issue_total - submitted_count2 - submitted_count1 - submitted_count,
            461 => percent(summaries[paid_field], summaries[referral_field]),
            468 => (new_value - FinancialMath.decimal(summaries[observed_field])).round(3),
            705 => total_budget.positive? ? new_value / total_budget : 0
          }

          if !persist && field_updates[468].negative?
            issue.errors.add(:base, "مجموع مرصود طلبات الشراء أكبر من قيمة المخصص السنوي #{field_updates[468]}")
          end
          if ratio == 443 && issue_total.positive?
            field_updates[696] = issue_scope.average(:done_ratio).to_f
          elsif new_value.positive?
            field_updates[696] = FinancialMath.decimal(summaries[paid_field]) / new_value
          end
          set_fields(issue, field_updates)
          persist_fields(issue, field_updates) if persist
        end

        def calculate_admin_purchase_summary(issue)
          return unless issue.tracker_id == 240

          filters = {
            539 => issue.custom_field_value(539).to_s,
            469 => issue.custom_field_value(469).to_s,
            467 => issue.custom_field_value(467).to_s,
            562 => issue.custom_field_value(562).to_s
          }
          matching_scope = matching_custom_fields(Issue.where(tracker_id: RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)), filters)
          sums = aggregate(matching_scope, [456, 454, 458, 459, 460, 465, 488, 466, 529, 706, 707, 708, 709, 608, 586])
          count = issue_count(matching_scope)
          matching_ids = matching_scope.reselect('issues.id')
          paid_items = issue_count(Issue.where(id: matching_ids, tracker_id: 126))
          tender_items = issue_count(Issue.where(id: matching_ids, tracker_id: 128))
          referral = FinancialMath.decimal(sums[458])
          paid = FinancialMath.decimal(sums[459])

          set_fields(issue, {
            466 => count,
            584 => paid_items,
            585 => tender_items,
            586 => sums[586].to_i,
            587 => sums[529].to_i,
            588 => count - sums[529].to_i - sums[586].to_i,
            456 => FinancialMath.decimal(sums[456]),
            454 => FinancialMath.decimal(sums[454]),
            458 => referral,
            459 => paid,
            460 => FinancialMath.decimal(sums[460]),
            461 => percent(paid, referral),
            465 => FinancialMath.decimal(sums[465]),
            488 => FinancialMath.decimal(sums[488]),
            706 => sums[706].to_i,
            707 => sums[707].to_i,
            708 => sums[708].to_i,
            709 => sums[709].to_i,
            608 => FinancialMath.decimal(sums[608])
          })
        end
      end
    end
  end
end
