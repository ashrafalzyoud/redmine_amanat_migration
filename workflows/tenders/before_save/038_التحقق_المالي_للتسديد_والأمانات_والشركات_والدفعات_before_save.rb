## تحقق الإحالة والمرصود على بند التسديد/الأمانات والشركة والدفعة.
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)

## بند التسديد/الأمانات: لا تسمح بتخفيض المرصود عن مجموع إحالات الشركات التابعة.
settlement_trackers = RedmineMyRules::Configuration.tender_tracker_ids(:settlement) +
                      RedmineMyRules::Configuration.tender_tracker_ids(:trust)
if settlement_trackers.include?(self.tracker_id.to_i) && self.id
  @observed_old = RedmineMyRules::Services::FinancialMath.money(custom_value_for(observed_field).try(&:value_was))
  @observed_new = RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(observed_field))

  if @observed_new != @observed_old
    company_tracker = RedmineMyRules::Configuration.tender_tracker_id(:company)
    companies = Issue.where(parent_id: @issue.id, tracker_id: company_tracker)
    @company_referrals = RedmineMyRules::Services::FinancialMath.money(RedmineMyRules::Services::CustomValueSum.call(
      scope: companies, field_id: referral_field
    ))

    if @observed_new < @company_referrals
      @difference = (@company_referrals - @observed_new).round(3)
      errors.add(:base, 'لا يمكن أن تكون القيمة المرصودة لبند التسديد/الأمانات أقل من مجموع إحالات الشركات التابعة.')
      errors.add(:base, "القيمة المرصودة الجديدة: #{RedmineMyRules::Services::FinancialMath.text(@observed_new)}")
      errors.add(:base, "مجموع إحالات الشركات: #{RedmineMyRules::Services::FinancialMath.text(@company_referrals)}")
      errors.add(:base, "قيمة التجاوز: #{RedmineMyRules::Services::FinancialMath.text(@difference)}")
    end
  end
end

if tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:company)
  @refparent=RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(referral_field))
  @reftry=RedmineMyRules::Services::FinancialMath.money(custom_value_for(referral_field).try(&:value_was))
  @refnew=RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(referral_field))
  @ref=(@refparent-@reftry).round(3)
  @totalp= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(observed_field))
  @equa = (@totalp- @ref).round(3)
  if (@refnew>@equa)
    errors.add(:base," تجاوز قيمة احالة الشركة عن المبلغ المتبقي من القيمة المرصودة")
    errors.add(:base,"  قيمة الاحالة المدخلة#{RedmineMyRules::Services::FinancialMath.text(@refnew)}")
    errors.add(:base,"  القيمة المتبقية#{RedmineMyRules::Services::FinancialMath.text(@equa)}")
    errors.add(:base,"  القيمة المرصودة#{RedmineMyRules::Services::FinancialMath.text(@totalp)}")
  end
end

## الدفعة: لا تسمح بتجاوز المرفوع للتسديد لإحالة الشركة.
if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment)
  @upparent1=RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(submitted_field))
  @uptry1=RedmineMyRules::Services::FinancialMath.money(custom_value_for(submitted_field).try(&:value_was))
  @upnew1=RedmineMyRules::Services::FinancialMath.money(@issue.custom_field_value(submitted_field))
  @up1=(@upparent1-@uptry1)
  @refs= RedmineMyRules::Services::FinancialMath.money(@issue.parent&.custom_field_value(referral_field))
  @up2 = (@refs-@up1).round(3)
  if @upnew1 > @up2
errors.add(:base," تجاوز المبلغ المتبقي من قيمة احالة الشركة")
errors.add(:base,"  المبلغ المرفوع للتسديد #{RedmineMyRules::Services::FinancialMath.text(@upnew1)}")
errors.add(:base,"  قيمة احالة الشركة#{RedmineMyRules::Services::FinancialMath.text(@refs)}")
errors.add(:base,"  المبلغ المسموح #{RedmineMyRules::Services::FinancialMath.text(@up2)}")


  end
end

if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment)
  if (RedmineMyRules::Services::FinancialMath.money(self.custom_field_value(paid_field)))>(RedmineMyRules::Services::FinancialMath.money(self.custom_field_value(submitted_field)))
    errors.add(:base," القيمة المسددة أكبر من المبلغ المرفوع للتسديد ")
  end
end
