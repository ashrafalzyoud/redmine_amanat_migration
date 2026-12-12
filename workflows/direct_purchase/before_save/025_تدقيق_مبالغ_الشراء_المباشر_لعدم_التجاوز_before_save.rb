if self.tracker_id == 162
    submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
    observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
    paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
    @upparent= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(submitted_field))
    @uptry = RedmineMyRules::Services::FinancialMath.money(@issue.custom_value_for(submitted_field).try(&:value_was))
    @upnew = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(submitted_field))
    @up= (@upparent - @uptry).round(3)
    @total= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(observed_field))
    @equ= (@total - @up).round(3)
    if(@upnew > @equ)
      errors.add(:base," تجاوز المبلغ المرفوع للتسديد عن المتبقي من القيمة المرصودة")
      errors.add(:base,"  القيمة المرصودة #{RedmineMyRules::Services::FinancialMath.text(@total)}")
      errors.add(:base,"  مجموع المرفوع للتسديد #{RedmineMyRules::Services::FinancialMath.text(@upparent)}")
      errors.add(:base,"  فرق المبلغ المرفوع للتسديد #{RedmineMyRules::Services::FinancialMath.text(@up)}")
      errors.add(:base,"  المبلغ المسموح أقل او يساوي من  #{RedmineMyRules::Services::FinancialMath.text(@equ)}")
      errors.add(:base,"  المبلغ المدخل #{RedmineMyRules::Services::FinancialMath.text(@upnew)}")
      errors.add(:base,"  المبلغ السابق#{RedmineMyRules::Services::FinancialMath.text(@uptry)}")



    end
end

if self.tracker_id == 162
  if (RedmineMyRules::Services::FinancialMath.money(self.custom_field_value(paid_field)))>(RedmineMyRules::Services::FinancialMath.money(self.custom_field_value(submitted_field)))
     errors.add(:base," القيمة المسددة أكبر من المبلغ المرفوع للتسديد ")
  end
end
