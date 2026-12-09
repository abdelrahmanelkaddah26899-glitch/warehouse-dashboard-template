import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

async function usernameEmail(name: string) {
  const normalized = name.normalize('NFKC').trim().toLocaleLowerCase();
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(normalized));
  const hash = Array.from(new Uint8Array(digest), b => b.toString(16).padStart(2, '0')).join('').slice(0, 40);
  return `u-${hash}@accounts.warehouse.invalid`;
}

Deno.serve(async req => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
  try {
    const authorization = req.headers.get('Authorization');
    if (!authorization) return json({ error: 'يجب تسجيل الدخول.' }, 401);
    const url = Deno.env.get('SUPABASE_URL')!;
    const anonKey = Deno.env.get('SUPABASE_ANON_KEY')!;
    const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const caller = createClient(url, anonKey, { global: { headers: { Authorization: authorization } } });
    const { data: authData, error: authError } = await caller.auth.getUser();
    if (authError || !authData.user) return json({ error: 'جلسة الدخول غير صالحة.' }, 401);
    const { data: callerProfile } = await caller.from('profiles').select('role').eq('id', authData.user.id).single();
    if (callerProfile?.role !== 'admin') return json({ error: 'هذه العملية متاحة للمدير العام فقط.' }, 403);

    const body = await req.json();
    const userId = typeof body.user_id === 'string' ? body.user_id : '';
    const action = body.action === 'delete' ? 'delete' : 'update';
    const fullName = typeof body.full_name === 'string' ? body.full_name.trim() : '';
    const password = body.password;
    if (!userId) return json({ error: 'الحساب المطلوب غير صالح.' }, 400);
    if (action === 'update' && (!fullName || fullName.length > 80)) return json({ error: 'اكتب اسمًا صحيحًا للحساب.' }, 400);
    if (action === 'update' && password !== undefined && password !== null && password !== '' && (typeof password !== 'string' || password.length < 4)) {
      return json({ error: 'كلمة المرور لازم تكون 4 أحرف على الأقل.' }, 400);
    }

    const admin = createClient(url, serviceKey);
    const { data: target, error: targetError } = await admin.from('profiles').select('id,full_name,email,role').eq('id', userId).single();
    if (targetError || !target) return json({ error: 'الحساب المطلوب غير موجود.' }, 404);

    if (action === 'delete') {
      if (userId === authData.user.id) return json({ error: 'لا يمكنك حذف الحساب الذي سجلت الدخول به.' }, 400);
      if (target.role === 'admin') {
        const { count, error: countError } = await admin.from('profiles').select('id', { count: 'exact', head: true }).eq('role', 'admin');
        if (countError) return json({ error: countError.message }, 500);
        if ((count ?? 0) <= 1) return json({ error: 'لا يمكن حذف آخر حساب مدير.' }, 400);
      }

      // Preserve audit attribution before the profile is removed. Chat rows are removed with the account.
      const [receiptSnapshot, planSnapshot] = await Promise.all([
        admin.from('receipts').update({ created_by_name: target.full_name }).eq('created_by', userId).is('created_by_name', null),
        admin.from('branch_distribution_plans').update({ created_by_name: target.full_name }).eq('created_by', userId).is('created_by_name', null),
      ]);
      if (receiptSnapshot.error || planSnapshot.error) return json({ error: receiptSnapshot.error?.message || planSnapshot.error?.message || 'تعذر حفظ اسم المستخدم على السجلات السابقة.' }, 500);

      const { error: deleteError } = await admin.auth.admin.deleteUser(userId);
      if (deleteError) return json({ error: deleteError.message }, 400);
      return json({ success: true, user_id: userId, deleted: true });
    }

    const usernameAccount = target.email?.endsWith('@accounts.warehouse.invalid') ?? false;
    const nextEmail = usernameAccount ? await usernameEmail(fullName) : target.email;
    const authUpdates = {
      user_metadata: { full_name: fullName },
      ...(usernameAccount && nextEmail !== target.email ? { email: nextEmail, email_confirm: true } : {}),
      ...(typeof password === 'string' && password.length > 0 ? { password } : {}),
    };

    const { error: updateAuthError } = await admin.auth.admin.updateUserById(userId, authUpdates);
    if (updateAuthError) {
      const message = updateAuthError.message.toLowerCase().includes('already')
        ? 'اسم الدخول مستخدم بالفعل لحساب آخر.'
        : updateAuthError.message;
      return json({ error: message }, 400);
    }

    const { error: updateProfileError } = await admin.from('profiles').update({ full_name: fullName, email: nextEmail }).eq('id', userId);
    if (updateProfileError) {
      if (usernameAccount && nextEmail !== target.email) {
        await admin.auth.admin.updateUserById(userId, { email: target.email, email_confirm: true, user_metadata: { full_name: target.full_name } });
      }
      return json({ error: updateProfileError.message }, 500);
    }
    return json({ success: true, user_id: userId, full_name: fullName, username_changed: usernameAccount && nextEmail !== target.email, password_changed: typeof password === 'string' && password.length > 0 });
  } catch (error) {
    return json({ error: error instanceof Error ? error.message : 'حدث خطأ غير متوقع.' }, 500);
  }
});
