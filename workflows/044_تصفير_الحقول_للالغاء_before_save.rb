# تصفير الحقول للالغاء
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
savings_field = RedmineMyRules::Configuration.tender_field_id(:savings)
submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)

## بنود الدفعات في حالة إلغاء الدفعة
if (([183,128,161,162,166].include?(@issue.tracker_id)) && ((@issue.status_id) == 53))
  ## المبلغ المرفوع للتسديد
  @issue.custom_field_values = {submitted_field => 0}
  ## القيمة المسددة
  @issue.custom_field_values = {paid_field => 0}  
  ## قيمة الاحالة
  @issue.custom_field_values = {referral_field => 0}
end


## بند الشركة في حالة فسخ الشركة
if (((@issue.tracker_id) == 126) && ((@issue.status_id) == 29))
  ## المبلغ المرفوع للتسديد
  @issue.custom_field_values = {submitted_field => 0}
  ## القيمة المسددة
  @issue.custom_field_values = {paid_field => 0}  
  ## قيمة الاحالة
  @issue.custom_field_values = {referral_field => 0}
  ## القيمة غير المسددة
  @issue.custom_field_values = {unpaid_field => 0}  
   ## الوفر المالي
  @issue.custom_field_values = {savings_field => 0}  
end

## بند التسديد في حالة الغاء طلب الشراء وصرف السلفة
if (([241,239,159,1,2,3,4,5,6,7,8,9,10,11,12,13,14,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63,64,65,66,67,68,69,70,71,72,73,74,75,76,77,78,79,80,81,82,83,84,85,86,87,88,89,90,91,92,93,94,95,96,97,98,99,100,101,102,104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,130,131,132,133,134,135,136,137,138,139,167,168,169,170,171,172,173,174,175,176,177,178,179,185,186,188,189,190,191,192,193,194,195,196,197,200,201,202,203,204,205,206,207,209,210,211,213,214,215,216,217,218,219,220,221,222,223,226,242].include?(@issue.tracker_id)) && ((@issue.status_id) == 52))
  ## المبلغ المرفوع للتسديد
  @issue.custom_field_values = {submitted_field => 0}
  ## القيمة المسددة
  @issue.custom_field_values = {paid_field => 0}  
  ## قيمة الاحالة
  @issue.custom_field_values = {referral_field => 0}
  ## القيمة غير المسددة
  @issue.custom_field_values = {unpaid_field => 0}  
  ## القيمة المرصودة
  @issue.custom_field_values = {observed_field => 0} 
   ## الوفر المالي
  @issue.custom_field_values = {savings_field => 0}  

end

## بند العطاء في حالة الغاء العطاء
if (([121,122,123,124, 232, 233, 234, 235].include?(@issue.tracker_id)) && ([22, 88].include?(@issue.status_id)))
  ## المبلغ المرفوع للتسديد
  @issue.custom_field_values = {submitted_field => 0}
  ## القيمة المسددة
  @issue.custom_field_values = {paid_field => 0}  
  ## قيمة الاحالة
  @issue.custom_field_values = {referral_field => 0}
  ## القيمة غير المسددة
  @issue.custom_field_values = {unpaid_field => 0}  
   ## الوفر المالي
  @issue.custom_field_values = {savings_field => 0}  

end
