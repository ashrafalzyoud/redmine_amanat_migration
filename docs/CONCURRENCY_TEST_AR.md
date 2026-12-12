# اختبار التزامن والعزل على النسخة التجريبية

**الهدف:** التأكد من أن طلبين متزامنين على المخصص السنوي نفسه لا يتجاوزانه معاً. لا تفعّل `budget_position_lock` ولا `budget_read_committed` ولا `deadlock_retry` في الإنتاج قبل نجاح كل ما يلي على **نسخة تجريبية من قاعدتك**.

## ما قِيس فعلاً ولماذا القفل وحده لا يكفي

قيس هذا على MariaDB 10.11 (InnoDB، العزل الافتراضي REPEATABLE READ، وسلوكه مطابق لـ MySQL). السيناريو: الطلب (أ) فتح معاملة وقرأ شيئاً (كما يفعل التحقق في Redmine)، ثم الطلب (ب) أخذ قفل الموقف وأضاف بنداً بقيمة 400 والتزم، ثم (أ) أخذ القفل وقرأ المجموع. المجموع الصحيح 1000.

| العزل | قراءة سابقة للقفل | ما رآه الطلب (أ) |
|---|---|---|
| REPEATABLE READ | نعم | **600** (خطأ: فاته الـ400) |
| REPEATABLE READ | لا | 1000 |
| READ COMMITTED | نعم | 1000 |
| REPEATABLE READ + `SUM … FOR UPDATE` | نعم | **600** (القفل على المجموع لا يفيد: الاستعلام الفرعي يقرأ اللقطة القديمة) |
| REPEATABLE READ، قراءة مباشرة مقفلة لحقول الموقف نفسه (المسار المخزن) | نعم | تقرأ الجديد (999 في التجربة) |

الاستنتاج: المسار المخزن (`cached_budget_validation`) سليم لأنه يقرأ صفوف الموقف مباشرة بقفل. أما المسار غير المخزن فيحتاج `budget_read_committed`.

## 1) اختبار العزل على جدول مؤقت (لا يمس بياناتك)

افتح جلستي mysql على قاعدة تجريبية فارغة. الجلسة A والجلسة B، وبالترتيب:

```sql
-- أي جلسة (تجهيز)
CREATE TABLE probe_issues (id INT PRIMARY KEY, parent_id INT, KEY(parent_id)) ENGINE=InnoDB;
CREATE TABLE probe_values (id INT AUTO_INCREMENT PRIMARY KEY, customized_id INT, v DECIMAL(20,3), KEY(customized_id)) ENGINE=InnoDB;
INSERT INTO probe_issues VALUES (1,NULL),(10,1);
INSERT INTO probe_values(customized_id,v) VALUES (10,600);

-- A
BEGIN; SELECT COUNT(*) FROM probe_issues;           -- القراءة التي تثبّت اللقطة

-- B
BEGIN; SELECT id FROM probe_issues WHERE id=1 FOR UPDATE;
INSERT INTO probe_issues VALUES (11,1);
INSERT INTO probe_values(customized_id,v) VALUES (11,400);
COMMIT;

-- A
SELECT id FROM probe_issues WHERE id=1 FOR UPDATE;
SELECT SUM(v) FROM probe_values WHERE customized_id IN (SELECT id FROM probe_issues WHERE parent_id=1);
COMMIT;
```

النتيجة المتوقعة تحت REPEATABLE READ: **600**. كرّر بتنفيذ `SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED;` في الجلستين قبل `BEGIN`: المتوقع 1000. إن اختلف ما تراه فتوقف وأرسل لي النتيجة.

ثم نظّف: `DROP TABLE probe_values, probe_issues;`

افحص الإعدادات: `SELECT @@transaction_isolation;` (أو `@@tx_isolation` في الإصدارات القديمة)، و`SELECT @@log_bin, @@binlog_format;`. إن كان `log_bin=1` و`binlog_format=STATEMENT` فلن يعمل `budget_read_committed` (يُتجاوز تلقائياً مع تحذير في السجل).

## 2) اختبار التطبيق (ثلاث حالات × ثلاث تشكيلات)

حضّر موقفاً تجريبياً مخصصه 1000 ومرصوده 600، وبنداً تجريبياً. أرسل الطلبين **معاً** عبر REST (يمرّان على `IssuesController#update` فتنطبق `around_action`):

