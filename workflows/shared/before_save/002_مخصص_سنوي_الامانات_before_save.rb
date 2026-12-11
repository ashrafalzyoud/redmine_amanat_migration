if RedmineMyRules::Configuration.tender_tracker_ids(:trust).include?(@issue.tracker_id)

position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
budget_key_field = RedmineMyRules::Configuration.id(:fields, :tender_budget_key)
reserve_amount_field = RedmineMyRules::Configuration.id(:fields, :reserve_amount)
trust_main_field = RedmineMyRules::Configuration.id(:fields, :trust_budget_reserve)
trust_sub_field = RedmineMyRules::Configuration.id(:fields, :trust_budget_subnumber)

budget_service = RedmineMyRules::Services::BudgetBalance
decimal = RedmineMyRules::Services::FinancialMath.method(:decimal)
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
@new = decimal.call(@issue.custom_field_value(observed_field))
@old = decimal.call(@issue.custom_value_for(observed_field).try(&:value_was))
main_option = CustomFieldEnumeration.find_by(id: custom_field_value(trust_main_field).to_s, custom_field_id: trust_main_field)
sub_option = CustomFieldEnumeration.find_by(id: custom_field_value(trust_sub_field).to_s, custom_field_id: trust_sub_field)
main_code = main_option&.name.to_s
sub_code = sub_option&.name.to_s
mm = main_code.to_i
kk = sub_code.to_i
stored_budget_key = @issue.custom_field_value(budget_key_field).to_s.strip
oo = if stored_budget_key.present? && stored_budget_key.to_i.positive?
       stored_budget_key.to_i
     else
       "#{main_code}#{sub_code}".to_i
     end

if !@new.zero?

if (mm == 0 || kk == 0 ) 
errors.add(:base,"  يرجى تغير صنف بند الموازنة و التأكد من ادخال رقم البند العام والفرعي ")
end

position_issue = Issue.joins(:custom_values)
                     .where(project_id: self.project_id, tracker_id: position_tracker_id,
                            custom_values: { custom_field_id: budget_key_field, value: oo })
                     .first
b = budget_service.reserve_amount(position_issue)
bb = position_issue ? decimal.call(position_issue.custom_field_value(468)).round(3) : BigDecimal('0')
aa = position_issue ? decimal.call(position_issue.custom_field_value(456)) : BigDecimal('0')
trust_scope = Issue.joins(:custom_values).where(project_id: self.project_id,tracker_id: self.tracker_id,custom_values: {custom_field_id: budget_key_field, value: oo})


if b.zero?
Rails.logger.warn("[redmine_my_rules][trust_annual_budget_check] issue_id=#{@issue.id} project_id=#{self.project_id} tracker_id=#{@issue.tracker_id} stored_key=#{stored_budget_key.inspect} general=#{main_code.inspect} sub=#{sub_code.inspect} lookup_key=#{oo} position_id=#{position_issue&.id.inspect} reserve_field_id=#{reserve_amount_field} reserve_value=#{position_issue&.custom_field_value(reserve_amount_field).inspect}")
errors.add(:base,"  يرجى التأكد من وجود مخصص سنوي والتنسيق مع شعبة السيطرة المالية ")
end

if new_record? || (@new != @old)
check = budget_service.evaluate(issue: self, position: position_issue, observed_field: observed_field,
                                budget_field: budget_key_field, fallback_scope: trust_scope)
self.custom_field_values = { 66=> budget_service.plain(check.projected)}
self.custom_field_values = { 67=> budget_service.plain(check.remainder)}
if check.over
errors.add(:base,"  القيمة المرصودة #{budget_service.plain(@new)}")
errors.add(:base," #{new_record? ? '-' : '--'} مجموع طلبات الشراء #{budget_service.plain(check.projected)}")
errors.add(:base,"  مخصص السنوي #{budget_service.plain(check.budget)}")
errors.add(:base,"  تجاوز المخصص السنوي أرجو التنسيق مع شعبة السيطرة المالية/ ادارة التخطيط بقيمة #{budget_service.plain(check.remainder)}")
end

elsif (bb < 0 )
errors.add(:base,"  المخصص السنوي #{budget_service.plain(b)}")
errors.add(:base,"  ---مجموع طلبات الشراء #{budget_service.plain(aa)}")
errors.add(:base,"  تجاوز المخصص السنوي أرجو التنسيق مع شعبة السيطرة المالية/ ادارة التخطيط بقيمة #{budget_service.plain(bb)}")
else
self.custom_field_values = { 66=> budget_service.plain(aa)}
self.custom_field_values = { 67=> budget_service.plain(bb)}
end



elsif status_id == 1 && @new.zero?
errors.add(:base,"  يرجى ادخال القيمة المرصودة ")
end
end
