##صرف السلفة
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
if tracker_id == 159
  @refparent=RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(referral_field))
  @reftry=RedmineMyRules::Services::FinancialMath.money(custom_value_for(referral_field).try(&:value_was))
  @refnew=RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(referral_field))
  @ref=(@refparent-@reftry).round(3)
  @totalp= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(observed_field))
  @equa = (@totalp- @ref).round(3)
  if (@refnew>@equa)
    errors.add(:base," تجاوز قيمة صرف السلفة عن المبلغ المتبقي من القيمة المرصودة")
    errors.add(:base,"  المبلغ المرفوع للتسديد #{RedmineMyRules::Services::FinancialMath.text(@refnew)}")
    errors.add(:base,"  القيمة المتبقية #{RedmineMyRules::Services::FinancialMath.text(@equa)}")
    errors.add(:base,"  المبلغ المرفوع للتسديد البند #{RedmineMyRules::Services::FinancialMath.text(@refparent)}")
  end
end

## دفعة سلفة
if self.tracker_id == 161
  @upparent1=RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(submitted_field))
  @uptry1=RedmineMyRules::Services::FinancialMath.money(custom_value_for(submitted_field).try(&:value_was))
  @upnew1=RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(submitted_field))
  @up1=(@upparent1-@uptry1)
  @refs= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(referral_field))
  @up2 = (@refs-@up1).round(3)
  if @upnew1 > @up2
errors.add(:base," تجاوز المبلغ المتبقي من صرف السلفة ")
errors.add(:base,"  المبلغ المرفوع للتسديد #{RedmineMyRules::Services::FinancialMath.text(@upnew1)}")
errors.add(:base,"  قيمة احالة صرف السلفة #{RedmineMyRules::Services::FinancialMath.text(@refs)}")
errors.add(:base,"  المبلغ المسموح #{RedmineMyRules::Services::FinancialMath.text(@up2)}")


  end
end

if self.tracker_id == 161
  if (RedmineMyRules::Services::FinancialMath.money(self.custom_field_value(paid_field)))>(RedmineMyRules::Services::FinancialMath.money(self.custom_field_value(submitted_field)))
    errors.add(:base," القيمة المسددة أكبر من المبلغ المرفوع للتسديد ")
  end
end
