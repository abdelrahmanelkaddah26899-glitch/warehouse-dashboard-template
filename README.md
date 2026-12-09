# قالب لوحة إدارة المخزن

نسخة فارغة من نظام المخازن. لا تحتوي على بيانات MARKOVA أو مفاتيح اتصال MARKOVA.

## مهم: قاعدة مستقلة لكل مستخدم

كل صاحب نسخة لازم ينشئ مشروع Supabase خاصًا به ويضع مفاتيحه في نسخته من التطبيق. لو عدة شركات استخدمت نفس رابط التطبيق المتصل بنفس قاعدة البيانات، هتشترك في البيانات. هذا القالب لا يربط المستخدمين بقاعدة مشتركة.

## تجهيز نسخة خاصة بك

1. اضغط **Use this template** لإنشاء مستودع خاص بك، أو نزّل ZIP من **Code → Download ZIP**.
2. أنشئ مشروعًا جديدًا في Supabase.
3. من **SQL Editor** في مشروعك، افتح `supabase/setup.sql` وشغّله كاملًا. ينشئ الجداول والسياسات والصور، من دون تسجيلات أو فروع أو حسابات.
4. أنشئ أول مستخدم من **Authentication → Users → Add user**. بعد إنشائه، شغّل الاستعلام التالي بعد استبدال الاسم والبريد:

```sql
insert into public.profiles(id, full_name, email, role)
select id, 'اسم المدير', email, 'admin'
from auth.users
where email = 'your-email@example.com'
on conflict (id) do update
set full_name = excluded.full_name, email = excluded.email, role = 'admin';
```

5. من **Project Settings → API** انسخ **Project URL** و**Publishable key**. في ملف `index.html` استبدل:
   - `YOUR_SUPABASE_URL` برابط مشروعك.
   - `YOUR_SUPABASE_PUBLISHABLE_KEY` بالمفتاح العام الخاص بمشروعك.
   
   لا تضع **service_role key** أو كلمة مرور قاعدة البيانات في `index.html`.
6. انشر مستودعك على Vercel كموقع ثابت، ثم أضف رابط الموقع في **Authentication → URL Configuration** داخل Supabase.
7. لتفعيل إنشاء وتعديل حسابات العاملين، ثبّت Supabase CLI ثم شغّل:

```sh
supabase login
supabase link --project-ref YOUR_PROJECT_REF
supabase functions deploy create-user
supabase functions deploy manage-user
```

8. افتح الموقع أول مرة مع اتصال إنترنت، سجّل دخول المدير، ثم أضف الفروع والعاملين من داخل التطبيق.

## ما الذي يتضمنه القالب؟

- واجهة عربية قابلة للتثبيت كتطبيق ويب.
- استقبال وتوزيع ومحادثات وفواتير ومرتجعات وتسعير.
- دعم العمل دون اتصال لتسجيل الاستلامات على الجهاز ثم ترحيلها عند عودة الإنترنت.
- قاعدة بيانات جديدة تبدأ بلا فروع أو تسجيلات أو مستخدمين.

