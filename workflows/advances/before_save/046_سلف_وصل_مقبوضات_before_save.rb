## وصل المقبوضات
##التأكد من انه دفعة سلف ووصل مقبوضات
@aa= @issue.custom_field_value(600).to_i
if tracker_id == 161 && @aa==1
 ## التأكد من وجود تعديل وقراءة قيمة الاحالة وقيمة وصل المقبوضات
  @returnedtry = RedmineMyRules::Services::FinancialMath.money(@issue.custom_value_for(582).try(&:value))
  @oldavailable = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(569))
  @returned = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(582))
  @available = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(294))
 
 if @returnedtry != @returned 

  ## احتساب قيمة الاحالة الجديدة
 @funds = @available - @returned
  ## التأكد من أن قيمة الاحالة الجديدة اكبر او تساوي المبلغ المرفوع للتسديد مع قيمة وصل المقبوضات
 @up = RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(239))
 @funds_check = (@up + @returned)-@available
 if @funds_check <= 0 
 
  ## تعديل قيمة الاحالة بالاب
  parent_issue = @issue.parent
  custom_field_id = 294
  custom_value = parent_issue.custom_field_values.find {|cv| cv.custom_field_id == custom_field_id}
    if custom_value
      custom_value.value = RedmineMyRules::Services::FinancialMath.text(@funds)
      parent_issue.save
    end
 else
     errors.add(:base,"قيمة وصل المقبوضات تتجاوز المبلغ المتبقي من قيمة الاحالة لصرف السلفة وقيمتها")
     errors.add(:base,"{#{RedmineMyRules::Services::FinancialMath.text(@available)}}")
end
end
end