```bash
KEY=مفتاح_API_للمستخدم_التجريبي ; HOST=https://staging.example
body() { echo "{\"issue\":{\"custom_fields\":[{\"id\":$1,\"value\":\"$2\"}]}}"; }
# الحالة 1: طلبان على المخصص نفسه، كل منهما 400، والمتاح 400 فقط
curl -s -X PUT -H "Content-Type: application/json" -H "X-Redmine-API-Key: $KEY" -d "$(body FIELD_ID 400)" $HOST/issues/ITEM_A.json &
curl -s -X PUT -H "Content-Type: application/json" -H "X-Redmine-API-Key: $KEY" -d "$(body FIELD_ID 400)" $HOST/issues/ITEM_B.json &
wait
```

الحالات: (1) بندان تحت الموقف نفسه، (2) بند وتعديل مباشر لحقول الموقف 184، (3) كتابة على 212 مع كتابة على 184.

التشكيلات، وكل واحدة تُكرَّر 20 مرة على الأقل (التزامن يفشل أحياناً فقط):

| الرقم | `cached_budget_validation` | `budget_position_lock` | `budget_read_committed` | `deadlock_retry` | المتوقع |
|---|---|---|---|---|---|
| T0 | 0 | 0 | 0 | 0 | خط الأساس: قد ينجح الطلبان (تجاوز) |
| T1 | 0 | 1 | 0 | 0 | **قد ينجح الطلبان رغم القفل** (يثبت الخلل) |
| T2 | 0 | 1 | 1 | 0 | ينجح طلب ويُرفض الآخر دائماً |
| T3 | 0 | 1 | 1 | 1 | كما T2، مع غياب Deadlock دون معالجة |
| T4 | 1 | 1 | 0 | 1 | ينجح طلب ويُرفض الآخر |

**النجاح** في كل تشكيلة: ينجح طلب واحد فقط، والمرصود في الموقف = المخصص أو أقل، ولا يظهر خطأ 500. تحقق بعد كل جولة:

```sql
SELECT SUM(CAST(value AS DECIMAL(20,3))) FROM custom_values
WHERE custom_field_id = FIELD_OBSERVED AND customized_id IN (SELECT id FROM issues WHERE parent_id = POSITION_ID);
SHOW ENGINE INNODB STATUS\G   -- ابحث عن LATEST DETECTED DEADLOCK
```

وفي السجل: `grep -E "isolation|deadlock" log/production.log`. ظهور تحذير `REPEATABLE READ and budget_read_committed is off` مقصود في T1.

## 3) إعادة المحاولة

- `deadlock_retry` يشمل `create` و`update` فقط. `bulk_update` استُثني عمداً: Redmine يحفظ كل بند بمعاملة مستقلة، فإعادة الإجراء كله تكرر الملاحظات على بنود محفوظة.
- قبل كل إعادة محاولة يُعاد بناء `@issue` من قاعدة البيانات (`find_issue` أو `build_new_issue_from_params`)، لأن الكائن القديم يحتفظ بحالة `value_was` بعد التراجع فيحسب فرقاً صفرياً. **اختبره**: اجعل Deadlock يقع (الجلسة اليدوية في القسم 1 على صف الموقف) وتأكد أن الطلب المُعاد يُحتسب برصيد صحيح لا يتجاوز المخصص.

## 4) الحذف المتسلسل (الكود موجود وغير مختبَر)

الكود الموجود (`previous_membership` ثم `rebuild_previous_membership`) يعيد بناء الشركة والبند والعطاء و184 و212 بعد الحذف، لكن لا يغطيه أي اختبار. اختبره يدوياً: سجّل حقول 184 و212، احذف **دفعة**، ثم **شركة** (بدفعاتها)، ثم **بند تسديد** (بشركاته)، وقارن بعد كل حذف مع المجاميع المحسوبة من البنود الباقية. وجرّب الحذف في المشروع نفسه والمشروع المنقول إليه إن وُجد.

## 5) تقرير الازدواج

افتح صفحة إعدادات الإضافة: يظهر تحذير أحمر إن كانت قواعد بالأسماء نفسها مفعّلة في Custom Workflows. وفي السجل عند الإقلاع: `[redmine_my_rules][duplicate_rules]`. التقرير للقراءة فقط ولا يعطّل شيئاً.
