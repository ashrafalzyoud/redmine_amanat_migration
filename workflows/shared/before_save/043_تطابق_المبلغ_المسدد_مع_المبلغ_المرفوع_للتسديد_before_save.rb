submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
if ([RedmineMyRules::Configuration.tender_tracker_id(:payment),161,162].include?(@issue.tracker_id) &&  ((@issue.status_id) != 53)) 
  
   ### قراءة قيم المبلغ المرفوع للتسديد والمسدد
   @requested_paid=RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(submitted_field)) 
   @paid_funds=RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(paid_field)) 
   @matching = @requested_paid - @paid_funds
 
   ### التأكد من ادخال المبلغ المرفوع للتسديد
   if (@requested_paid <= 0 && ((@issue.status_id) != 33))
     errors.add(:base,"يرجى ادخال قيمة المبلغ المرفوع للتسديد")
   end
  
   ### التأكد من تطابق المبلغ المسدد مع المبلغ المرفوع للتسديد في حالة التدقيق المالي أو تم تحويلها للرقابة المالية
   if (([37,38,39,69].include?(@issue.status_id)) && (@matching != 0))
     errors.add(:base,"القيمة المسددة المدخلة لا تتطابق مع المبلغ المرفوع للتسديد")
     errors.add(:base,"يرجى تدقيق المعاملة أو اعادتها للوحدة لتعديل قيمة المبلغ المرفوع للتسديد")
   end
end
