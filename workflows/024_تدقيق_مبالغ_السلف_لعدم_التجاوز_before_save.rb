##صرف السلفة
observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
referral_field = RedmineMyRules::Configuration.tender_field_id(:referral)
paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
if tracker_id == 159
  @refparent=@issue.parent&.custom_field_value(referral_field).to_f.round(3)
  @reftry=custom_value_for(referral_field).try(&:value_was).to_f.round(3)
  @refnew=@issue.custom_field_value(referral_field).to_f.round(3)
  @ref=(@refparent-@reftry).round(3)
  @totalp= @issue.parent&.custom_field_value(observed_field).to_f.round(3)
  @equa = (@totalp- @ref).round(3)
  if (@refnew>@equa)
    errors.add(:base," تجاوز قيمة صرف السلفة عن المبلغ المتبقي من القيمة المرصودة")
    errors.add(:base,"  المبلغ المرفوع للتسديد #{@refnew.to_s}")
    errors.add(:base,"  القيمة المتبقية #{@equa.to_s}")
    errors.add(:base,"  المبلغ المرفوع للتسديد البند #{@refparent.to_s}")
  end
end

## دفعة سلفة
if self.tracker_id == 161
  @upparent1=@issue.parent&.custom_field_value(submitted_field).to_f.round(3)
  @uptry1=custom_value_for(submitted_field).try(&:value_was).to_f.round(3)
  @upnew1=@issue.custom_field_value(submitted_field).to_f.round(3)
  @up1=(@upparent1-@uptry1)
  @refs= @issue.parent&.custom_field_value(referral_field).to_f.round(3)
  @up2 = (@refs-@up1).round(3)
  if @upnew1 > @up2
errors.add(:base," تجاوز المبلغ المتبقي من صرف السلفة ")
errors.add(:base,"  المبلغ المرفوع للتسديد #{@upnew1.to_s}")
errors.add(:base,"  قيمة احالة صرف السلفة #{@refs.to_s}")
errors.add(:base,"  المبلغ المسموح #{@up2.to_s}")


  end
end

if self.tracker_id == 161
  if (self.custom_field_value(paid_field).to_f.round(3))>(self.custom_field_value(submitted_field).to_f.round(3))
    errors.add(:base," القيمة المسددة أكبر من المبلغ المرفوع للتسديد ")
  end
end
