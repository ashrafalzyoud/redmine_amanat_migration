if self.tracker_id == 162
    submitted_field = RedmineMyRules::Configuration.tender_field_id(:submitted)
    observed_field = RedmineMyRules::Configuration.tender_field_id(:observed)
    paid_field = RedmineMyRules::Configuration.tender_field_id(:paid)
    @upparent= @issue.parent&.custom_field_value(submitted_field).to_f.round(3)
    @uptry = @issue.custom_value_for(submitted_field).try(&:value_was).to_f.round(3)
    @upnew = @issue.custom_field_value(submitted_field).to_f.round(3)
    @up= (@upparent - @uptry).round(3)
    @total= @issue.parent&.custom_field_value(observed_field).to_f.round(3)
    @equ= (@total - @up).round(3)
    if(@upnew > @equ)
      errors.add(:base," تجاوز المبلغ المرفوع للتسديد عن المتبقي من القيمة المرصودة")
      errors.add(:base,"  القيمة المرصودة #{@total.to_s}")
      errors.add(:base,"  مجموع المرفوع للتسديد #{@upparent.to_s}")
      errors.add(:base,"  فرق المبلغ المرفوع للتسديد #{@up.to_s}")
      errors.add(:base,"  المبلغ المسموح أقل او يساوي من  #{@equ.to_s}")
      errors.add(:base,"  المبلغ المدخل #{ @upnew.to_s}")
      errors.add(:base,"  المبلغ السابق#{ @uptry.to_s}")



    end
end

if self.tracker_id == 162
  if (self.custom_field_value(paid_field).to_f)>(self.custom_field_value(submitted_field).to_f)
     errors.add(:base," القيمة المسددة أكبر من المبلغ المرفوع للتسديد ")
  end
end
