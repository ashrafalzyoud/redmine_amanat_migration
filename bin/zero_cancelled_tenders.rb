# تصفير مبالغ العطاءات الملغاة (الحالة 22 أو 88) التي لم تُصفّر من قبل.
# الافتراضي: عرض فقط بدون أي تعديل.
#   RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/zero_cancelled_tenders.rb
# للتنفيذ الفعلي (بعد أخذ نسخة احتياطية من قاعدة البيانات):
#   APPLY=1 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/zero_cancelled_tenders.rb

# نفس المتتبعات والحقول المستخدمة في القاعدة 044
tracker_ids = [121, 122, 123, 124, 232, 233, 234, 235]
status_ids = RedmineMyRules::Services::FinancialPositionCalculator::TENDER_CANCELLED_STATUS_IDS
field_ids = %i[submitted paid referral unpaid savings].map { |key| RedmineMyRules::Configuration.tender_field_id(key).to_i }.uniq
apply = ENV['APPLY'] == '1'

admin = User.where(admin: true).first
abort('No admin user is available') unless admin
User.current = admin

found = 0
saved = 0
failed = []

Issue.where(tracker_id: tracker_ids, status_id: status_ids).find_each do |issue|
  nonzero = field_ids.each_with_object({}) do |field_id, result|
    value = issue.custom_field_value(field_id)
    result[field_id] = value if value.to_s.strip != '' && value.to_f != 0
  end
  next if nonzero.empty?

  found += 1
  puts "##{issue.id} project=#{issue.project_id} status=#{issue.status_id} #{nonzero.map { |id, value| "cf#{id}=#{value}" }.join(' ')}"
  next unless apply

  begin
    issue.init_journal(admin, 'تصفير مبالغ عطاء ملغى')
    issue.custom_field_values = nonzero.keys.to_h { |field_id| [field_id.to_s, '0'] }
    if issue.save
      saved += 1
    else
      failed << "##{issue.id}: #{issue.errors.full_messages.join(', ')}"
    end
  rescue StandardError => e
    failed << "##{issue.id}: #{e.class} #{e.message}"
  end
end

puts "عطاءات ملغاة بمبالغ غير صفرية: #{found}"
puts apply ? "تم تصفير: #{saved}، فشل: #{failed.size}" : 'عرض فقط، لم يتم تعديل أي شيء. للتنفيذ أضف APPLY=1'
failed.each { |line| puts line }
