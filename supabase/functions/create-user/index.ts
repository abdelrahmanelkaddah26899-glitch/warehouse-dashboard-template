import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors });
  const json = (body: unknown, status = 200) => new Response(JSON.stringify(body), { status, headers: { ...cors, 'Content-Type': 'application/json' } });
  try {
    const authHeader = req.headers.get('Authorization');
    if (!authHeader) return json({ error: 'يجب تسجيل الدخول.' }, 401);
    const url = Deno.env.get('SUPABASE_URL')!;
    const anon = Deno.env.get('SUPABASE_ANON_KEY')!;
    const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
    const caller = createClient(url, anon, { global: { headers: { Authorization: authHeader } } });
    const { data: userData, error: userErr } = await caller.auth.getUser();
    if (userErr || !userData.user) return json({ error: 'جلسة الدخول غير صالحة.' }, 401);
    const { data: profile } = await caller.from('profiles').select('role').eq('id', userData.user.id).single();
    if (profile?.role !== 'admin') return json({ error: 'هذه العملية متاحة للمدير العام فقط.' }, 403);
    const body = await req.json();
    const { full_name, email, password, role, branch_id } = body;
    if (!full_name || !email || !password || password.length < 4 || !['admin','warehouse','branch'].includes(role)) return json({ error: 'بيانات المستخدم غير مكتملة أو غير صحيحة.' }, 400);
    if (role === 'branch' && !branch_id) return json({ error: 'يجب تحديد فرع لمستخدم الفرع.' }, 400);
    const admin = createClient(url, service);
    const { data: created, error: createErr } = await admin.auth.admin.createUser({ email, password, email_confirm: true, user_metadata: { full_name } });
    if (createErr || !created.user) return json({ error: createErr?.message || 'تعذر إنشاء الحساب.' }, 400);
    const { error: profileErr } = await admin.from('profiles').insert({ id: created.user.id, full_name, email, role, branch_id: role === 'branch' ? branch_id : null });
    if (profileErr) {
      await admin.auth.admin.deleteUser(created.user.id);
      return json({ error: profileErr.message }, 400);
    }
    return json({ success: true, user_id: created.user.id });
  } catch (e) {
    return json({ error: e instanceof Error ? e.message : 'حدث خطأ غير متوقع.' }, 500);
  }
});
