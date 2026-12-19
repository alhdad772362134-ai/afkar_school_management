# تشغيل النواة محلياً (بدون استضافة)

هذا المسار مخصص للتطوير على جهاز المطور فقط. لا ينشر أي قاعدة بيانات على الإنترنت ولا يطلب مفتاح `service_role` داخل Flutter.

## المتطلبات

- Git
- Docker Desktop (يجب أن يكون قيد التشغيل)
- Supabase CLI
- Flutter SDK المتوافق مع `pubspec.yaml`

## 1. تشغيل Supabase المحلي

من جذر المستودع:

```bash
supabase start
supabase db reset
supabase status
```

- `supabase start` يشغّل PostgreSQL وAuth وREST API وStudio محلياً.
- `supabase db reset` يعيد إنشاء قاعدة التطوير المحلية ويطبق migrations بالترتيب ثم `supabase/seed.sql`. **لا تستخدمه على أي قاعدة مستضافة.**
- افتح Studio على `http://127.0.0.1:54323`.
- عنوان API المحلي الافتراضي: `http://127.0.0.1:54321`.

إذا كان Docker غير مثبت أو لا يعمل، فلن يبدأ Supabase المحلي. ثبّت Docker Desktop وشغّله أولاً.

## 2. إنشاء حساب المدير المحلي

من Studio:

1. افتح Authentication ثم Users.
2. اختر Add user / Create new user.
3. أنشئ المستخدم بالبريد `admin@afkar.local` وكلمة مرور محلية تختارها أنت.
4. فعّل تأكيد البريد للمستخدم (Auto Confirm) إن ظهر الخيار.

هذا البريد موجود في قائمة السماح المحلية التي يضيفها `supabase/seed.sql` بعد migrations. لا تستخدم هذا البريد أو seed في مشروع مستضاف.

## 3. تشغيل Flutter

استخرج مفتاح anon المحلي من ناتج `supabase status`، ثم شغّل:

### Android Emulator

استخدم عنوان المضيف الخاص بالمحاكي:

```bash
flutter pub get
flutter run --dart-define=SUPABASE_URL=http://10.0.2.2:54321 --dart-define=SUPABASE_ANON_KEY=YOUR_LOCAL_ANON_KEY
```

### Web أو تشغيل Flutter على نفس الكمبيوتر

```bash
flutter run -d chrome --dart-define=SUPABASE_URL=http://127.0.0.1:54321 --dart-define=SUPABASE_ANON_KEY=YOUR_LOCAL_ANON_KEY
```

### هاتف Android حقيقي

استخدم عنوان IP المحلي للكمبيوتر على شبكة Wi-Fi نفسها بدلاً من `10.0.2.2`، وتأكد من السماح بالاتصال عبر جدار الحماية. لا تستخدم عنواناً عاماً على الإنترنت.

## 4. إنشاء المؤسسة الأولى

1. سجّل الدخول بالبريد `admin@afkar.local` وكلمة المرور التي أنشأتها في Studio.
2. ستظهر شاشة تهيئة المؤسسة الأولى.
3. أدخل اسم المؤسسة ورمزها واسم الفرع الأول ورمزه.
4. ينشئ الإجراء الآمن `bootstrap_initial_organization` المؤسسة والفرع والملف الشخصي ودور المدير والعضوية في معاملة واحدة.
5. بعد ذلك اختر الفرع لفتح لوحة التحكم.

## ملاحظات أمنية

- استخدم فقط مفتاح `anon` المحلي الذي يعرضه Supabase CLI. لا تضع مفتاح `service_role` في التطبيق أو في Git.
- لا يوجد تسجيل عام؛ إعداد Auth المحلي يعطل التسجيل العام.
- لا يتم نشر أي migration على Supabase مستضاف بهذه الخطوات.
- البيانات محلية وقابلة للمسح عند تنفيذ `supabase db reset`.
