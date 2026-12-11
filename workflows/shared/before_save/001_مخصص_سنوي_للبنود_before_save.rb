if [241,1, 4, 5, 167, 6, 175, 2, 3, 8, 132, 9, 14, 190, 214, 215, 18, 218, 131, 11, 12, 133, 220, 28, 29, 30, 31, 32, 33, 34, 219, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 57, 61, 62, 63, 64, 65, 115, 216, 217, 239, 68, 67, 71, 72, 75, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 169, 168, 130, 102, 221, 104, 105, 106, 107, 108, 109, 110, 134, 111, 99, 13, 20, 186, 209, 94, 25, 193, 195, 35, 7, 10, 66, 210, 194, 17, 19, 176, 178, 16, 90, 95, 88, 196, 40, 36, 89, 23, 39, 38, 91, 174, 136, 114, 93, 137, 74, 21, 92, 138, 173, 73, 58, 69, 119, 59, 177, 98, 113, 37, 185, 197, 211, 70, 179, 97, 100, 101, 96, 135, 170, 60, 26, 117, 27, 118, 22, 76, 116, 56, 188, 112, 24, 120, 189, 191, 192, 172, 139, 223, 171,242].include?(@issue.tracker_id)

observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
@new = @issue.custom_field_value(observed_field).to_f
@old = @issue.custom_value_for(observed_field).try(&:value_was).to_f
@track = self.tracker_id
position_tracker_id = RedmineMyRules::Configuration.id(:trackers, :tender_financial_position)
tracker_type_field = RedmineMyRules::Configuration.id(:fields, :tender_tracker_type)
reserve_amount_field = RedmineMyRules::Configuration.id(:fields, :reserve_amount)
position_issue = Issue.joins(:custom_values).where(tracker_id: position_tracker_id,project_id: self.project_id,custom_values: {custom_field_id: tracker_type_field, value:@track}).first
b = position_issue.try(:custom_field_value, reserve_amount_field).to_f.round(3)
if (b == 0 && @new != 0) 
errors.add(:base,"  يرجى التأكد من وجود مخصص سنوي والتنسيق مع شعبة السيطرة المالية ")
elsif  @issue.custom_field_value(observed_field).to_f != 0.0 && (@new != @old)

if new_record? && @new != 0.0
a = RedmineMyRules::Services::BudgetBalance.projected_total(issue: self, position: position_issue, observed_field: observed_field)
if a.nil?
a = RedmineMyRules::Services::CustomValueSum.call(scope: Issue.where(:tracker_id=> self.tracker_id,:project_id=> self.project_id), field_id: observed_field).to_f.round(3)
a += @issue.custom_field_value(observed_field).to_f
end
elsif (@new != @old)
a = RedmineMyRules::Services::BudgetBalance.projected_total(issue: self, position: position_issue, observed_field: observed_field)
if a.nil?
a = RedmineMyRules::Services::CustomValueSum.call(scope: Issue.where(:tracker_id=> self.tracker_id,:project_id=> self.project_id), field_id: observed_field).to_f.round(3)
a += (@issue.custom_field_value(observed_field).to_f - custom_value_for(observed_field).try(&:value_was).to_f).to_f
end
end

self.custom_field_values = { 66=> a}




c= (b-a).round(3)
self.custom_field_values = { 67=> c}
 
if (a > b )
e = @issue.custom_field_value(observed_field).to_f
errors.add(:base,"  القيمة المرصودة #{e.to_s}")
errors.add(:base," + مجموع طلبات الشراء #{a.to_s}")
errors.add(:base,"  مخصص السنوي #{b.to_s}")
errors.add(:base,"  تجاوز المخصص السنوي أرجو التنسيق مع شعبة السيطرة المالية/ ادارة التخطيط بقيمة #{c.to_s}")
end


elsif status_id == 1 && @issue.custom_field_value(observed_field).to_f == 0.0
errors.add(:base,"  يرجى ادخال القيمة المرصودة ")
end
end
