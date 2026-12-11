if [241,1, 4, 5, 167, 6, 175, 2, 3, 8, 132, 9, 14, 190, 214, 215, 18, 218, 131, 11, 12, 133, 220, 28, 29, 30, 31, 32, 33, 34, 219, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 57, 61, 62, 63, 64, 65, 115, 216, 217, 239, 68, 67, 71, 72, 75, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 169, 168, 130, 102, 221, 104, 105, 106, 107, 108, 109, 110, 134, 111, 99, 13, 20, 186, 209, 94, 25, 193, 195, 35, 7, 10, 66, 210, 194, 17, 19, 176, 178, 16, 90, 95, 88, 196, 40, 36, 89, 23, 39, 38, 91, 174, 136, 114, 93, 137, 74, 21, 92, 138, 173, 73, 58, 69, 119, 59, 177, 98, 113, 37, 185, 197, 211, 70, 179, 97, 100, 101, 96, 135, 170, 60, 26, 117, 27, 118, 22, 76, 116, 56, 188, 112, 24, 120, 189, 191, 192, 172, 139, 223, 171,242].include?(@issue.tracker_id)

budget_service = RedmineMyRules::Services::BudgetBalance
decimal = RedmineMyRules::Services::FinancialMath.method(:decimal)
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
@new = decimal.call(@issue.custom_field_value(observed_field))
@old = decimal.call(@issue.custom_value_for(observed_field).try(&:value_was))
@track = self.tracker_id
position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
tracker_type_field = RedmineMyRules::Configuration.id(:fields, :tender_tracker_type)
position_issue = Issue.joins(:custom_values).where(tracker_id: position_tracker_id,project_id: self.project_id,custom_values: {custom_field_id: tracker_type_field, value:@track}).first
b = budget_service.reserve_amount(position_issue)
if (b.zero? && !@new.zero?)
errors.add(:base,"  يرجى التأكد من وجود مخصص سنوي والتنسيق مع شعبة السيطرة المالية ")
elsif !@new.zero? && (@new != @old)

check = budget_service.evaluate(issue: self, position: position_issue, observed_field: observed_field,
                                fallback_scope: Issue.where(:tracker_id=> self.tracker_id,:project_id=> self.project_id))
self.custom_field_values = { 66=> budget_service.plain(check.projected)}
self.custom_field_values = { 67=> budget_service.plain(check.remainder)}

if check.over
errors.add(:base,"  القيمة المرصودة #{budget_service.plain(@new)}")
errors.add(:base," + مجموع طلبات الشراء #{budget_service.plain(check.projected)}")
errors.add(:base,"  مخصص السنوي #{budget_service.plain(check.budget)}")
errors.add(:base,"  تجاوز المخصص السنوي أرجو التنسيق مع شعبة السيطرة المالية/ ادارة التخطيط بقيمة #{budget_service.plain(check.remainder)}")
end


elsif status_id == 1 && @new.zero?
errors.add(:base,"  يرجى ادخال القيمة المرصودة ")
end
end
