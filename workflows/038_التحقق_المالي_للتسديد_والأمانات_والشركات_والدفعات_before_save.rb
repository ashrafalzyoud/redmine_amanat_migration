## تحقق الإحالة والمرصود على بند التسديد/الأمانات والشركة والدفعة.
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)

## بند التسديد/الأمانات: لا تسمح بتخفيض المرصود عن مجموع إحالات الشركات التابعة.
settlement_trackers = RedmineMyRules::Configuration.tender_tracker_ids(:settlement) +
                      RedmineMyRules::Configuration.tender_tracker_ids(:trust)
if settlement_trackers.include?(self.tracker_id.to_i) && self.id
  @observed_old = custom_value_for(observed_field).try(&:value_was).to_f.round(3)
  @observed_new = @issue.custom_field_value(observed_field).to_f.round(3)

  if @observed_new != @observed_old
    company_tracker = RedmineMyRules::Configuration.tender_tracker_id(:company)
    companies = Issue.where(parent_id: @issue.id, tracker_id: company_tracker)
    @company_referrals = RedmineMyRules::Services::CustomValueSum.call(
      scope: companies, field_id: referral_field
    ).to_f.round(3)

    if @observed_new < @company_referrals
      @difference = (@company_referrals - @observed_new).round(3)
      errors.add(:base, 'لا يمكن أن تكون القيمة المرصودة لبند التسديد/الأمانات أقل من مجموع إحالات الشركات التابعة.')
      errors.add(:base, "القيمة المرصودة الجديدة: #{@observed_new}")
      errors.add(:base, "مجموع إحالات الشركات: #{@company_referrals}")
      errors.add(:base, "قيمة التجاوز: #{@difference}")
    end
  end
end

if tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:company)
  @refparent=@issue.parent&.custom_field_value(referral_field).to_f.round(3)
  @reftry=custom_value_for(referral_field).try(&:value_was).to_f.round(3)
  @refnew=@issue.custom_field_value(referral_field).to_f.round(3)
  @ref=(@refparent-@reftry).round(3)
  @totalp= @issue.parent&.custom_field_value(observed_field).to_f.round(3)
  @equa = (@totalp- @ref).round(3)
  if (@refnew>@equa)
    errors.add(:base," تجاوز قيمة احالة الشركة عن المبلغ المتبقي من القيمة المرصودة")
    errors.add(:base,"  قيمة الاحالة المدخلة#{@refnew.to_s}")
    errors.add(:base,"  القيمة المتبقية#{@equa.to_s}")
    errors.add(:base,"  القيمة المرصودة#{@totalp.to_s}")
  end
end

## الدفعة: لا تسمح بتجاوز المرفوع للتسديد لإحالة الشركة.
if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment)
  @upparent1=@issue.parent&.custom_field_value(submitted_field).to_f.round(3)
  @uptry1=custom_value_for(submitted_field).try(&:value_was).to_f.round(3)
  @upnew1=@issue.custom_field_value(submitted_field).to_f.round(3)
  @up1=(@upparent1-@uptry1)
  @refs= @issue.parent&.custom_field_value(referral_field).to_f.round(3)
  @up2 = (@refs-@up1).round(3)
  if @upnew1 > @up2
errors.add(:base," تجاوز المبلغ المتبقي من قيمة احالة الشركة")
errors.add(:base,"  المبلغ المرفوع للتسديد #{@upnew1.to_s}")
errors.add(:base,"  قيمة احالة الشركة#{@refs.to_s}")
errors.add(:base,"  المبلغ المسموح #{@up2.to_s}")


  end
end

if self.tracker_id == RedmineMyRules::Configuration.tender_tracker_id(:payment)
  if (self.custom_field_value(paid_field).to_f.round(3))>(self.custom_field_value(submitted_field).to_f.round(3))
    errors.add(:base," القيمة المسددة أكبر من المبلغ المرفوع للتسديد ")
  end
end
