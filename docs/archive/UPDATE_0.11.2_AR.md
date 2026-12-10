# تحديث 0.11.2-beta — إصلاح اختيار أمانات المشروع تلقائياً

## سبب رسالة الفشل في مشروع مديرية الإسناد اللوجستي

أداة التشخيص كشفت أن إعداد البلجن العام حفظ `amanat_target_tracker_id = 201` بينما المشروع «عطاءات مديرية الاسناد اللوجستي 2026» لديه Tracker الأمانات المفعّل `206: أمانات مديرية الإسناد اللوجيستي`. في 0.11.1 كان الكود يسمح باكتشاف Tracker وحيد فقط إذا كان الإعداد العام فارغاً، وإلا يحاول استعمال #201 ويُوقف الترحيل.

الإصلاح: اختيار الـTracker من **نفس مشروع البند الحالي** دائماً؛ إذا كان الوحيد هو #206، يُستخدم #206 بغض النظر عن #201 المخزّن في إعدادات البلجن. عند تعدد أنواع الأمانات يتم استخدام مطابقة أسماء المشروع والعطاء والبند، وإذا ظلت النتيجة غير فريدة تتوقف العملية بأمان.

## نطاق التغيير

- تعديل دالة واحدة `Configuration.amanat_tracker_for` الخاصة **باختيار Tracker البند الجديد**.
- تحديث نص التوضيح في صفحة إعدادات البلجن والاختبارات والتوثيق فقط.
- لم يُعدّل `planner.rb` أو `engine.rb` أو `reversal.rb` أو منطق الحسابات أو نسخ/نقل الدفعات أو حفظ الجورنال.
- لا توجد Migration جديدة في الإصدار. الترحيل السابق لإضافة `reversal_json` والجدول `amanat_migration_reversals` نجح وتأكد وجودهما بحسب فحص السيرفر.

## التثبيت — بيئة الاختبار

خذ نسخة احتياطية من قاعدة البيانات والملفات قبل الاستبدال، وفك ZIP بحيث يكون المسار النهائي `/home/redmine/redmine/plugins/redmine_amanat_migration` دون مجلد متداخل. ثم نفّذ:

```bash
cd /home/redmine/redmine
export PATH="/home/redmine/.rbenv/versions/3.2.3/bin:$PATH"
export RAILS_ENV=production
bundle check
bundle exec rake tmp:cache:clear
mkdir -p tmp && touch tmp/restart.txt
bundle exec rails runner 'puts Redmine::Plugin.find(:redmine_amanat_migration).version'
```

إذا كان النظام يعمل بـ Puma لا Passenger، أعد تشغيل خدمة Redmine/Puma الفعلية.

**لا تشغّل** `bundle exec rake redmine:plugins:migrate` لهذه النسخة. هذا التحديث بلا migrations جديدة، والأمر العام تعطل سابقاً من خطأ نحوي داخل بلجن آخر `redmine_partial_invoicing` (لا نعدّل ذاك البلجن ضمن هذا التحديث).

## فحص قراءة فقط قبل ترحيل الحالة الخامسة

```bash
AMANAT_ISSUE_ID=242169 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_amanat_target.rb
```

المتوقع: `AUTO-SELECTED destination tracker: #206 — أمانات مديرية الإسناد اللوجيستي` بدلاً من `SAFE STOP ... #201`.

بعدها:

```bash
AMANAT_ISSUE_ID=242169 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/preflight_case_five.rb
```

السكربتان للقراءة فقط. راجع الشركات والدفعات والمبالغ المتوقعة قبل الضغط على «نسخ لغايات الترحيل» على بيانات تجريبية. إذا كان في مشروع آخر أكثر من Tracker أمانات ولم تتضح المطابقة من الأسماء، يظهر رفض آمن بدلاً من ترحيل خاطئ؛ زوّدنا بأسماء تلك الأنواع/العطاءات لتصميم آلية حسم أكثر دقة.

## الاختبارات

نجحت الاختبارات الوحدوية المحلية للتحكم بوجهة الأمانات مع الإعداد القديم #201، لمشروع واحد #206، ولمشاريع فيها أكثر من نوع، مع اختبارات بقية الوحدات وفحوص الصياغة. لا يمكن إثبات تكامل عملية الترحيل الكاملة مع قاعدة Redmine الفعلية هنا؛ ينبغي اختبارها على الخادم التجريبي بعد نجاح فحص الوجهة.
