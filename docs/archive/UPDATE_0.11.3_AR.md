# ترقية 0.11.3-beta — اختيار وجهة الأمانات من نفس مشروع البند

## سير العمل

1. افتح بند التسديد المطلوب، واضغط «نسخ لغايات الترحيل».
2. إذا كان المشروع يتيح Tracker أمانات واحداً، ينفّذ البلجن الترحيل مباشرة كما في 0.11.2، ثم يفتح شاشة تعديل البند الجديد.
3. إذا كان المشروع يتيح أكثر من Tracker أمانات، ينتقل أولاً إلى شاشة بسيطة تعرض **بند التسديد الحالي ومشروعه** وقائمة بأسماء الأمانات المفعّلة في هذا المشروع فقط. هذه الشاشة لا تنفّذ أي ترحيل.
4. اختر نوع الأمانات واضغط «تأكيد الاختيار وتنفيذ الترحيل». يعيد الخادم فحص الـID المختار ومشروع البند تحت قفل الترحيل. لا يُحفظ الاختيار في إعدادات البلجن العامة.
5. لا يوجد Tracker أمانات في المشروع: ترفض العملية برسالة آمنة قبل أي تعديل.

تستمر الحالات الخمس بنفس قواعدها المالية كما كانت في 0.11.2، وكذلك نسخ الملفات والجورنال والتراجع وتوريث أرقام الحقول الثلاثة للشركات والدفعات.

## التثبيت (على بيئة تجريبية)

خذ نسخة احتياطية قبل استبدال البلجن، ثم فك الحزمة واستبدل **مجلد** `/home/redmine/redmine/plugins/redmine_amanat_migration` بالكامل دون إنشاء مجلد متداخل. نفّذ:

```bash
cd /home/redmine/redmine
export PATH="/home/redmine/.rbenv/versions/3.2.3/bin:$PATH"
export RAILS_ENV=production
bundle check
bundle exec rake tmp:cache:clear
mkdir -p tmp && touch tmp/restart.txt
bundle exec rails runner 'puts Redmine::Plugin.find(:redmine_amanat_migration).version'
```

المتوقع: `0.11.3-beta`. `tmp/restart.txt` يلائم Passenger؛ إن كان Redmine يعمل عبر Puma فيلزم إعادة تشغيل خدمة Puma نفسها.

**لا توجد Migration جديدة**؛ تجنّب `redmine:plugins:migrate` الشامل في هذا التحديث خاصةً أن بلجن `redmine_partial_invoicing` لديه SyntaxError مستقل حسب سجلات النظام السابقة.

## فحص للقراءة فقط

```bash
AMANAT_ISSUE_ID=242169 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_amanat_target.rb
```

إن ظهر أكثر من Tracker أمانات يطبع السكربت قائمة الأنواع وعبارة `MANUAL SELECTION REQUIRED` (ويعرض التطبيق قائمة الاختيار أثناء العمل الفعلي). يمكن التحقق من اختيار محدد دون تعديل البيانات:

```bash
AMANAT_ISSUE_ID=242169 AMANAT_TARGET_TRACKER_ID=206 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_amanat_target.rb
```

ولفحص الحالة الخامسة قراءة فقط عند وجود أكثر من وجهة:

```bash
AMANAT_ISSUE_ID=242169 AMANAT_TARGET_TRACKER_ID=206 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/preflight_case_five.rb
```

## حدود التحقق

نجحت فحوص Ruby المستقلة وفحص صياغة ERB والواجهات المحلية. لم نجرِ اختبار تكامل HTTP + قاعدة بيانات Redmine الخاصة بالمستخدم هنا؛ لذلك اختبر سيناريو الوجهة الواحدة والوجهات المتعددة على بيئة الاختبار أولاً، وافحص سجل الترحيل وTracker البند الجديد.
