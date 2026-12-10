# تحديث 0.10.8-beta — إصلاح السبب الحقيقي لعدم توريث الأرقام الثلاثة

## العطل المثبت من تشخيص البيئة التجريبية

تشخيص الإصدار 0.10.7 أعاد:

- `Actual IssuesController Save owner: IssuesController`
- `Our Save patch loaded: false`
- `NumberingInheritance available: yes`

هذا يعني أن مكتبة التوريث مُحمَّلة **ولكن اعتراض شاشة التثبيت غير مركَّب**. في Redmine 5+ ينفّذ Redmine ملف `init.rb` الخاص بالبلجن داخل `Rails.configuration.to_prepare` بالفعل؛ ولذلك لا يجوز تغليف تركيب الاعتراض داخل `to_prepare` متداخلة إضافية (راجع Redmine issue #36245). أُزيل هذا التعشيش الآن، وصار تركيب `IssuesControllerPatch` و`IssuePatch` مباشراً **وقت تنفيذ init.rb** مع فحص عدم التكرار عند إعادة التحميل.

## حدود التعديل

- لا تغيّر مطلقاً أي قاعدة مالية في الحالات الخمس، أو نسخ البنود والشركات، أو نقل الدفعات.
- لا تغيير في خدمة `NumberingInheritance`: بعد حفظ البند الجديد المسجّل كحالة 2–5، يُقرأ الحقول #536 و#537 و#418 المحفوظة فعلاً، وتُكتب إلى **جميع الشركات تحت البند الجديد وجميع الدفعات تحت تلك الشركات** مباشرة مع تحقق وجورنال.
- لا تأثير على البنود الأصلية أو الدفعات المغلقة التي ظلت تحت الشركات القديمة.
- أُضيف اختبار إقلاع جديد يفرض عدم تنفيذ أي `to_prepare` إضافية، ويتأكد أن الاعتراض مثبَّت وأن إعادة التحميل لا تكرّره.
- أداة التشخيص تُظهر الآن حالة `IssuePatch` أيضاً وتتوقف برسالة فشل واضحة لو لم يتم تحميل أيّ من الاعتراضين.

## خطوات التثبيت — على بيئة تجريبية فقط

خذ نسخة احتياطية من قاعدة البيانات ومجلد البلجن الحالي، ثم استبدل **المجلد كاملاً** بـ `redmine_amanat_migration` الموجود داخل ZIP، بدون تداخل المجلدات. ثم:

```bash
cd /home/redmine/redmine
export PATH="/home/redmine/.rbenv/versions/3.2.3/bin:$PATH"
export RAILS_ENV=production
bundle check
bundle exec rake tmp:cache:clear
mkdir -p tmp && touch tmp/restart.txt
bundle exec rails runner 'puts Redmine::Plugin.find(:redmine_amanat_migration).version'
```

إذا التطبيق يعمل عبر Puma/systemd، فأعد تشغيل **خدمة التطبيق نفسها**. `touch tmp/restart.txt` لبيئات Passenger.

## فحص الربط أولاً (قراءة فقط)

لا تبدأ عملية ترحيل جديدة قبل نجاح هذا الفحص؛ اختر البند الجديد المسجّل الذي ظهر سابقاً `257932`:

```bash
AMANAT_ISSUE_ID=257932 RAILS_ENV=production bundle exec rails runner plugins/redmine_amanat_migration/bin/diagnose_save_inheritance.rb
```

**المتوقع:**

```
Amanat plugin version: 0.10.8-beta
Actual IssuesController Save owner: RedmineAmanatMigration::IssuesControllerPatch
Our Save patch loaded: true
Our Issue patch loaded: true
NumberingInheritance available: yes
```

هذا **يثبت تحميل الربط في عملية Rails Runner**، ولا يثبت وحده مسار الـHTTP/Passenger/Puma حتى إعادة تشغيل خدمة التطبيق واختبار شاشة تثبيت حقيقية. إذا فشل الفحص، توقف وأرسل الناتج؛ لا تجرّب النسخ مجدداً.

## الاختبار العملي

افتح البند الجديد `257932` أو بنداً آخر **مسجلاً كجديد في `amanat_migration_runs`**، وتأكد من الأرقام الثلاثة ثم اضغط «تثبيت» مرة. نفّذ نفس أمر التشخيص مجدداً: ينبغي أن تحتوي **كل** الشركات والدفعات المذكورة تحته على القيم نفسها للبند الأب. لا تدخل شاشة تعديل شركة أو دفعة؛ تأكد بالقراءة فقط. إذا بقي اختلاف، أرسل ناتج التشخيص وموضع سطر `controller SAVE inheritance` من `log/production.log`.

## ما لا يمكن الجزم به محلياً

نجح اختبار تركيب الاعتراض أثناء إقلاع يشبه Redmine 5، مع اختبارات المزامنة المستقلة. لا تتوفر هنا نسخة قاعدة بيانات Redmine الخاصة بك ولا بيئة HTTP/Passenger/Puma لديك، ولذلك لا يصح الادّعاء بنجاح الاختبار الفعلي قبل تنفيذه على التجريبي.
