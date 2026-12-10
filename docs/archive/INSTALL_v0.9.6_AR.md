# ترقية بلجن ترحيل الأمانات إلى v0.9.6 — إصلاح الحقل 539

## المشكلة

الحقل «تصنيف بند الموازنة» رقم 539 نوعه `Key/value list` (داخل Redmine رمزه `enumeration`). النسخة السابقة قرأت `possible_values` فتظهر قائمة خالية أو خطأ رغم وجود خيارات في Redmine. خيارات هذا النوع تُدار كسجلات `CustomFieldEnumeration`، وقيمتها المخزّنة هي ID الخيار وليس اسمه.

## ما تغير

- قراءة قائمة الحقل 539 من واجهة Redmine الرسمية `possible_values_options`؛ العرض يكون اسم الخيار، والقيمة المحفوظة رقم الـID.
- التعامل مع الاختيار الموجود في الإعدادات القديمة حتى لو كان محفوظاً كنص اسم الخيار؛ يُحوّل إلى ID فقط عند وجود تطابق فريد، وإلا تُطلب مراجعة الاختيار.
- يحتفظ البند الجديد بنفس اسم البند القديم، وتظل حالات الترحيل الخمس والشركات والدفعات كما كانت في v0.9.5.
- لا تغييرات في مخطط قاعدة البيانات؛ هذه النسخة لا تحتاج إلى `redmine:plugins:migrate` جديد إذا نُفذت هجرة البلجن سابقاً.

## تحديث تجريبي بدون إنترنت

البيئة التي أظهرها الخادم سابقاً: Ubuntu، المستخدم `redmine`، المشروع `/home/redmine/redmine`، Ruby 3.2.3 من rbenv، التشغيل بواسطة Passenger.

انسخ `redmine_amanat_migration_v0.9.6.zip` إلى `/home/redmine/Desktop` ثم افتح Terminal على Ubuntu ونفّذ:

```bash
cd /home/redmine/redmine || exit 1
cp -a plugins/redmine_amanat_migration "$HOME/amanat_backup_$(date +%Y%m%d_%H%M%S)" || exit 1
unzip -o "$HOME/Desktop/redmine_amanat_migration_v0.9.6.zip" -d plugins || exit 1
export PATH="/home/redmine/.rbenv/versions/3.2.3/bin:$PATH"
ruby plugins/redmine_amanat_migration/test/item_transformation_test.rb && \
ruby plugins/redmine_amanat_migration/test/budget_settings_ui_test.rb && \
ruby plugins/redmine_amanat_migration/test/planner_test.rb && \
touch tmp/restart.txt
```

تأكد أن الملفات وُضعت تحت `plugins/redmine_amanat_migration` مباشرة، وليس مجلداً متداخلاً.

## ما بعد الترقية

1. افتح: Administration → Plugins → Amanat Migration → Configure.
2. عند «تصنيف بند الموازنة» ستظهر الخيارات النشطة للحقل 539 باسمها الحقيقي؛ اختيارك يحفظ ID الخيار.
3. اختر التصنيف المطلوب لبند الأمانات الجديد، واضغط Save في أسفل صفحة الإعدادات.
4. إذا ظهر أكثر من خيار يحمل كلمة أمانات، اختر المطابق يدوياً. إذا لم توجد قيمة مناسبة، لا تنفّذ الترحيل ولا تضف قيمة تخمينية.
5. خذ نسخة احتياطية من قاعدة بيانات البيئة التجريبية ومرفقاتها، ثم اختبر على بند تجريبي قبل الإنتاج.

## فحص قراءة الخيارات بدون تعديل البيانات

من داخل Redmine، ولمشكلة عدم وضوح خيارات الحقل:

```bash
cd /home/redmine/redmine
export PATH="/home/redmine/.rbenv/versions/3.2.3/bin:$PATH"
RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_amanat_fields.rb 123
```

استبدل `123` برقم بند تجريبي. الإخراج يوضح `Format: enumeration` والقائمة `[اسم الخيار, الرقم المخزّن]`. أمر الفحص للقراءة فقط. `production` هنا اسم بيئة Rails كما ظهر سابقاً، وليس دليلاً على أن الخادم هو الإنتاج الحقيقي.

**تحذير:** هذه اختبارات وحدات وفحوصات ساكنة. لم يُختبر هذا البلجن على قاعدة البيانات الفعلية، أو إضافات View Customize / Custom Workflow عندك. لا تعتمد الترحيل على بيانات حقيقية قبل اختبار توافقي وأخذ نسخة احتياطية.
