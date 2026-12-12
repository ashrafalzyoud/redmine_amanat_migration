if [241,239, 48, 197,196,195,194,193,189,190,191,192,1, 4, 5, 167, 6, 7, 2, 3, 8, 132, 9, 14, 18, 133, 10, 11, 12, 13, 131, 17, 19, 16, 20, 25, 28, 29, 30, 31, 32, 33, 34, 23, 35, 36, 37, 38, 39, 40, 95, 114, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53, 54, 55, 57, 58, 73, 119, 188, 137, 74, 61, 62, 63, 64, 65, 66, 175, 176, 177, 98, 113, 178, 179, 97, 99, 100, 101, 96, 135, 173, 174, 170, 185, 67, 68, 117, 70, 71, 72, 118, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 87, 169, 168, 130, 88, 89, 90, 91, 92, 93, 94, 138, 116, 102, 104, 105, 106, 107, 108, 109, 110, 134, 111, 112, 120, 21, 56, 24, 22, 27, 136, 26, 59, 60, 115, 69, 186, 172, 171, 139,242].include?(@issue.tracker_id)
  unpaid_field = RedmineMyRules::Configuration.tender_field_id(:unpaid)
  paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
  referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
  if @issue.custom_field_value(unpaid_field).present? && @issue.custom_field_value(paid_field).present? && @issue.custom_field_value(referral_field).present? && @issue.custom_field_value(569).present? && @issue.custom_field_value(582).present?
        abd50 = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(unpaid_field))
        abd51 = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(referral_field))
        abd52 = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(paid_field))  
        abd53 = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(569)) 
        abd54 = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(582))
        aaa= (abd53-abd54).round(3)

     if self.root.redmine_my_rules_no_open_descendants? && abd50 == 0 && abd52==(aaa)        
             @issue.status_id=8
         elsif  abd50!=0 && abd51!=abd52
             @issue.status_id=7
end
end
end
