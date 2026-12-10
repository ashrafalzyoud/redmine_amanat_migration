## تصحيح v0.9.6 للحقل 539 بصيغة Key/value list

الحقل 539 هو `IssueCustomField` بنوع `enumeration`، لذا `possible_values` وحدها لا تكفي. تعتمد النسخة الجديدة `possible_values_options` لقراءة أزواج `[اسم الخيار, ID]`؛ تحفظ ID الخيار في `custom_values.value` للنسخة الجديدة. عند الإعدادات القديمة المخزنة بالاسم يجري التحويل إلى ID فقط عند تطابق وحيد. راجع `docs/archive/INSTALL_v0.9.6_AR.md` لأوامر التحديث على Ubuntu.

# تحديث بلجن الأمانات v0.9.5 — Ubuntu + Passenger + rbenv (دون إنترنت)

## السبب والإصلاح

تحديث 0.9.5 يشمل صفحة تكوين جديدة بتصميم RTL وبطاقات واضحة. تم تثبيت «تصنيف بند الموازنة» على الحقل المخصص 539، وإظهار خياراته الحقيقية مباشرة من Redmine.

تبيّن أن «نوع بند العمل» هو **Tracker الأساسي** بـRedmine (`issues.tracker_id`) وليس Custom Field. كانت النسخة السابقة تعطي «تعذر تحديد حقل نوع بند العمل» لأن الوضع الافتراضي حقل مخصص.

الإصدار 0.9.5 يستخدم Tracker مباشرة للبند **الجديد فقط**، ويترك Tracker واسم البند القديم كما هما. يفحص أن النوع المختار مفعّل في مشروع السنة. إذا لم تحدده في التكوين، يُستخدم تلقائياً فقط إذا كان هناك Tracker واحد يبدأ اسمه بـ«أمانات» في مشروع البند؛ خلاف ذلك تظهر رسالة تشرح ما يجب تحديده.

## تعديل الاسم الأخير

**اسم البند الجديد مطابق حرفياً لاسم البند القديم**، دون إضافة «أمانات» ودون تعديل للمسافات. لا يوجد خيار لتغيير الاسم في تكوين البلجن، حتى لو كانت له قيمة محفوظة من نسخة قديمة. «أمانات» يكون في Tracker وتصنيف الموازنة لا في العنوان.

## قبل التحديث

- لا تجرّب أي ترحيل على بيانات الإنتاج قبل اختبار شامل. نفذ على بيئة Redmine التجريبية بعد نسخة احتياطية لقاعدة البيانات وملفات المرفقات.
- تأكد أنك تستخدم الحساب `redmine` وأن الخادم هو التجريبي. خادمك يستخدم `/home/redmine/redmine` وRuby `3.2.3` من rbenv وPassenger.
- قم بتنزيل `redmine_amanat_migration_v0.9.5.zip` إلى سطح مكتب Ubuntu على الخادم (عبر Remote Desktop/نقل الملفات) وليس على سطح مكتب Windows فقط.

## التحديث من Terminal في Ubuntu

```bash
cd /home/redmine/redmine || exit 1

# النسخة الاحتياطية من البلجن الحالي
cp -a plugins/redmine_amanat_migration "$HOME/redmine_amanat_migration_backup_$(date +%Y%m%d_%H%M%S)" || exit 1

# يهم أن يكون ملف ZIP في سطح مكتب حساب redmine
unzip -o "$HOME/Desktop/redmine_amanat_migration_v0.9.5.zip" -d plugins || exit 1

# اختبارات قواعد الأعمال والتحويل والزر؛ لا تغيّر بيانات Redmine
RUBY=/home/redmine/.rbenv/versions/3.2.3/bin/ruby
"$RUBY" plugins/redmine_amanat_migration/test/planner_test.rb && \
"$RUBY" plugins/redmine_amanat_migration/test/configuration_test.rb && \
"$RUBY" plugins/redmine_amanat_migration/test/item_transformation_test.rb && \
"$RUBY" plugins/redmine_amanat_migration/test/core_tracker_static_test.rb && \
"$RUBY" plugins/redmine_amanat_migration/test/direct_flow_static_test.rb && \
"$RUBY" plugins/redmine_amanat_migration/test/budget_settings_ui_test.rb && \
"$RUBY" plugins/redmine_amanat_migration/test/subject_preservation_test.rb

# اطلب من Passenger إعادة تحميل التطبيق
mkdir -p tmp
touch tmp/restart.txt
```

**لا تحتاج `redmine:plugins:migrate` في تحديث 0.9.5 إذا كانت هجرة البلجن نُفّذت سابقاً**: لم تُضف أي هجرة جديدة لقاعدة البيانات. إذا كانت هجرة النسخ السابقة لم تنفذ، يجب التحقق منها بشكل منفصل قبل بدء الترحيل؛ لا نعيد تشغيلها بشكل أعمى.

## التكوين بعد تحديث الصفحة

- من `Administration → Plugins → Amanat Migration → Configure`، اختر من قائمة **Tracker الأمانات** النوع الذي تستخدمه يدوياً عند نسخ البند في Redmine. ليس مطلوباً ID حقل مخصص لـ«نوع بند العمل»، وقد حُذف هذا الاختيار من الشاشة.
- «تصنيف بند الموازنة» تم تثبيته على Custom Field #539. افتح قائمته الجديدة، وشاهد القيم الحقيقية الموجودة في Redmine واختر الخيار الصحيح إن لم يكن هناك خيار أمانات وحيد. إذا ظهر أن الحقل #539 غير موجود، توقف عن الترحيل. اختلاف التسمية وحده لا يمنع استخدام رقم الحقل المؤكد. تأكد أن حقول رقم القرار والبند العام والفرعي معروفة.
- عند عدم وجود سوى Tracker أمانات واحد مفعّل في المشروع، يمكن ترك حقل «Tracker الأمانات» فارغاً وسيُكتشف تلقائياً. عند تعدد أنواع الأمانات يجب الاختيار يدوياً.
- تبقى آلية الحالات الخمس والنسخ والنقل بدون تغيير في هذا الإصدار. يختار المستخدم سجل موقف مالي الإدارة #184 من المشروع نفسه، بقيمة حقل #448 ضمن تراكرات الأمانات المعتمدة؛ تُقرأ قيمتا #536/#537 منه ويُدخل رقم الالتزام. تُحفظ الأرقام على البند الجديد والشركات والدفعات التي ينشئها الترحيل ضمن المعاملة نفسها.

## فحص القراءة فقط قبل الضغط

```bash
cd /home/redmine/redmine
export PATH="/home/redmine/.rbenv/versions/3.2.3/bin:$PATH"
RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/inspect_amanat_fields.rb 123
```

استبدل 123 برقم بند عمل تجريبي. سيطبع نوع Tracker الحالي وكل Tracker متاح في نفس مشروع البند، والمطلوب للأمانات، وحقول تصنيف الموازنة والأرقام. إذا ظهر خطأ، لا تكرر الضغط على زر النسخ قبل تصحيحه.

## ملاحظة مهمة

لا تستطيع هذه النسخة تأكيد نسخ روابط طلبات الشراء المخزنة في إضافة أخرى دون معرفة جدولها وعلاقاتها. هذا الإصدار يُصحح Tracker والحقل 539، ويحسّن واجهة التكوين، ويُبقي اسم النسخة الجديدة كما هو في المصدر ولا يمثل اختبار تكامل مع قواعد بياناتك أو Views وWorkflows المخصصة.
